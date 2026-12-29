// Server-side critique workspace drafts.
// =================================================================
//
// Thin client wrapper around the plugin's draft endpoints
// (drafts_controller.rb). One active draft per (current_user, topic).
// The modal calls into this module on open (loadDraft), on meaningful
// state changes (scheduleSaveDraft, debounced), on success paths
// (deleteDraft), and on Discard (deleteDraft).
//
// Status states:
//   • idle    — no recent save activity
//   • saving  — debounced save in flight
//   • saved   — last save succeeded
//   • error   — last save failed (transient; UI doesn't block writing)
//
// The store deliberately does NOT debounce loadDraft — restores need
// to happen immediately on modal open. saveDraft is fired through a
// per-topic debounce timer, and once more as the page goes away.

import { ajax } from "discourse/lib/ajax";
import getURL from "discourse/lib/get-url";
import Session from "discourse/models/session";
import { answerOf } from "./npn-critique-reply-api";
import { recordPluginError } from "./npn-critique-reply-error-bus";
import { openImpatiently } from "./npn-critique-reply-silence";

export const DRAFT_AUTOSAVE_DEBOUNCE_MS = 1500;

// A save that failed goes out again after a while, and each time the wait
// doubles.
const SAVE_AGAIN_MS = 5000;
const SAVE_AGAIN_MAX_MS = 60000;

// Browsers refuse to finish a larger request once the page has gone (64 KB for
// all of a page's requests together).
const KEEPALIVE_MAX_BYTES = 60000;

export const DRAFT_STATUS = Object.freeze({
  IDLE: "idle",
  SAVING: "saving",
  SAVED: "saved",
  ERROR: "error",
});

// What a draft holds of the screen: what the critic looks at, and none of their
// work. As VIEW_FIELDS in draft_normalizer.rb.
const VIEW_FIELDS = [
  "selected_image_index",
  "active_writing_context",
  "large_image_view",
  "project_view",
  "ui",
];

// The critic's work in a draft, without what is merely on screen.
export function withoutView(payload) {
  const work = { ...payload };
  VIEW_FIELDS.forEach((field) => delete work[field]);
  return work;
}

// The saves that are on their way, and the delete that has to follow them, by
// topic. They outlive the workspace: a critique can be posted, and its topic
// opened again, before a slow save arrives. Also the discards on their way.
const savesUnderway = new Map();
const lateDeletes = new Map();
const discardsUnderway = new Map();

function draftEndpoint(topicId) {
  return `/npn-critique-reply/topics/${topicId}/draft.json`;
}

// Fetch the user's draft for `topicId`. Returns the draft hash on
// success, `null` when there is no draft (or it expired server-side),
// and re-throws on transport errors so callers can surface them.
export async function loadDraft(topicId) {
  await lateDeletes.get(topicId);
  // A draft that couldn't be discarded is still there.
  await discardsUnderway.get(topicId)?.catch(() => {});
  const response = await ajax(draftEndpoint(topicId), {
    type: "GET",
    ignoreUnsent: false,
    xhr: openImpatiently,
  });
  return answerOf(response)?.draft ?? null;
}

// One-shot save. Returns the server-normalized draft body so the
// caller can sync any server-side defaults (timestamps, dropped
// invalid annotations).
//
// Sent as `application/json` rather than the jQuery-default
// form-encoded body. Form-encoding round-trips deeply nested arrays
// (e.g. `draft[annotations][0][points][1][x_pct]`) through Rack with
// quirks that varied across jQuery + Rails versions and caused
// annotations to drop server-side. JSON has no such ambiguity.
//
// `leaving` is for a page on its way out: the request outlives it.
export async function saveDraft(topicId, payload, { leaving = false } = {}) {
  const save = sendSave(topicId, payload, leaving);
  const saves = savesUnderway.get(topicId) ?? new Set();
  savesUnderway.set(topicId, saves.add(save));
  try {
    return await save;
  } finally {
    saves.delete(save);
  }
}

