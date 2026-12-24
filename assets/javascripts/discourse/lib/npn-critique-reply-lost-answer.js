import { ajax } from "discourse/lib/ajax";
import { getOwnerWithFallback } from "discourse/lib/get-owner";
import getURL from "discourse/lib/get-url";
import { i18n } from "discourse-i18n";
import { SILENCE_MS, whenSilent } from "./npn-critique-reply-silence";

// Discourse's own reply box stays on "Saving" for good when the connection drops
// before the forum has answered, since ajax() tells nobody about a request that
// got no answer. The words are in a box that can't be opened again.
//
// This turns such a request into an ordinary failure, and leaves the rest to
// Discourse: it takes the staged post away, opens the box and shows the message.
// Nothing here replaces code of Discourse. When an update changes what this
// leans on, the box does what it does without this plugin.
//
// 1. `watchComposerRequests`: the requests of the reply box, and no others, fail
//    when their connection drops or falls silent.
// 2. `beforeReply` and `beforeEdit`: the forum may have done what was asked, and
//    only the answer got lost. So the next press looks before it sends again.

// The forum's clock shows whole seconds. Someone can post the same words twice,
// like "Thank you!", so a post from before the press isn't the lost one.
const CLOCK_SLACK_MS = 5000;

// A post number past the end, for the last posts of a topic.
const LAST_POSTS = 999999;

// What was sent and got no answer.
let lostReplies = [];
const lostEdits = new Map();

// What the reply box is sending.
let reply = null;
let edit = null;

function service(name) {
  return getOwnerWithFallback()?.lookup?.(`service:${name}`);
}

function message(key) {
  return i18n(`npn_critique_reply.lost_answer.${key}`);
}

// As Discourse compares them: the forum trims a post, and may change its
// line ends.
function plain(raw) {
  return String(raw ?? "")
    .replace(/\s+/g, " ")
    .trim();
}

function failure(key) {
  const text = message(key);
  return Object.assign(new Error(text), {
    jqXHR: { responseJSON: { message: text } },
  });
}

// Which part of saving a reply this request is, if it is one.
function composerRequest({ type, url }) {
  if (
    !service("site-settings")?.npn_critique_reply_enabled ||
    service("composer")?.model?.composeState !== "saving"
  ) {
    return null;
  }
  const path = new URL(url, document.baseURI).pathname.replace(/\.json$/, "");
  const is = (start, rest = "") =>
    path.startsWith(getURL(start)) &&
    new RegExp(`^${rest}$`).test(path.slice(getURL(start).length));

  switch (type?.toUpperCase()) {
    case "POST":
      return is("/posts") ? "reply" : null;
    case "PUT":
      if (is("/posts/", "\\d+")) {
        return "edit";
      }
      // The title, category and tags, which go first with a first post.
      return is("/t/", "([^/]+/)?\\d+(/tags)?") ? "topic" : null;
    case "GET":
      // Discourse gets a new token before it sends a reply without one.
      return is("/session/csrf") ? "token" : null;
  }
  return null;
}

function noAnswer(kind, sent, press) {
  if (kind === "edit" || kind === "topic") {
    return message("edit");
  }
  if (kind === "token" || !sent) {
    return message("not_sent");
  }
  return message(press?.topicId ? "reply" : "topic");
}

// For the tests, which share a page.
export function forgetLostAnswers() {
  lostReplies = [];
  lostEdits.clear();
}

// The connection dropped or fell silent, or a server in front of the forum gave
// up on it, as with "504 Gateway Timeout".
function isUnanswered({ readyState, status, responseJSON }) {
  return (
    readyState === 0 ||
    (status >= 502 && status !== 503 && responseJSON === undefined)
  );
}

/**
 * @param {Function} [prefilter] — jQuery.ajaxPrefilter
 */
