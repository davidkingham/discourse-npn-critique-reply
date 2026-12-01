import { get } from "@ember/object";
import { later } from "@ember/runloop";
import KeyValueStore from "discourse/lib/key-value-store";
import Composer from "discourse/models/composer";
import { isCritiqueTopic } from "./npn-critique-reply-eligibility.js";

// Shared client-side state for "who is the topic author still to answer?".
//
// The server sends the list to the author only, as
// `topic.npn_critique_reply_unanswered_critics` = [{ username, name }]
// (see lib/discourse_npn_critique_reply/unanswered_critics.rb). Three
// things read it: the footer's "Respond to critiques" button, the
// per-post "Add Sarah to reply" button, and the combine-replies composer
// notice. It lives on the topic model so they all agree, and is read
// through `get` so templates follow updates.
const UNANSWERED_KEY = "npn_critique_reply_unanswered_critics";

// Lower-cased usernames @mentioned in `text`. Usernames may contain dots
// and hyphens but can't end with one, so "thanks @sarah." is `sarah`.
export function mentionedUsernames(text) {
  return new Set(
    [...(text ?? "").matchAll(/@([\w.-]+)/g)].map((match) =>
      match[1].toLowerCase().replace(/[.-]+$/, "")
    )
  );
}

export function unansweredCritics(topic) {
  return (topic && get(topic, UNANSWERED_KEY)) || [];
}

// How a pre-filled run of @mentions is laid out:
//   lines  → one name per line, with room to answer each person (default)
//   inline → all names on one line, for thanking everyone together
// Each author's preference is remembered in their browser.
export const MENTION_LAYOUT_LINES = "lines";
export const MENTION_LAYOUT_INLINE = "inline";

const LAYOUT_KEY = "mention-layout";
const LAYOUT_QUIET_KEY = "mention-layout-quiet";
const store = new KeyValueStore("npn-critique-reply_");

export function mentionLayout() {
  return store.get(LAYOUT_KEY) === MENTION_LAYOUT_INLINE
    ? MENTION_LAYOUT_INLINE
    : MENTION_LAYOUT_LINES;
}

export function setMentionLayout(layout) {
  store.set({ key: LAYOUT_KEY, value: layout });
}

// "Don't ask again" on the layout notice.
export function mentionLayoutNoticeSilenced() {
  return !!store.get(LAYOUT_QUIET_KEY);
}

export function silenceMentionLayoutNotice() {
  store.set({ key: LAYOUT_QUIET_KEY, value: "1" });
}

function joinMentions(usernames, layout) {
  return layout === MENTION_LAYOUT_INLINE
    ? `${usernames.map((username) => `@${username}`).join(", ")} `
    : usernames.map((username) => `@${username} `).join("\n\n");
}

// The critics not yet mentioned in `existing`, as usernames.
export function unmentionedUsernames(critics, existing = "") {
  const already = mentionedUsernames(existing);
  return critics
    .map((critic) => critic.username)
    .filter((username) => !already.has(username.toLowerCase()));
}

// An @mention per critic in the author's preferred layout. Anyone already
// mentioned in `existing` is left out.
export function mentionBlock(critics, existing = "", layout = mentionLayout()) {
  return joinMentions(unmentionedUsernames(critics, existing), layout);
}

// Rewrite an untouched run of pre-filled mentions in `text` to `layout`.
// Returns the new text, or null when the run can't be found as inserted —
// the author has written between the names, and we don't touch that.
// Whitespace is matched loosely because the rich editor trims it.
export function convertMentionBlock(text, usernames, layout) {
  if (!text || !usernames?.length) {
    return null;
  }
  const escaped = usernames.map(
    (username) => `@${username.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}`
  );
  const from =
    layout === MENTION_LAYOUT_INLINE
      ? escaped.join("[ \\t]*\\n+[ \\t]*")
      : escaped.join(",[ \\t]*");
  const pattern = new RegExp(`${from}(?![\\w.-])[ \\t]*`);
  if (!pattern.test(text)) {
    return null;
  }
  return text.replace(pattern, () => joinMentions(usernames, layout));
}

// The author just posted: drop everyone that post replies to or
// @mentions, mirroring the server's rule, so counts are right without a
// reload. Called from the `post:created` app event.
export function markAnswered(topic, post, currentUser) {
  if (!topic || !post || post.topic_id !== topic.id) {
    return;
  }
  if (post.user_id !== currentUser?.id) {
    return;
  }
  const waiting = unansweredCritics(topic);
  if (waiting.length === 0) {
    return;
  }
  const addressed = mentionedUsernames(post.raw);
  const repliedTo = post.reply_to_user?.username;
  if (repliedTo) {
    addressed.add(repliedTo.toLowerCase());
  }
  topic.set(
    UNANSWERED_KEY,
    waiting.filter((critic) => !addressed.has(critic.username.toLowerCase()))
  );
}

// True when the viewer wrote this critique topic and the nudges toward
// one combined reply are on.
export function isCombiningAuthor({ topic, siteSettings, currentUser }) {
  return (
    !!siteSettings?.npn_critique_reply_combine_replies &&
    !!currentUser &&
    !!topic &&
    topic.user_id === currentUser.id &&
    isCritiqueTopic({ topic, siteSettings })
  );
}

// The composer model when a reply to `topic` is already being written
// (open or minimised), otherwise null. Read through `get` so callers in
// templates update when the composer opens and closes.
export function replyInProgress(composer, topic) {
  const model = composer && get(composer, "model");
  if (!model || !topic) {
    return null;
  }
  if (get(model, "action") !== Composer.REPLY) {
    return null;
  }
  return get(model, "topic.id") === topic.id ? model : null;
}

// Raise one of our composer notices once the composer is actually open.
//
// Core's `composer:opened` event can fire before the composer's message
// area has rendered (it resets itself when inserted, dropping anything
// raised earlier), and the order has changed between core versions. So
// rather than depend on it, wait for the open composer and its message
// container, then raise the notice. Gives up quietly after a few seconds.
//
// `isMine(model)` says whether the open composer is the one this notice
// is about — the wait is abandoned if the composer turns out to be for
// something else.
export function raiseComposerMessageWhenOpen({
  appEvents,
  composer,
  isMine,
  info,
  attempt = 0,
}) {
  const model = composer.model;
  const ready =
    model &&
    model.composeState === Composer.OPEN &&
    document.querySelector(".composer-popup-container");
  if (ready) {
    if (isMine(model)) {
      appEvents.trigger("composer-messages:create", info);
    }
    return;
  }
  if (attempt >= 30) {
    return;
  }
  later(
    () =>
      raiseComposerMessageWhenOpen({
        appEvents,
        composer,
        isMine,
        info,
        attempt: attempt + 1,
      }),
    150
  );
}