async function sendSave(topicId, payload, leaving) {
  // Only waits when there is one: a page that closes sends its last save at
  // once or not at all.
  if (lateDeletes.has(topicId)) {
    await lateDeletes.get(topicId);
  }
  if (leaving && Session.currentProp("csrfToken")) {
    const body = [payload, withoutCopies(payload)]
      .map((draft) => JSON.stringify({ draft }))
      .find((json) => new Blob([json]).size <= KEEPALIVE_MAX_BYTES);
    if (body) {
      return sendAsThePageGoes(draftEndpoint(topicId), body);
    }
  }
  const response = await ajax(draftEndpoint(topicId), {
    type: "PUT",
    data: JSON.stringify({ draft: payload }),
    contentType: "application/json",
    processData: false,
    dataType: "json",
    ignoreUnsent: false,
    xhr: openImpatiently,
  });
  return answerOf(response)?.draft ?? null;
}

// Keeps what is on screen with the draft of this version, and leaves any other
// draft alone.
async function saveView(topicId, payload, version) {
  const view = Object.fromEntries(
    VIEW_FIELDS.map((field) => [field, payload[field]])
  );
  await ajax(`/npn-critique-reply/topics/${topicId}/draft/view.json`, {
    type: "PUT",
    data: JSON.stringify({ view, version }),
    contentType: "application/json",
    ignoreUnsent: false,
  });
}

// A draft carries its text and its marks a second time, for workspaces older
// than the fields that are read today. A long one is half the size without.
function withoutCopies(payload) {
  return { ...payload, critique_text: undefined, annotations: undefined };
}

// ajax() has no way to ask for this: a browser drops its requests with the page.
async function sendAsThePageGoes(url, body) {
  const response = await fetch(getURL(url), {
    method: "PUT",
    keepalive: true,
    headers: {
      "Content-Type": "application/json",
      "X-CSRF-Token": Session.currentProp("csrfToken"),
      "X-Requested-With": "XMLHttpRequest",
    },
    body,
  });
  if (response.status === 403) {
    // As ajax() does: the next save asks for a new token.
    Session.currentProp("csrfToken", null);
  }
  if (!response.ok) {
    throw new Error(`draft not saved: ${response.status}`);
  }
  return (await response.json()).draft ?? null;
}

// A save that is still on its way would bring the draft back, so another
// delete follows it.
//
// With `posted`, only the draft of that critique goes (see PostKeys). Resolves
// true when another draft is there.
export async function deleteDraft(topicId, posted) {
  const saves = [...(savesUnderway.get(topicId) ?? [])];
  if (saves.length) {
    const late = Promise.allSettled([lateDeletes.get(topicId), ...saves])
      .then(() => sendDelete(topicId, posted))
      .catch((error) =>
        recordPluginError("draft_late_delete", error, { topicId }, "warn")
      )
      .finally(() => {
        if (lateDeletes.get(topicId) === late) {
          lateDeletes.delete(topicId);
        }
      });
    lateDeletes.set(topicId, late);
  }
  const sent = sendDelete(topicId, posted);
  if (!posted) {
    discardsUnderway.set(topicId, sent);
  }
  try {
    return !!(await sent)?.kept;
  } finally {
    if (discardsUnderway.get(topicId) === sent) {
      discardsUnderway.delete(topicId);
    }
  }
}

function sendDelete(topicId, posted) {
  return ajax(draftEndpoint(topicId), {
    type: "DELETE",
    data: posted,
    ignoreUnsent: false,
  });
}