export function watchComposerRequests(prefilter = window.jQuery?.ajaxPrefilter) {
  prefilter?.((options, _original, jqXHR) => {
    let kind;
    try {
      kind = composerRequest(options);
    } catch {
      // Discourse has changed. Leave the request alone.
    }
    if (!kind) {
      return;
    }

    // By the time it fails, the member may have closed this box and be sending
    // something else. Discourse then shows the message with the next box.
    const { model } = service("composer");
    const press = kind === "reply" ? reply : edit;
    let sent = false;
    const { xhr: open, error: onError } = options;
    if (typeof open === "function") {
      options.xhr = (...args) => {
        const xhr = open(...args);
        // Only now can the forum have all of it.
        xhr.upload?.addEventListener("load", () => (sent = true));
        whenSilent(xhr, () => jqXHR.abort("timeout"));
        return xhr;
      };
    }

    options.error = (xhr, ...rest) => {
      if (isUnanswered(xhr)) {
        const closed = service("composer")?.model !== model;
        if (kind === "reply" && press?.topicId) {
          // After a closed box, only the same words are the same reply.
          lostReplies.push({ ...press, sent, told: closed });
        } else if (kind === "edit" && press) {
          lostEdits.set(press.id, press.raw);
        }
        // ajax() says nothing about the state 0.
        xhr.readyState = 4;
        xhr.responseJSON = {
          message: closed ? message("closed") : noAnswer(kind, sent, press),
        };
      }
      return onError?.(xhr, ...rest);
    };
  });
}

async function ask(url, data, unanswered) {
  try {
    return await ajax(url, {
      data,
      ignoreUnsent: false,
      returnXHR: true,
      timeout: SILENCE_MS,
    });
  } catch (error) {
    if (error?.jqXHR?.status && !isUnanswered(error.jqXHR)) {
      // The forum answers, but not this. Discourse decides, as ever.
      return null;
    }
    throw failure(unanswered);
  }
}

async function isPosted({ topicId, raw, at, sent }) {
  const username = service("current-user")?.username;
  const answer = await ask(
    `/t/${topicId}/${LAST_POSTS}.json`,
    { username_filters: username, include_raw: true },
    sent ? "reply" : "not_sent"
  );
  const view = answer?.result;
  const posts = view?.post_stream?.posts ?? [];
  // When the press was, by the clock of the forum. A member's may be wrong.
  const now = Date.parse(answer?.xhr?.getResponseHeader("Date")) || Date.now();
  const pressed = now - (Date.now() - at) - CLOCK_SLACK_MS;
  return [
    ...posts.filter((post) => post.username === username),
    // Those that wait for a moderator. The forum gives a member only their own.
    ...(view?.pending_posts ?? []),
  ].some(
    (post) => plain(post.raw) === raw && new Date(post.created_at) > pressed
  );
}

/**
 * Called with what a new post is about to send. Rejects when an earlier press
 * posted it after all.
 */
export async function beforeReply(props) {
  const next = {
    topicId: props?.topic_id,
    raw: plain(props?.raw),
    at: Date.now(),
  };
  for (const lost of lostReplies.filter((r) => r.topicId === next.topicId)) {
    const same = lost.raw === next.raw;
    // Other words may go out as a reply of their own, once the member knows.
    if (same || !lost.told) {
      if (await isPosted(lost)) {
        lost.told = true;
        throw failure(same ? "already_posted" : "already_posted_changed");
      }
      lostReplies = lostReplies.filter((r) => r !== lost);
    }
  }
  reply = next;
}

/**
 * Called on a post, with what an edit is about to send. An edit names the text
 * it started from, and the forum refuses it when the post has changed since. If
 * that was the member's own press, this edit starts from there.
 */
export async function beforeEdit(props) {
  const lost = lostEdits.get(this.id);
  if (lost !== undefined) {
    const post = (await ask(`/posts/${this.id}.json`, {}, "edit"))?.result;
    lostEdits.delete(this.id);
    if (post && plain(post.raw) === lost && props?.original_text) {
      props.original_text = post.raw;
    }
  }
  edit = { id: this.id, raw: plain(props?.raw) };
}
