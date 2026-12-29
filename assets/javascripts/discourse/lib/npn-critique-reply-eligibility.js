// Shared eligibility for the critique-reply entry points — the footer
// "Start a Critique" button, the below-OP invitation panel, and the
// post-selection "Copy to Critique" button. One source of truth keeps the
// three from drifting on who may critique which topic.
//
// NOTE: the invitation panel layers its own
// `npn_critique_reply_show_below_op` kill-switch ON TOP of this. That's
// panel-specific and intentionally NOT included here.

import { get, set } from "@ember/object";

// Pipe-separated id lists (Discourse `list` settings serialize as
// "1|2|3"). Positive integers only; tolerates empty/invalid.
function parseIdList(value) {
  if (!value) {
    return [];
  }
  return value
    .toString()
    .split("|")
    .map((s) => parseInt(s, 10))
    .filter((n) => Number.isInteger(n) && n > 0);
}

// True when `topic` is a critique topic at all, whoever is looking: the
// category allow-list, or (empty list) submission metadata on the topic.
// The author's "Respond to critiques" button uses this directly — authors
// needn't be in the critic groups to answer their own critiques.
export function isCritiqueTopic({ topic, siteSettings } = {}) {
  if (!topic || !siteSettings?.npn_critique_reply_enabled) {
    return false;
  }
  const enabledCategoryIds = parseIdList(
    siteSettings.npn_critique_reply_enabled_category_ids
  );
  if (enabledCategoryIds.length === 0) {
    // Empty list → only topics whose serializer surfaced
    // `npn_critique_reply` metadata count as critique topics.
    // Older project topics without submission metadata still qualify when
    // the submissions plugin exposes their project images (tag fallback).
    return !!(topic.npn_critique_reply || topic.npn_project_images);
  }
  return enabledCategoryIds.includes(topic.category_id);
}

// True while the current user can't see the topic's first post, because it is
// hidden or its author deleted it. There is no photograph to work on then.
export function isPhotographHidden(topic) {
  return !!topic && !!get(topic, "npn_critique_reply_photograph_hidden");
}

// Whether `post` has parts that only the workspace can make again: marks and
// notes on the photograph, a processing example or a voice note. A critique of
// only words doesn't, and Discourse's own editor does all it needs.
export function hasWorkspaceParts(post) {
  return !!(
    post?.npn_visual_notes ||
    post?.npn_processing_example ||
    post?.npn_voice_note
  );
}

// Whether the current user has a saved draft on `topic`. The server says so when
// the page loads, and the workspace keeps it current from then on. It is on the
// topic because core removes a post's components while the post is far off
// screen. Reading through `get` lets the buttons follow a change.
export function hasSavedDraft(topic) {
  return !!topic && !!get(topic, "npn_critique_reply_has_draft");
}

export function rememberSavedDraft(topic, hasDraft) {
  set(topic, "npn_critique_reply_has_draft", !!hasDraft);
}

// True when the current user is the topic's author: it's their photograph.
//
// They may open the workspace, but nothing invites them to critique their own
// photograph. A saved draft and a quote (to answer a critique with marks on the
// photograph) still lead there.
export function isOwnPhotograph({ topic, currentUser } = {}) {
  const authorId = topic?.user_id ?? topic?.details?.created_by?.id;
  return !!authorId && authorId === currentUser?.id;
}

// True when the current user may open the critique workspace for `topic`.
// Mirrors the checks the footer button has always applied: feature on,
// topic open + repliable, photograph visible, category allow-list (empty → require
// `npn_critique_reply` metadata), and group allow-list (staff bypass; the
// server decides, see plugin.rb).
export function isCritiqueEligible({ topic, siteSettings, currentUser } = {}) {
  if (!topic) {
    return false;
  }
  if (!siteSettings?.npn_critique_reply_enabled) {
    return false;
  }
  if (topic.closed || topic.archived) {
    return false;
  }
  if (!topic.details?.can_create_post) {
    return false;
  }

  if (isPhotographHidden(topic)) {
    return false;
  }
  if (!isCritiqueTopic({ topic, siteSettings })) {
    return false;
  }

  return !!currentUser?.npn_critique_reply_can_critique;
}