// Per-topic debounce scheduler. The modal calls this on every
// meaningful state change; we coalesce rapid successive calls into a
// single PUT after `DRAFT_AUTOSAVE_DEBOUNCE_MS` of silence.
//
// A payload that is stored already isn't sent again. By now the critic may have
// written more on another device, or discarded the draft in another tab. For the
// same reason, a change of the view alone never sends the work again.
//
// `stamp(payload)` returns what else to save with it, once for every save.
//
// `onStatus(status, error?, payload?, answer?)` is invoked with the DRAFT_STATUS
// strings above. The modal renders the small status indicator from those.
// SAVED carries the payload that was saved, since the critic may have gone
// on writing in the meantime, and the answer, whose `posted` is the post when
// these words are in one already.
//
// After ERROR it tries again by itself: when the browser says that it is back
// online, and now and then until it works. Only success is reported, so that the
// critic doesn't see "Saving…" over and over. Nobody may be looking at this page
// by then, so it never replaces a draft that was saved somewhere else since. Nor
// do the same words when this page is put away or closed: only new ones do.
//
// `version` is that of the draft the workspace opened with, or null when there
// was none. Without it, the draft couldn't be loaded and the critic started
// afresh, so the one that is there may go.
export class DraftAutosaver {
  constructor({
    topicId,
    onStatus,
    buildPayload,
    stamp,
    debounceMs = DRAFT_AUTOSAVE_DEBOUNCE_MS,
    againMs = SAVE_AGAIN_MS,
    version,
  }) {
    this.topicId = topicId;
    this.onStatus = onStatus || (() => {});
    this.buildPayload = buildPayload;
    this.stamp = stamp;
    this.debounceMs = debounceMs;
    this._timer = null;
    this._cancels = 0;
    this._destroyed = false;
    // Saves can overlap: how many were started, and the newest that arrived.
    this._started = 0;
    this._arrived = 0;
    // What the server has from here: the whole payload and the work in it, as
    // JSON, and the version of the draft. Null when it may have something else.
    this._stored = null;
    // What the save for a page on its way out holds, until it is answered.
    this._leavingWith = null;
    // The last save failed, and nothing has tried since.
    this._failed = false;
    this._againTimer = null;
    // The versions of the draft that this workspace may replace.
    this._versions = new Set([version]);
    // The work in the last save, and the work that isn't saved because there is
    // a draft from somewhere else.
    this._sentWork = null;
    this._heldBack = null;
    this._firstAgainMs = this._againMs = againMs;
    window.addEventListener("online", this._again);
  }

  // `payload` is what the workspace holds right after its draft was loaded.
  loaded(payload, version) {
    this._remember(payload, version);
  }

  // The next save goes out even if nothing has changed.
  forget() {
    this._stored = null;
    this._heldBack = null;
  }

  // Trigger a debounced save. Safe to call on every keystroke /
  // annotation change.
  schedule() {
    if (this._destroyed) {
      return;
    }
    if (this._timer) {
      clearTimeout(this._timer);
    }
    this._timer = setTimeout(() => {
      this._timer = null;
      this._flush();
    }, this.debounceMs);
  }

  // Force-flush any pending save, returning a promise.
  async flush() {
    if (this._timer) {
      clearTimeout(this._timer);
      this._timer = null;
    }
    return this._flush();
  }

  // The page is closing, or out of sight and may never come back: there is no
  // time to wait for the timer, or for a save that is on its way.
  saveAsPageGoes() {
    clearTimeout(this._timer);
    this._timer = null;
    this._flush({ leaving: true });
  }

  // For a draft that is being deleted: a save that is still on its way
  // reports nothing anymore.
  cancel() {
    this._cancels++;
    this.forget();
    this._stopTrying();
    if (this._timer) {
      clearTimeout(this._timer);
      this._timer = null;
    }
  }

  destroy() {
    this.cancel();
    this._destroyed = true;
    window.removeEventListener("online", this._again);
  }

  _again = async () => {
    if (!this._failed) {
      return;
    }
    this._stopTrying();
    const { _cancels: cancels, _started: started } = this;
    // The critic has gone on here, and that save tells how it went.
    const isOver = () =>
      this._destroyed || cancels !== this._cancels || started !== this._started;
    try {
      const draft = await loadDraft(this.topicId);
      if (this._versions.delete(undefined)) {
        this._versions.add(draft?.version);
      }
      if (isOver()) {
        return;
      }
      if (!draft || this._versions.has(draft.version)) {
        this._flush({ again: true });
      } else {
        this._heldBack = this._sentWork;
      }
    } catch (error) {
      if (!isOver() && !error?.signedOut) {
        this._tryAgainLater();
      }
    }
  };

