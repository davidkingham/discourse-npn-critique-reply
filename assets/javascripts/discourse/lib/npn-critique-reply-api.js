import { ajax } from "discourse/lib/ajax";

// Longer than the forum ever takes. A connection that hangs must not hold the
// workspace for minutes: afterwards the forum can say whether it was posted.
const POST_MS = 30000;
const SETTLE_MS = 8000;

// Like ajax(), but it always settles. `timeout` alone isn't enough: ajax() may
// have to fetch a new security token first, and never settles when the
// connection drops then.
function ajaxWithin(ms, url, options) {
  let timer;
  return Promise.race([
    ajax(url, { ...options, timeout: ms, ignoreUnsent: false }),
    new Promise((_, reject) => {
      timer = setTimeout(() => reject(new Error("No answer")), ms + 1000);
    }),
  ]).finally(() => clearTimeout(timer));
}

/**
 * What ajax() resolved with. It resolves with nothing when the member turns out
 * to be signed out: Discourse shows its own message, and nothing was saved.
 */
export function answerOf(response) {
  if (response === undefined) {
    throw Object.assign(new Error("Signed out"), { signedOut: true });
  }
  return response;
}

// Thin wrapper around the critique-reply post endpoint. Discourse's ajax
// helper handles CSRF, JSON serialization, and X-CSRF-Token automatically,
// so this file is mostly here to give callers a typed boundary and a
// single place to update if the URL ever changes.
//
// `ignoreUnsent: false`, here and on the plugin's other saves and uploads:
// otherwise the helper never settles when the connection drops, and the
// workspace waits for the answer with its text locked.

/**
 * Create a normal Discourse reply on the given topic.
 *
 * @param {number} topicId
 * @param {string} raw — final reply text, already prefixed for the
 *   selected version if applicable. The server treats this as the
 *   authoritative post body.
 * @param {?string} selectedImageVersionKey — the modal's currently-
 *   selected version key ("original", "revision_2", ...). Server uses
 *   it only for future logging/metadata; permissions are independent.
 * @param {?object} visualNotes — optional NPN visual-annotation
 *   wrapper (schema_version / source / visual_output / annotations).
 *   The server stores this as a post custom field on the created
 *   reply. Pass null/undefined to skip metadata persistence (Post-
 *   without-visual-notes, text-only critiques, etc.). Sent as JSON
 *   so deeply-nested arrays round-trip cleanly.
 * @param {?object} processingExample — optional nested wrapper
 *   ({source, example_upload}). Server stores as the
 *   `npn_processing_example` post custom field. Pass null to skip.
 *   Same omit-when-absent pattern as visualNotes on the create path.
 * @param {?object} press — names this press of "Post Critique", see PostKeys.
 * @returns {Promise<{success: true, post: {id, post_number, topic_id, url}}>}
 */
export function postCritique(
  topicId,
  raw,
  selectedImageVersionKey,
  visualNotes = null,
  processingExample = null,
  voiceNote = null,
  press = null
) {
  const body = {
    ...press,
    raw,
    selected_image_version_key: selectedImageVersionKey ?? null,
  };
  if (visualNotes) {
    body.visual_notes = visualNotes;
  }
  if (processingExample) {
    body.processing_example = processingExample;
  }
  // Voice note (experimental): `{ upload, duration_ms, timeline, … }`
  // → `npn_voice_note` post custom field. Omitted when absent.
  if (voiceNote) {
    body.voice_note = voiceNote;
  }
  return ajaxWithin(POST_MS, `/npn-critique-reply/topics/${topicId}/replies`, {
    type: "POST",
    data: JSON.stringify(body),
    contentType: "application/json",
    processData: false,
    dataType: "json",
  });
}

/**
 * Whether a critique was posted, after `postCritique` got no answer. If there
 * is no post, the server also refuses a request that is still on its way.
 *
 * @param {number} topicId
 * @param {string[]} keys — those of the presses, see PostKeys.
 * @returns {Promise<?object>} the post, or null when nothing is posted. Throws
 *   when that can't be told.
 */
export async function settlePost(topicId, keys) {
  const response = await ajaxWithin(
    SETTLE_MS,
    `/npn-critique-reply/topics/${topicId}/replies/settle`,
    {
      type: "POST",
      data: { keys },
      dataType: "json",
    }
  );
  if (response?.post === undefined) {
    throw new Error("The answer doesn't say whether there is a post");
  }
  return response.post;
}

/**
 * Whether an error is the forum's own refusal. Without one, the connection
 * dropped, or something else answered, and the request may have worked.
 */
export function wasRefused(error) {
  const status = error?.jqXHR?.status;
  return status >= 400 && status < 500;
}

/**
 * The text of a posted critique, for editing it. Throws when it doesn't
 * come: an editor opened without it would replace the critique with
 * whatever is written next.
 *
 * @param {number} postId
 * @returns {Promise<Object>} the post, with its `raw`
 */
export async function loadPostText(postId) {
  const post = await ajax(`/posts/${postId}.json`, { ignoreUnsent: false });
  if (!post?.raw) {
    throw new Error("The post came without its text");
  }
  return post;
}

/**
 * Update a previously-posted critique reply. Server replaces both
 * the post's raw markdown (via PostRevisor) and the saved
 * npn_visual_notes payload. Same shape as postCritique but with one
 * deliberate difference: the `visual_notes` key is ALWAYS sent —
 * either with a payload (normal edit) or as explicit `null` (user
 * removed all annotations, or chose "Continue without visual notes"
 * in edit mode). The server treats the explicit `null` as the
 * signal to delete the post's `npn_visual_notes` custom field, so
 * the visible post body and the stored payload stay in sync.
 *
 * Create mode (`postCritique`) keeps the older behavior of omitting
 * the key for text-only critiques because there's nothing pre-
 * existing to clear on a brand-new post.
 *
 * @param {number} postId — the post being edited (NOT the topic id).
 * @param {string} raw
 * @param {?string} selectedImageVersionKey
 * @param {?object} visualNotes — pass null to explicitly clear the
 *   stored payload; pass a wrapper object to replace it.
 * @param {string[]} keys — those of this workspace, see PostKeys.
 * @returns {Promise<{success: true, post: {id, post_number, topic_id, url}}>}
 */
export function updateCritique(
  postId,
  raw,
  selectedImageVersionKey,
  visualNotes = null,
  processingExample = null,
  voiceNote = null,
  textDigest = null,
  keys = []
) {
  // Note: BOTH `visual_notes` and `processing_example` are always
  // present in the update body. Distinguishing "key absent" (preserve
  // existing) from "key present with null value" (clear) is how the
  // server knows to delete the matching custom field. See
  // `sync_visual_notes_for_update` / `sync_processing_example_for_update`.
  const body = {
    raw,
    selected_image_version_key: selectedImageVersionKey ?? null,
    visual_notes: visualNotes ?? null,
    processing_example: processingExample ?? null,
    // Always present, like the two above: null clears the stored
    // `npn_voice_note` when the critic removed the recording.
    voice_note: voiceNote ?? null,
    // Which text the workspace opened. The server refuses the update when the
    // post has been changed since.
    text_digest: textDigest ?? null,
    // Unless that was this very workspace.
    keys,
  };
  return ajaxWithin(POST_MS, `/npn-critique-reply/posts/${postId}/critique`, {
    type: "PUT",
    data: JSON.stringify(body),
    contentType: "application/json",
    processData: false,
    dataType: "json",
  });
}