  _tryAgainLater(ms = this._againMs) {
    this._failed = true;
    clearTimeout(this._againTimer);
    this._againTimer = setTimeout(this._again, ms);
    this._againMs = Math.min(this._againMs * 2, SAVE_AGAIN_MAX_MS);
  }

  _stopTrying() {
    this._failed = false;
    clearTimeout(this._againTimer);
  }

  _remember(payload, version) {
    this._stored = {
      json: JSON.stringify(payload),
      work: JSON.stringify(withoutView(payload)),
      version,
    };
  }

  async _flush({ leaving = false, again = false } = {}) {
    if (this._destroyed) {
      return null;
    }
    this._stopTrying();
    const payload = this.buildPayload?.();
    if (!payload) {
      return null;
    }
    const json = JSON.stringify(payload);
    if (json === this._stored?.json) {
      return null;
    }
    const work = JSON.stringify(withoutView(payload));
    if (this._stored?.version && work === this._stored.work) {
      return this._flushView(payload, json);
    }
    if (work === this._heldBack) {
      return null;
    }
    // A browser announces the leaving in up to three ways.
    const leavingWith = leaving ? json : null;
    if (leaving && leavingWith === this._leavingWith) {
      return null;
    }
    this._leavingWith = leavingWith;
    const turn = ++this._started;
    const cancels = this._cancels;
    const isCurrent = () => !this._destroyed && cancels === this._cancels;
    this.forget();
    this._sentWork = work;
    if (!again) {
      this.onStatus(DRAFT_STATUS.SAVING);
    }
    const stamp = this.stamp?.(payload);
    if (stamp) {
      this._versions.add(stamp.version);
    }
    try {
      const result = await saveDraft(
        this.topicId,
        { ...payload, ...stamp },
        { leaving }
      );
      if (isCurrent()) {
        // Another save or a discard may still replace it, also one from before
        // the workspace was opened again. A posted critique isn't stored.
        if (
          turn === this._started &&
          !savesUnderway.get(this.topicId)?.size &&
          !discardsUnderway.has(this.topicId) &&
          !result?.posted
        ) {
          this._remember(payload, result?.version);
        }
        this._againMs = this._firstAgainMs;
        this.onStatus(DRAFT_STATUS.SAVED, null, payload, result);
        if (turn < this._arrived) {
          // It may have replaced a newer one, so save what is there now.
          this.schedule();
        } else {
          this._arrived = turn;
        }
      }
      return result;
    } catch (error) {
      // Record the actual save failure on the plugin error bus so the
      // diagnostic report carries the network response / message —
      // the modal's _onDraftSaveStatus only sees the DRAFT_STATUS
      // enum, not the underlying error.
      recordPluginError(
        "draft_autosave_save",
        error,
        {
          topicId: this.topicId,
          status: error?.jqXHR?.status ?? null,
        },
        "warn"
      );
      // Nothing is lost when a newer save arrived.
      if (isCurrent() && turn > this._arrived) {
        if (!again) {
          this.onStatus(DRAFT_STATUS.ERROR, error);
        }
        if (leaving) {
          // The page is still here, or came back, maybe much later.
          this._tryAgainLater(this.debounceMs);
        } else if (turn === this._started && !error?.signedOut) {
          this._tryAgainLater();
        }
      }
      return null;
    } finally {
      if (leaving && this._leavingWith === leavingWith) {
        this._leavingWith = null;
      }
    }
  }

  // Nothing is lost when this fails, so the critic isn't told.
  async _flushView(payload, json) {
    this._stored.json = json;
    try {
      await saveView(this.topicId, payload, this._stored.version);
    } catch (error) {
      recordPluginError(
        "draft_view_save",
        error,
        { topicId: this.topicId },
        "warn"
      );
    }
    return null;
  }
}
