import { Textarea } from "@ember/component";
import Component from "@glimmer/component";
import { concat, fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { addObserver, removeObserver } from "@ember/object/observers";
import { getOwner } from "@ember/owner";
import didInsert from "@ember/render-modifiers/modifiers/did-insert";
import willDestroy from "@ember/render-modifiers/modifiers/will-destroy";
import { next, schedule } from "@ember/runloop";
import { service } from "@ember/service";
import { htmlSafe } from "@ember/template";
import { resolveAllShortUrls } from "pretty-text/upload-short-url";
import { tracked } from "@glimmer/tracking";
import UserAutocompleteResults from "discourse/components/user-autocomplete-results";
import DButton from "discourse/ui-kit/d-button";
import DEditor from "discourse/ui-kit/d-editor";
import DModal, {
  CLOSE_INITIATED_BY_SWIPE_DOWN,
} from "discourse/ui-kit/d-modal";
import { ajax } from "discourse/lib/ajax";
import dAutocomplete from "discourse/ui-kit/modifiers/d-autocomplete";
import dAvatar from "discourse/ui-kit/helpers/d-avatar";
import dIcon from "discourse/ui-kit/helpers/d-icon";
import { USER_OPTION_COMPOSITION_MODES } from "discourse/lib/constants";
import { isTesting } from "discourse/lib/environment";
import getURL, { getURLWithCDN } from "discourse/lib/get-url";
import { cook } from "discourse/lib/text";
import DiscourseURL from "discourse/lib/url";
import TextareaTextManipulation, {
  TextareaAutocompleteHandler,
} from "discourse/lib/textarea-text-manipulation";
import TrackedMediaQuery from "discourse/lib/tracked-media-query";
import userSearch from "discourse/lib/user-search";
import Composer from "discourse/models/composer";
import Draft from "discourse/models/draft";
import { and, eq, not, or } from "discourse/truth-helpers";
import { i18n } from "discourse-i18n";
import NpnCritiqueImageReference from "../npn-critique-image-reference";
import NpnCritiqueProcessingExampleImage from "../npn-critique-processing-example-image";
import NpnProjectWall from "../npn-project-wall";
import NpnCritiqueVoiceRecorder from "../npn-critique-voice-recorder";
import {
  buildVoiceNoteDraft,
  buildVoiceNotePayload,
  parseVoiceNoteFromRaw,
  PointerTimelineCapture,
  readVoiceCritique,
  revisionLine,
  transformKey,
  voiceNoteFromPayload,
  voiceNoteMarkdown,
} from "../../lib/npn-critique-reply-voice-note";
import {
  annotationLabelToBadgeSuffix,
  decorateAnnotationTokens,
} from "../../lib/npn-critique-reply-annotation-badges";
import {
  critiqueStyleLabel,
  feedbackFocusLabel,
} from "../../lib/npn-critique-reply-labels";
import { getQuestionsToConsider } from "../../lib/npn-critique-reply-prompts";
import {
  NPN_ERROR_EVENT,
  recentPluginErrors,
} from "../../lib/npn-critique-reply-error-bus";
import {
  loadPostText,
  postCritique as postCritiqueRequest,
  settlePost,
  updateCritique as updateCritiqueRequest,
  wasRefused,
} from "../../lib/npn-critique-reply-api";
import { richEditorLoads } from "../../lib/npn-critique-reply-rich-editor";
import WorkspaceUploads from "../../lib/npn-critique-reply-uploads";
import { rememberSavedDraft } from "../../lib/npn-critique-reply-eligibility";
import PostKeys from "../../lib/npn-critique-reply-post-keys";
import {
  buildVisualNotesCanvas,
  exportCanvasToBlob,
  loadImageForExport,
  uploadVisualNotesBlob,
} from "../../lib/npn-critique-reply-visual-notes";
import {
  buildProcessingExamplePayload,
  composeProcessingExampleRaw,
  normalizeProcessingExampleFromServer,
  processingExampleFilename,
  processingExampleSourceFilename,
  uploadProcessingExampleFile,
  wrapProcessingExampleError,
} from "../../lib/npn-critique-reply-processing-example";
import {
  MAX_ATTENTION_PULL_COUNT,
  MAX_DIRECTION_ARROW_COUNT,
  MAX_EYE_PATH_COUNT,
  MAX_EYE_PATH_POINTS,
  MAX_RELATIONSHIP_ARROW_COUNT,
  MAX_STRONG_AREA_COUNT,
  annotationsToAttentionPulls,
  annotationsToDirectionArrows,
  annotationsToPins,
  annotationsToRelationshipArrows,
  annotationsToStrongAreas,
  annotationToCrop,
  annotationToEyePath,
  attentionPullsToAnnotations,
  directionArrowsToAnnotations,
  nextEyePathId,
  nextEyePathLabel,
  buildVisualAnnotationPayload,
  cropToAnnotation,
  eyePathToAnnotation,
  eyePathsToAnnotations,
  nextAttentionPullLabel,
  nextDirectionArrowLabel,
  nextRelationshipArrowLabel,
  nextStrongAreaLabel,
  pinsToAnnotations,
  relationshipArrowsToAnnotations,
  strongAreasToAnnotations,
} from "../../lib/npn-critique-reply-annotation-schema";
import didUpdate from "@ember/render-modifiers/modifiers/did-update";
import {
  DRAFT_STATUS,
  DraftAutosaver,
  deleteDraft as deleteServerDraft,
  loadDraft as loadServerDraft,
  withoutView,
} from "../../lib/npn-critique-reply-drafts";
import {
  ACTIONS as IMAGE_TRANSFORM_ACTIONS,
  IDENTITY_TRANSFORM,
  applyTransformToImage,
  composeTransform,
  isIdentityTransform,
  normalizeTransform,
  transformAnnotationPercentages,
} from "../../lib/npn-critique-reply-image-transform";

// localStorage key for the "More ideas" expanded state. The legacy
// `prompts-hidden` / `prompts-expanded` keys are gone — the section
// no longer collapses entirely (it's quiet enough to leave open),
// and the expanded view is now "show More ideas groups" instead of
// "show all 6 prompts vs first 3."
const STORAGE_KEY_MORE_IDEAS = "npn-critique-reply.more-ideas-expanded";

// Per-user "seen once" flag for the reassurance hint shown the first time
// adding a visual note auto-switches the writing context to Image Notes
// (so critics don't think their Overall Critique was lost). Device-local
// via readBool/writeBool; the current user's id is appended to the key so
// separate accounts on a shared browser each see it once.
const STORAGE_KEY_CONTEXT_HINT_SEEN =
  "npn-critique-reply.context-switch-hint-seen";

// Large-image view enum. Drives which image the left pane shows at
// full size — the photographer's reference (with annotations) or the
// critic's uploaded processing example (no annotations in v1).
// String values are persisted in drafts so they need to stay stable.
const LARGE_IMAGE_VIEW_REFERENCE = "reference";
const LARGE_IMAGE_VIEW_PROCESSING_EXAMPLE = "processing_example";
const LARGE_IMAGE_VIEWS = Object.freeze([
  LARGE_IMAGE_VIEW_REFERENCE,
  LARGE_IMAGE_VIEW_PROCESSING_EXAMPLE,
]);

// Writing-context switcher values. The right-side textarea edits one of
// these at a time. Persisted in drafts (DraftNormalizer whitelists the
// same two strings), so they must stay stable.
const WRITING_CONTEXT_OVERALL = "overall";
const WRITING_CONTEXT_IMAGE = "image";

// Tells our own question apart from other messages in the shared dialog.
const QUESTION_CLASS = "npn-critique-leave-question";
// How long closing waits for the draft to save before it asks.
const LEAVE_SAVE_MS = 5000;
// How long loading the saved work may take before the workspace says that it's
// loading, and before it offers a way on.
const LOAD_SLOW_MS = 600;
const LOAD_MS = 5000;
// After a press of "Post Critique" that got no answer: how often the workspace
// asks what became of it, and when it lets the critic go on meanwhile.
const SETTLE_AGAIN_MS = isTesting() ? 20 : 3000;
const SETTLE_LOCK_MS = isTesting() ? 400 : 10000;
// How long the page behind may take to show a critique that is posted.
const REFRESH_MS = 5000;
const DISCARD_MS = 5000;

const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

const PROJECT_VIEW_WALL = "wall";
const PROJECT_VIEW_FOCUS = "focus";

// Pull the numeric suffix off an id like "attention_pull_3" → 3. Used
// only during draft restore so newly-created markers don't collide
// with restored ones.
function extractIdSuffix(id) {
  const m = typeof id === "string" ? id.match(/_(\d+)$/) : null;
  return m ? parseInt(m[1], 10) : null;
}

// Safe localStorage helpers — Safari private mode, sandboxed iframes,
// and disabled storage all throw on access. We always fall back rather
// than break the modal.
function readBool(key, fallback) {
  try {
    const raw = window.localStorage?.getItem(key);
    if (raw === null || raw === undefined) {
      return fallback;
    }
    return raw === "true";
  } catch (_e) {
    return fallback;
  }
}

function writeBool(key, value) {
  try {
    window.localStorage?.setItem(key, value ? "true" : "false");
  } catch (_e) {
    // Storage unavailable / quota / disabled — silently skip.
  }
}

function readNumber(key, fallback) {
  try {
    const raw = window.localStorage?.getItem(key);
    if (raw === null || raw === undefined || raw === "") {
      return fallback;
    }
    const n = parseFloat(raw);
    return Number.isFinite(n) ? n : fallback;
  } catch (_e) {
    return fallback;
  }
}

function writeNumber(key, value) {
  try {
    window.localStorage?.setItem(key, String(value));
  } catch (_e) {
    // Storage unavailable / quota / disabled — silently skip.
  }
}

// Docked-experiment panel height (px) persisted across opens. Only used
// when the `npn_critique_reply_docked_experiment` site setting is on —
// the docked workspace can be dragged taller/shorter by its top-edge
// grippie, and the chosen height is remembered. Min keeps the header +
// footer usable; max stops at the site header (like the core composer's
// `100vh - var(--header-offset)`), so the panel grows right up to the
// header without overlapping it.
const STORAGE_KEY_DOCKED_HEIGHT = "npn-critique-reply.docked-height";
const DOCKED_MIN_HEIGHT = 220;
// The workspace fills a window lower than this by itself. Up to 720px wide
// there is one column, which fills the window anyway.
const SHORT_WINDOW = "(min-width: 721px) and (max-height: 599.98px)";
// Fallback site-header height (~4em) when `--header-offset` can't be read,
// matching the core composer's `var(--header-offset, 4em)`.
const DOCKED_HEADER_FALLBACK_PX = 64;

// Critique workspace modal. Two-column on desktop, stacked on mobile.
//
// New in this step: "Post Critique" creates a real Discourse reply via a
// plugin endpoint that wraps PostCreator. The composer is no longer the
// destination — the workspace IS the writing surface. We keep an "Open
// normal reply" escape hatch (with a confirmation when the textarea has
// unsaved text) so users can always fall back to the standard composer.
//
// Step boundaries:
//   - No markup tools, no DEditor, no ProseMirror.
//   - No custom post type — the reply is a normal Discourse post.
//   - We never bypass Guardian or PostCreator validations (server checks).
//   - `critiqueText` is modal-local only; we don't autosave anywhere.

// Broadcast on this event whenever the workspace finds, saves or clears a
// server-side draft. The dock listens. The footer buttons and the panel under
// the photograph follow the topic itself, see `rememberSavedDraft`.
// Payload: `{ topicId, hasDraft }`.
export const DRAFT_CHANGED_EVENT = "npn-critique-reply:draft-changed";
// Fired once a NEW critique (not an edit) has been posted from the
// workspace, so the footer buttons can switch from "Start a Critique" to
// "Reply to topic" without a page reload. Payload: `{ topicId }`.
export const CRITIQUE_POSTED_EVENT = "npn-critique-reply:critique-posted";

// Per-image annotation snapshots. Shallow-clone each annotation array
// so a saved snapshot doesn't share refs with the active tracked
// state — otherwise a later push into the active array would mutate
// the snapshot in place and corrupt the per-image cache.
function cloneAnnotationArray(arr) {
  if (!Array.isArray(arr)) {
    return [];
  }
  return arr.map((a) => (a && typeof a === "object" ? { ...a } : a));
}

// Eye paths have a nested `points` array that needs its own clone so
// editing the active path doesn't reach back through the snapshot.
function cloneEyePathsForSnapshot(paths) {
  if (!Array.isArray(paths)) {
    return [];
  }
  return paths.map((p) => ({
    ...p,
    points: Array.isArray(p.points)
      ? p.points.map((pt) => ({ ...pt }))
      : [],
  }));
}

// Used in debug logs only — quick count of annotations across all
// arrays in a snapshot.
function countSnapshotAnnotations(snapshot) {
  if (!snapshot) {
    return 0;
  }
  return (
    (snapshot.notes?.length ?? 0) +
    (snapshot.crop ? 1 : 0) +
    (snapshot.eyePaths?.length ?? 0) +
    (snapshot.attentionPulls?.length ?? 0) +
    (snapshot.strongAreas?.length ?? 0) +
    (snapshot.directionArrows?.length ?? 0) +
    (snapshot.relationshipArrows?.length ?? 0)
  );
}

function snapshotHasAnnotations(snapshot) {
  return countSnapshotAnnotations(snapshot) > 0;
}

// Where this page sits in the browser's history, if the browser knows. A
// private window in Safari goes on naming the page that was loaded first.
function historyIndex() {
  const entry = window.navigation?.currentEntry;
  return entry?.url === window.location.href ? entry.index : undefined;
}

// DEditor also hands on the "change" of a field inside the rich editor, such as
// the description of a photograph or the language of a code block. The value of
// that field isn't the critic's text.
function isFromInnerField(event) {
  return (
    event instanceof Event && !event.target.matches("textarea.d-editor-input")
  );
}

export default class NpnCritiqueReplyModal extends Component {
  @service siteSettings;
  @service a11y;
  @service currentUser;
  @service toasts;
  @service dialog;
  @service appEvents;
  @service router;
  @service modal;
  // Core's global (Mousetrap) topic shortcuts. We pause them for the
  // lifetime of an open workspace so keys like `b` (bookmark), `r`
  // (reply), arrow navigation, and Enter don't leak through to the
  // topic underneath while the critic is writing — the docked workspace
  // keeps the topic interactive, so focus can sit on the canvas/buttons
  // (not a text field) where Mousetrap's input-exclusion wouldn't help.
  @service keyboardShortcuts;
  // Owns the minimized-workspace session + dock. Minimize hands off to it
  // after a confirmed draft save; the dock reads it to offer Resume.
  @service npnCritiqueWorkspace;

  // Set by the Textarea's {{didInsert}} hook below. `#textManipulation`
  // is the Discourse helper that owns cursor/selection logic for
  // programmatic writes (link insertion); `#textarea` is just the DOM
  // node so we can dispatch a synthetic `input` event after writes
  // and so the autocomplete `afterComplete` callback can refocus.
  #textarea = null;
  #textManipulation = null;
  // True once DEditor (the rich-editor experiment) has handed us its
  // unified TextManipulation via @onSetup. Both of DEditor's sub-modes
  // (WYSIWYG and Markdown) share that interface and fire @change on
  // programmatic writes, so when this is set the insert helpers route
  // through `#textManipulation` and skip the textarea-only `.value` /
  // synthetic-`input` plumbing. Stays false on the legacy textarea path.
  #usingDEditor = false;

  // Uploads what is pasted or dropped into the writing box.
  _uploads = new WorkspaceUploads(this, () => this._texts());

  // Inline Insert-link form state. The form lives INSIDE this modal
  // (it replaces the toolbar row when open) instead of opening a
  // DModal on top — Discourse's modal service replaces the active
  // modal rather than stacking it, so a sub-modal would dismiss the
  // critique workspace and any unflushed state. Keeping the helper
  // inline avoids that entirely.
  //   linkFormOpen     — toggles the form's visibility
  //   linkFormUrl      — bound to the URL input
  //   linkFormText     — bound to the optional link-text input; the
  //                      currently-selected textarea text pre-fills it
  //                      when the form opens
  //   _linkPreservedSelection — { start, end } captured at open time
  //                      so a re-focus of the URL input doesn't lose
  //                      the textarea's selection range
  @tracked linkFormOpen = false;

  // Suggest-a-Sequence (project critiques). The builder lives in
  // discourse-npn-submissions and is rendered INLINE here, like the link
  // form, because opening another modal would replace this workspace.
  // `_sequencePreservedSelection` mirrors `_linkPreservedSelection`.
  @tracked sequenceBuilderOpen = false;

  // Project critiques: the left pane shows the whole project ("wall") by
  // default; opening one image ("focus") shows the familiar single-image view
  // with the visual tools. `projectSuggestion` is the critic's "Suggest a
  // hang" work in progress ({ label, order, ranks, hang }); both are saved
  // with the draft. `legacyEditTags` holds keep/cut tags from a draft saved
  // before "Suggest a hang" replaced them: the wall says so, and they seed
  // the tool when it's opened.
  @tracked projectView = PROJECT_VIEW_WALL;
  @tracked projectSuggestion = null;
  @tracked legacyEditTags = null;
  @tracked sequenceBuilderInitial = null;
  _sequencePreservedSelection = null;
  @tracked linkFormUrl = "";
  @tracked linkFormText = "";

  // Rich-editor experiment only: whether DEditor's formatting toolbar is
  // revealed. It's hidden by default (the writing surface stays calm) and
  // the "Aa" toggle shows it — which also surfaces the built-in
  // Markdown/WYSIWYG switch that lives in that toolbar.
  @tracked critiqueToolbarOpen = false;
  // What the critic chose with the fullscreen button: true, false, or null
  // for no choice yet. See `isFullscreen`.
  @tracked _fullscreenChoice = null;
  _shortWindow = new TrackedMediaQuery(SHORT_WINDOW);
  _linkPreservedSelection = null;

  // Docked-experiment resize state (gated by the
  // `npn_critique_reply_docked_experiment` setting). `_dockedHeightPx`
  // is the dragged panel height in pixels; null means "use the CSS
  // default" (60vh) until the critic drags the grippie or a persisted
  // value is restored. `_dockedResizing` toggles a class that disables
  // transitions + text-selection while a drag is in flight.
  @tracked _dockedHeightPx = readNumber(STORAGE_KEY_DOCKED_HEIGHT, null);
  @tracked _dockedResizing = false;
  // Bound pointer handlers, attached to window during a grippie drag so
  // the drag keeps tracking even when the cursor leaves the handle.
  #dockedPointerMove = null;
  #dockedPointerUp = null;
  // Bound window-resize handler that re-clamps the panel height so the
  // grippie can't end up scrolled off the top after the window shrinks.
  #dockedWindowResize = null;

  // Writing state --------------------------------------------------------
  //
  // The right-side textarea is a SINGLE field that switches between two
  // contexts instead of holding one mixed body:
  //   • overallCritiqueText — the critic's response to the work as a
  //     whole, never tied to an image. Renders once at the top of the
  //     post.
  //   • per-image notes — commentary tied to a specific image's visual
  //     notes. The ACTIVE image's notes live in `_activeImageNotes`
  //     (tracked, drives the textarea); every other image's notes sit
  //     in `_imageNotesByImageIndex` cold storage, keyed by the same
  //     0-based image index used for annotations / transforms / drafts.
  //
  // `activeWritingContext` picks which one the textarea reads/writes via
  // the `activeWritingText` getter/setter. This replaces the old single
  // `critiqueText` body that was split by annotation-token position at
  // post time — separation is now explicit in the model and the UI.
  @tracked overallCritiqueText = "";
  @tracked _activeImageNotes = "";
  _imageNotesByImageIndex = new Map();
  @tracked activeWritingContext = WRITING_CONTEXT_OVERALL;
  // Sticky reveal flag for the Image/Visual Notes writing context. A
  // fresh critique opens with ONLY Overall Critique; the second context
  // is revealed once the first annotation is created (see
  // `_appendToImageNotes`) or when a draft/edit restores image content.
  // Once revealed in a session it stays available so deleting the last
  // annotation never yanks away a context the critic just used (and any
  // image-note text would keep it available regardless via
  // `hasAnyImageNotes`).
  @tracked _imageNotesRevealed = false;

  // One-time reassurance hint: shown the first time adding a visual note
  // auto-switches the view from Overall Critique to Image Notes, so critics
  // realize their written critique is safe under the other tab (a real user
  // thought she'd lost hers). Only fires when there was Overall text to
  // "lose" and the per-user seen-flag isn't set. See `_appendToImageNotes`.
  @tracked _contextSwitchHintVisible = false;

  // Post Critique state. `isPosting` disables the action buttons + close
  // path while the request is in flight; `errorMessage` is shown inline
  // above the textarea on failure so the user's draft is preserved.
  @tracked isPosting = false;
  @tracked errorMessage = null;

  // A press of "Post Critique" can work without an answer (see _settle).
  //   _postKeys — names the presses and the saved drafts, so that the forum
  //               can tell which words are posted.
  //   _posted   — this critique's post, when it doesn't have what stands in the
  //               workspace. The next press updates that post.
  //   _unsettled — a press got no answer, and it isn't known yet what became
  //                of it.
  //   _settling — counts up to call off a search for the post.
  //   _withoutVisualNotes — the latest press left them out.
  //   _discarding — a discard on its way, as a promise.
  //   _givenUp — true until that discard is done: these words aren't saved.
  _postKeys = new PostKeys();
  @tracked _posted = null;
  _unsettled = false;
  _settling = 0;
  _withoutVisualNotes = false;
  _discarding = null;
  _givenUp = false;

  // Preview Critique state. The primary footer action enters this
  // intermediate view before any post / update request fires, so the
  // critic can see the composed result first. `_previewSnapshot` holds
  // the locally-rendered preview payload (flattened visual notes as an
  // object URL, processing example URL, trimmed text) so we don't have
  // to re-export on every render. `previewBuilding` gates the button
  // while the canvas export runs.
  @tracked previewMode = false;
  @tracked previewBuilding = false;
  @tracked _previewSnapshot = null;
  // Inline validation message (shown when user clicks Post Critique with
  // empty textarea — distinct from server errors).
  @tracked validationMessage = null;
  // Async status during multi-stage flows (preparing visual notes,
  // uploading, posting). Drives a separate inline banner so the critic
  // sees progress and can tell why the modal is briefly disabled.
  @tracked statusMessage = null;

  // Version selector state. null means "use the server's default
  // key" — see `selectedVersionKey` getter for the fallback chain.
  // Explicit selectVersion / _restoreDraft / version-aware switches
  // write a concrete key here.
  @tracked _selectedVersionKey = null;

  // Multi-image picker state. Submissions can carry up to 5 images;
  // index 0 is the primary image (and the one the version-selector
  // chain applies to). Each image keeps its own annotations — the
  // active image's state lives in the tracked notes/crop/eyePaths
  // etc. fields, and the per-image snapshot map below holds the
  // others.
  @tracked _selectedImageIndex = 0;

  // Per-image annotation snapshots. Map<number, AnnotationSnapshot>.
  // Plain field (not @tracked) because the active image's tracked
  // fields are what drive the UI; this map is cold storage that
  // gets read/written only during image switches, draft save, draft
  // restore, and Post Critique. AnnotationSnapshot shape matches
  // _snapshotCurrentAnnotations.
  _annotationsByImageIndex = new Map();

  // Active image's rotate/flip state. Coordinates of every visible
  // annotation are in this post-transform space — `effectiveImageUrl`
  // serves the rebaked bitmap, and the modal applies the matching
  // transform to in-memory coordinates whenever the user clicks an
  // action in the transform menu. Stored on the visual-notes payload
  // so edit-reopen can rebake the same view and land annotations on
  // the right pixels.
  @tracked _imageTransform = { ...IDENTITY_TRANSFORM };

  // Per-image transform snapshots, parallel to
  // `_annotationsByImageIndex`. Identity is represented by the
  // absence of an entry.
  _imageTransformsByImageIndex = new Map();

  // Cached HTMLImageElement of each image's ORIGINAL (un-transformed)
  // source. Repeated transforms always rebake from this — never from
  // the last rebake — so JPEG artifacts don't compound across rotations.
  _originalImageElementsByImageIndex = new Map();

  // Cached data URL of each image's last rebaked bitmap. The
  // `effectiveImageUrl` getter reads from here when present so the
  // <NpnCritiqueImageReference /> component receives the transformed
  // pixels without any other code path needing transform-awareness.
  @tracked _transformedImageUrls = new Map();

  // Rotate / Flip menu open/closed flags. Two separate menus on the
  // toolbar, one for each axis of the transform, so each labeled
  // button only surfaces its own actions. Both share the same
  // unified `_imageTransform` state — the menus are just two views
  // onto the same underlying transform.
  @tracked _rotateMenuOpen = false;
  @tracked _flipMenuOpen = false;
  // In-flight guard for the async rebake. While set, every transform
  // action is disabled to prevent stacking concurrent rebakes.
  @tracked _imageTransformApplying = false;

  // "More ideas" expansion state for the Questions-to-consider panel.
  // Single dimension now: false (default) → show only the 3 default
  // questions; true → also show the grouped "More ideas" bank below.
  // Persisted to localStorage so the modal remembers the critic's
  // preference across opens. localStorage reads sit inside a try/catch
  // because some browsing contexts (Safari private mode, third-party
  // iframes) throw on access.
  @tracked moreIdeasExpanded = false;

  // Visual Notes / Crop Suggestion state. Modal-local only — never
  // persisted, never sent to the server, never written into the post
  // body. The Konva stage consumes this state and renders.
  //
  //   notes              — pin array { number, xPct, yPct }
  //   selectedPinNumber  — stable; gaps preserved across removals
  //   crop               — single crop object { xPct, yPct, widthPct,
  //                         heightPct, aspectRatio } or null
  //   cropSelected       — true when the crop is the "current" annotation
  //                         for toolbar purposes (mutex with pin select)
  //   visualMode         — null | "numbered_notes" | "crop_suggestion"
  //                         Exactly one tool active at a time per spec.
  @tracked notes = [];
  @tracked selectedPinNumber = null;
  @tracked crop = null;
  @tracked cropSelected = false;
  @tracked visualMode = null;
  // User-chosen aspect ratio for the crop tool. Applies to new crops
  // and to resize operations on the existing crop. "free" means no
  // constraint. The Konva stage owns the geometry snapping; the modal
  // just tracks the user's intent and propagates it.
  @tracked cropAspectRatio = "free";

  // Eye-path / Visual Flow tool state. `eyePaths` is an array of
  // `{ id, label, points: [{ number, xPct, yPct }], noteText? }`.
  // `selectedEyePathId` is null or the id of the currently-selected
  // path (mirrors the attention-pull / strong-area selection pattern
  // since there are multiple paths now). `_activeEyePathId` tracks
  // the path being constructed in the current eye_path mode session
  // — set on the first click that starts a new path, cleared when
  // leaving eye_path mode so a re-entry begins a new session.
  @tracked eyePaths = [];
  @tracked selectedEyePathId = null;
  _activeEyePathId = null;
  // Track that the second-point popover has already opened for the
  // current path session. Reset on each entry into eye_path mode so
  // each new path triggers exactly one description prompt.
  _eyePathStarterInserted = false;
  // Create vs edit sub-state of eye_path mode. True = the next
  // empty-canvas gesture draws a new path (and existing paths are
  // inert). False = the path is finished — its waypoints become
  // draggable / selectable and no new path is started. Committing a
  // path flips this to false (one path per gesture, per user
  // request); the explicit "New eye path" action flips it back to
  // true. Entry into the tool sets it from whether a path already
  // exists. Tracked so the Konva stage re-renders when it changes.
  @tracked eyePathCreating = true;

  // Attention Pull state. `attentionPulls` is an array of
  // `{ id, xPct, yPct, widthPct, heightPct }`. `selectedAttentionPullId`
  // is null or the id of the currently-selected marker. The starter
  // text is inserted into the textarea once per modal session on the
  // FIRST attention pull (no per-marker insertion).
  @tracked attentionPulls = [];
  @tracked selectedAttentionPullId = null;
  // Monotonic id counter — never decrements, so removed-then-recreated
  // markers get fresh ids. Labels are independent (max-suffix+1 of
  // current pulls); see `nextAttentionPullLabel` in the schema.
  _attentionPullIdCounter = 0;

  // Strong Area state. Twin of attention pull: same shape, same
  // popover pattern, different kind/label/styling. Markers are
  // observational/supportive — the positive counterpart to attention
  // pull.
  @tracked strongAreas = [];
  @tracked selectedStrongAreaId = null;
  _strongAreaIdCounter = 0;

  // Direction Arrow state. Drag-to-create like attention pull, but
  // the stored shape is two endpoints (x1/y1 → x2/y2) instead of a
  // bounding rect. `D<N>` labels. Same popover-on-create flow as
  // attention pull: open near the head (end) point on placement.
  @tracked directionArrows = [];
  @tracked selectedDirectionArrowId = null;
  _directionArrowIdCounter = 0;

  // Relationship Arrow state. Twin of Direction Arrow but renders
  // with arrowheads on BOTH ends and uses `R<N>` labels — for "these
  // areas relate / echo / balance / compete with each other" instead
  // of one-way direction.
  @tracked relationshipArrows = [];
  @tracked selectedRelationshipArrowId = null;
  _relationshipArrowIdCounter = 0;

  // Note popovers for attention pull and eye path mirror the pin
  // popover pattern: open immediately after the user creates / first
  // commits the annotation, capture optional descriptive text, append
  // to the textarea on Add note, do nothing on Skip. State shape:
  //   { id, anchorXPct, anchorYPct }
  // for attention pull (id matches the pull's), and
  //   { anchorXPct, anchorYPct }
  // for eye path. anchorXPct/anchorYPct are relative to the image and
  // drive the popover's on-image positioning.
  @tracked pendingAttentionPullPopover = null;
  @tracked pendingAttentionPullPopoverText = "";
  @tracked pendingStrongAreaPopover = null;
  @tracked pendingStrongAreaPopoverText = "";
  @tracked pendingEyePathPopover = null;
  @tracked pendingEyePathPopoverText = "";
  // Arrow popovers anchor at the arrowhead (x2/y2 for both kinds —
  // for relationship arrows either end would work, but we pin to
  // the just-released endpoint for consistency with the drag motion).
  @tracked pendingDirectionArrowPopover = null;
  @tracked pendingDirectionArrowPopoverText = "";
  @tracked pendingRelationshipArrowPopover = null;
  @tracked pendingRelationshipArrowPopoverText = "";
  // Crop popover — anchors at the centre of the crop rectangle so the
  // textbox doesn't visually compete with the dimmed area outside it.
  @tracked pendingCropPopover = null;
  @tracked pendingCropPopoverText = "";

  // When set, a pin was just placed and the inline note popover is
  // open near it. Holds { number, xPct, yPct } — the same shape the
  // image-reference uses to position the popover. The pin itself
  // already exists in `this.notes`; this property is purely UI state
  // for the popover. Going null closes the popover.
  @tracked pendingPin = null;
  // Bound to the popover's input field. Cleared whenever pendingPin
  // resets so the next pin starts with an empty input.
  @tracked pendingPinNoteText = "";

  // Set to "post" or "edit" when the last failure came from the visual-
  // notes pipeline (load/export/upload). The error banner shows a
  // matching fallback button only when this is set. Cleared on every
  // new action attempt and on success.
  @tracked visualNotesFailureContext = null;

  // ---- Self-service diagnostics --------------------------------------
  //
  // When the user hits a failure that's hard to diagnose remotely (visual
  // notes upload, post creation, draft restore, …), the modal stashes a
  // structured snapshot here. The error banner exposes a small "Copy
  // diagnostic" button that copies a markdown code block of the whole
  // report — the user pastes it back to us in one click instead of us
  // walking them through opening devtools + reading the console.
  //
  // Snapshot rolls forward as the user works:
  //   • _lastExportDiagnostic   — set by the visual-notes export step
  //   • _lastUploadDiagnostic   — set by the upload step
  //   • _lastFailureReport      — populated when something throws; the
  //                                copy button reads from this
  //   • _errorHistory           — last N recorded errors so chained
  //                                failures (e.g. draft autosave failing
  //                                BEFORE post submit) are all visible
  //                                in the report
  @tracked _lastFailureReport = null;
  _lastExportDiagnostic = null;
  _lastUploadDiagnostic = null;
  _errorHistory = [];
  _unhandledRejectionHandler = null;
  _windowErrorHandler = null;

  // -- Processing Example state ----------------------------------------
  //
  // Workflow: critic downloads the reference image, processes it
  // externally, uploads one example. Stored separately from visual
  // notes — different lifecycle, different validation, no canvas
  // baking. See npn-critique-reply-processing-example.js for the
  // post-body composition + payload helpers.
  //
  //   processingExample          — flat client model:
  //                                 { sourceImageVersionKey, sourceImageVersionLabel,
  //                                   uploadId, url, shortUrl, filename }
  //                                 or null when no example is attached.
  //   processingExampleUploading — true while an upload request is in
  //                                flight (disables the controls).
  //   processingExampleError     — { stage, message } when the last
  //                                upload failed; cleared on retry.
  //   keptExample                — the chosen file that got no answer, until
  //                                the critic tries again or removes it.
  @tracked processingExample = null;
  // Voice note (experimental, `npn_critique_reply_voice_note_experiment`):
  // the uploaded recording (plus its pointer timeline), or null. Saved
  // with the server draft as `voice_note`, so it survives minimizing,
  // closing and resuming on another device.
  @tracked voiceNote = null;
  // Live pointer capture for the take in progress (null between takes).
  @tracked _voicePointerCapture = null;
  @tracked processingExampleError = null;
  @tracked keptExample = null;
  // The file on its way, and its upload, which Post waits for.
  @tracked _uploadingExample = null;
  _exampleUpload = null;
  // What Post said when the example didn't make it.
  _heldBackMessage = null;

  // -- Mobile disclosure state -----------------------------------------
  //
  // On narrow viewports the workspace collapses two compact areas
  // behind tap-to-expand summaries so the user reaches the writing
  // area sooner. State is shared across viewports — the disclosure
  // BEHAVIOUR is gated entirely by the CSS media query, so toggling
  // these on a wide screen is a no-op while still tracking intent
  // for a later resize.
  //
  //   mobileVisualToolsOpen        — controls the Visual tools panel
  //                                  (toolbar + secondary row). Defaults
  //                                  to true so the tools are visible on
  //                                  mobile without a tap-to-expand; the
  //                                  summary still collapses them if the
  //                                  critic wants the writing area sooner.
  //   mobileProcessingExampleOpen  — controls the Processing Example
  //                                  panel at the very bottom of the
  //                                  modal. Defaults to false so the
  //                                  workspace lands quietly. Auto-set
  //                                  to true on restore when an upload
  //                                  exists.
  @tracked mobileVisualToolsOpen = true;
  @tracked mobileProcessingExampleOpen = false;

  // -- Visual Focus Mode -----------------------------------------------
  //
  // Optional layout mode that hides the writing pane and lets the
  // image use most of the modal width. Useful on smaller laptops
  // where the default two-pane split leaves the image too small for
  // precise annotation work (per beta feedback). It's a LAYOUT
  // toggle — annotations, text, drafts, processing example, and
  // tool state all persist across enter/exit.
  //
  // The Konva stage tracks its containing `<img>` element via a
  // ResizeObserver, so widening the image-col when this flag flips
  // automatically resizes the stage and re-positions every
  // percent-based annotation. No explicit refit call needed.
  @tracked visualFocusMode = false;

  // "Inspect detail" zoom lives inline with the Optional Visual Notes
  // heading, but the trigger (lightbox + Escape guard) belongs to the
  // image-reference component that owns the image and hidden anchor. The
  // component reports its availability + bound trigger up via
  // `@onZoomStateChange`; we stash them here so the header button can gate
  // its visibility and fire the trigger.
  @tracked _imageZoomAvailable = false;
  _imageZoomOpen = null;

  // -- Area shape sub-mode (Draw Area / Oval / Rectangle) --------------
  // Rectangle is Oval's twin: the same diagonal drag, kept as a box.
  //
  // Draw Area is the primary mode — the user loosely outlines the
  // region and the system smooths/closes the shape. Oval is the
  // secondary mode (drag-rectangle → ellipse) for callers who want a
  // clean geometric shape. Shared sub-mode applies to BOTH tools —
  // picking one in Attention keeps it selected when the user toggles
  // to Strong Area and vice versa.
  @tracked areaShapeMode = "path";

  // -- Eye Path interaction mode (Stroke vs Points) --------------------
  //
  // Stroke: drag-to-trace a flowing line through the image (the
  //   long-standing legacy interaction).
  // Points: click-to-add ordered stops connected by a smoothed curve;
  //   each stop renders a small numbered marker.
  // Both modes produce a single `eye_path` annotation; only the
  // serialized `mode` field and the rendered point markers change.
  // Default "stroke" preserves the long-standing behavior so old
  // workflows feel unchanged.
  //
  // Named `eyePathInteractionMode` (not `eyePathMode`) because
  // `get eyePathMode()` already exists and means "is Eye Path the
  // active visual tool?"; an @tracked property of the same name
  // would shadow the getter and break the toolbar toggle.
  @tracked eyePathInteractionMode = "stroke";

  // -- Retrace (path-shape only) ----------------------------------------
  //
  // When the user has a path-shape Attention / Strong Area marker
  // selected, they can click Retrace and draw a fresh outline. The
  // next path drag REPLACES the selected marker's `points` while
  // preserving its id / label / note text. Only one retrace can be
  // in flight at a time, so the two trackeds are mutually exclusive.
  // Tool switches, selection changes, and modal close all cancel.
  @tracked retracingAttentionPullId = null;
  @tracked retracingStrongAreaId = null;

  // -- Photographer's Notes panel state --------------------------------
  //
  // A collapsed-by-default panel between Photographer's Request and
  // Questions to Consider, showing the cooked OP content so critics
  // can refer back to what the photographer wrote without leaving
  // the modal. Fetched lazily on first expand to keep the modal
  // open-cost low; cached in component state for the rest of the
  // session.
  //
  //   _opCookedFetched — true once the GET has resolved (success or
  //                      failure), so we don't refetch on each open.
  //   _opCookedLoading — true while the request is in flight.
  //   _opCookedHtml    — cached cooked HTML or null.
  //   _opCookedError   — true when the fetch failed, so the panel
  //                      can show a fallback instead of nothing.
  @tracked _opCookedLoading = false;
  @tracked _opCookedHtml = null;
  @tracked _opCookedError = false;
  _opCookedFetched = false;

  // Structured request/narrative fields sourced from the submission row
  // (exposed on topic_view by discourse-npn-submissions). Cooked client-
  // side for display. `_pinnedFeedbackCooked` = the pinned "Feedback
  // Requested" ask above the editor; `_structuredNotesCooked` = the
  // ordered [{labelKey, html}] sections for the notes panel (built from
  // the row instead of the cooked OP body). Null until cooked; the panel
  // falls back to the cooked OP body when there is no submission row.
  @tracked _pinnedFeedbackCooked = null;
  @tracked _pinnedFeedbackOverflows = false;
  @tracked _pinnedFeedbackExpanded = false;
  @tracked _structuredNotesCooked = null;
  _pinnedFeedbackEl = null;
  // Pinned photographer's-intent excerpt (artistic requests only) — same
  // cook-once / measure-overflow / toggle lifecycle as the pinned ask.
  @tracked _pinnedIntentCooked = null;
  @tracked _pinnedIntentOverflows = false;
  @tracked _pinnedIntentExpanded = false;
  @tracked _pinnedIntentEmpty = false;
  // Plain-text flattening of each cooked pin, shown while CLAMPED (see
  // _plainTextFromCooked). The cooked HTML is shown only when expanded.
  @tracked _pinnedFeedbackText = null;
  @tracked _pinnedIntentText = null;
  _pinnedIntentEl = null;
  // Attribution data from /posts/:id.json — populated alongside
  // `_opCookedHtml`. Used to build the `[quote="user, post:N, topic:T"]`
  // attribution line; falls back to the unattributed `[quote]` form
  // when either is missing.
  _opUsername = null;
  _opPostNumber = null;

  // Whether the Photographer's Notes panel is open. The notes were a
  // collapsed inline `<details>` below the editor; they're now an
  // overlay panel the workspace renders over its own body, opened by a
  // "View Photographer's Notes" trigger. Ephemeral session state — not
  // persisted to the draft.
  @tracked photographersNotesOpen = false;

  // -- Photographer's Notes quote action -------------------------------
  //
  // Floating "Quote" button that appears near a non-empty text
  // selection inside the Photographer's Notes content. Clicking
  // inserts the selected text into the critique textarea wrapped in
  // a Discourse-format `[quote]` block (with attribution when
  // username/post_number are available). Selection detection is
  // scoped to children of `_photographersNotesElement` so selections
  // elsewhere in the modal do not show the button.
  //
  // `_quoteButtonPosition` is null when the button is hidden, or
  // `{ top, left }` (viewport CSS pixels) when visible. Selection
  // text is kept off-tracked in `_quoteSelectionText` so we don't
  // schedule extra renders on every selectionchange tick.
  @tracked _quoteButtonPosition = null;
  _quoteSelectionText = "";
  _photographersNotesElement = null;
  _selectionChangeHandler = null;
  _selectionChangeRaf = null;

  // -- Pane "more below" scroll cue ------------------------------------
  //
  // Each pane (__left-pane, __write-col) flags whether there is more
  // content below the current scroll position. The flag drives a
  // small sticky chevron + fade gradient at the pane's bottom edge
  // so the user notices Optional Visual Notes / Optional Processing
  // Example / Photographer's Notes / Questions when they would
  // otherwise sit below the fold.
  //
  // Detection uses an IntersectionObserver on a sentinel <span>
  // placed at the very end of each pane's scrollable content. The
  // observer's `root` is the pane itself; when the sentinel is
  // intersecting the root viewport, the user is at (or past) the
  // bottom — flag goes false. When it leaves the root viewport
  // (content overflows downward), the flag goes true.
  @tracked _leftPaneHasMore = false;
  @tracked _rightPaneHasMore = false;
  _leftPaneElement = null;
  _rightPaneElement = null;
  _paneSentinelObservers = [];
  // Watches the left pane's height and publishes it as `--npn-pane-px`
  // so the focus-mode image cap sizes against real available space.
  _paneResizeObserver = null;

  // -- Processing Example header popover -------------------------------
  //
  // A small dropdown anchored to the "Processing Example" action in
  // the image-col header. Opens to show Download Reference Image +
  // Upload Processing Example (or Replace/Remove when an upload
  // exists) so the user can reach those actions without scrolling
  // past the image to the section below.
  @tracked processingExampleMenuOpen = false;
  _processingExampleMenuOutsideHandler = null;

  // Which image the LARGE image-area shows. Independent of the
  // visual-annotation selectedVersionKey — switching the large view
  // to "processing_example" doesn't change which reference-image
  // version annotations are anchored to. Annotations always live on
  // the reference image in v1.
  //   • "reference"           — current photographer-supplied version
  //                             (with full Konva annotation layer).
  //   • "processing_example"  — the critic's uploaded example, shown
  //                             as a plain image (no annotation layer).
  // Auto-switches to processing_example on a successful upload and
  // back to reference on remove. Toggleable by the user freely in
  // between. Persisted in drafts so a chosen view survives reopen.
  @tracked largeImageView = LARGE_IMAGE_VIEW_REFERENCE;

  // Tracks component teardown so async tasks (canvas export, upload,
  // post creation) don't try to set tracked properties on a destroyed
  // component when the user closes the modal mid-flight. We can't
  // disable the DModal X button, so this is the safety net.
  _destroyed = false;

  // Server-side critique workspace draft. State + autosaver instance
  // are kept here so the modal can wire load-on-open, debounced save
  // on every meaningful state change, and clear-on-success paths
  // (Post Critique, Edit in Composer, explicit Discard).
  //   draftStatus            — DRAFT_STATUS string driving the small
  //                            "Saving… / Draft saved / Couldn't save"
  //                            text near the modal footer.
  //   draftHasSaved          — true once we've stored at least one
  //                            draft for this modal session (used to
  //                            decide whether to show the Discard
  //                            action — nothing to discard otherwise).
  //   draftRestoreNotice     — null | "restored" | "image_version_missing"
  //                            | { kind: "image_version_outdated", label }
  //   _restoringDraft        — internal flag set during initial state
  //                            restoration so the autosave scheduler
  //                            doesn't immediately re-PUT the payload
  //                            we just received.
  @tracked draftStatus = DRAFT_STATUS.IDLE;
  @tracked draftHasSaved = false;
  // What was last read aloud of a save that ended, see _sayDraftStatus().
  _saidDraftStatus = null;
  // The critic is waiting for a save, to minimize or close the workspace.
  _awaitingSave = false;
  @tracked draftRestoreNotice = null;
  // True while Minimize is awaiting its forced draft flush — drives the
  // button's disabled + "Saving…" state so the critic can't double-fire.
  @tracked _minimizing = false;
  _autosaver = null;
  _restoringDraft = false;

  // Loading the saved work: the draft of a new critique, or the text of a
  // posted one that the page doesn't have (see _loadWork).
  //   workPending    — true until it has arrived, or the critic starts
  //                    without the draft. Until then nothing is posted and
  //                    there is no autosaver, so it can't be written over
  //                    unseen. A new critique can be written meanwhile: the
  //                    draft goes in front of it. A posted one is locked.
  //   workLoading    — a request is on its way.
  //   workLoadSlow   — it takes long enough to say so.
  //   workLoadFailed — the critic can try again, or start without the draft.
  //   _workSettled   — resolves once the request is answered or given up on.
  @tracked workPending = false;
  @tracked workLoading = false;
  @tracked workLoadSlow = false;
  @tracked workLoadFailed = false;
  _workSettled = null;
  _workAttempt = 0;

  // A lost connection can also have kept the photograph from loading (see
  // _reloadPhotograph) or the rich editor (see _chooseEditor).
  @tracked reloadingImage = false;
  @tracked editorChosen = false;
  @tracked richEditorLost = false;

  // Leaving with unsaved work (see confirmLeave):
  //   _savedWork     — the critique as it stood when it was opened, or as
  //                    the server last saved its draft, as JSON. Null until
  //                    the restore has settled.
  //   _voiceBusy     — a take is being recorded or uploaded, or waits to be
  //                    uploaded again.
  //   _take          — what can be done with that take (see the recorder).
  //   _leaveCheck    — confirmLeave is saving the draft or asking.
  //   _asking        — a question of ours is on screen.
  //   _leaving       — the work is posted, handed over or given up, so
  //                    nothing may ask any more.
  //   _undoingBack   — the next history event is our own doing.
  //   _historyIndex  — where this page sits in the browser's history.
  _savedWork = null;
  _voiceBusy = false;
  _take = null;
  _leaveCheck = false;
  _asking = false;
  _leaving = false;
  _undoingBack = false;
  _historyIndex = historyIndex();

  willDestroy() {
    this._voicePointerCapture?.capture.stop();
    this._voicePointerCapture = null;
    super.willDestroy(...arguments);
    this._destroyed = true;
    this.router.off("routeWillChange", this, this._onRouteWillChange);
    window.removeEventListener("beforeunload", this._onBeforeUnload);
    window.removeEventListener("pagehide", this._saveAsPageGoes);
    document.removeEventListener("visibilitychange", this._onVisibilityChange);
    this._stopGuardingModal();
    // The workspace went away by itself (a save finished) with the
    // question still up. There is nothing left to answer.
    if (this._asking) {
      this.dialog.cancel();
    }
    this._autosaver?.destroy?.();
    this._autosaver = null;
    // Drop any in-flight docked-resize window listeners.
    this._teardownDockedResize();
    this._shortWindow.teardown();
    // Stop advertising this as the open workspace so the native-Quote
    // override reverts to native quoting. Covers close AND minimize
    // (minimize destroys the modal too).
    this.npnCritiqueWorkspace.unregisterOpenInstance(this);
    // Re-enable core's global topic shortcuts (paused in
    // registerOpenInstance). Covers close AND minimize, since both
    // destroy the modal. unpause() guards its own torn-down state.
    this.keyboardShortcuts.unpause();
    // Drop refs so the GC can clear the textarea and the
    // TextareaTextManipulation helper. The dAutocomplete modifier
    // wires its own teardown when the textarea is removed from the
    // DOM (the modal unmounting handles that), so we don't need to
    // manually deregister listeners here.
    this.#textarea = null;
    this.#textManipulation = null;
    this.#usingDEditor = false;
    // Drop the Processing Example menu click-outside listener if it
    // happens to still be attached when the modal closes.
    if (this._processingExampleMenuOutsideHandler) {
      document.removeEventListener(
        "pointerup",
        this._processingExampleMenuOutsideHandler,
        true
      );
      this._processingExampleMenuOutsideHandler = null;
    }
    // Same teardown for the Rotate / Flip menus.
    if (this._rotateMenuOutsideHandler) {
      document.removeEventListener(
        "pointerup",
        this._rotateMenuOutsideHandler,
        true
      );
      this._rotateMenuOutsideHandler = null;
    }
    if (this._flipMenuOutsideHandler) {
      document.removeEventListener(
        "pointerup",
        this._flipMenuOutsideHandler,
        true
      );
      this._flipMenuOutsideHandler = null;
    }
    this._detachTransformMenuReposition();
    // Drop Photographer's Notes selection listener if it's still
    // attached (panel may be open at modal close).
    this.teardownPhotographersNotes();
    // Drop pane scroll-cue observers.
    this._teardownPaneSentinels();
    // Drop window-level error capture.
    this._teardownGlobalErrorCapture();
    // Revoke any in-flight preview snapshot's object URL so we don't
    // leak the flattened-canvas Blob.
    this._teardownPreviewSnapshot();
  }

  // ---- Global error capture ------------------------------------------
  //
  // Browser-wide `error` and `unhandledrejection` listeners so failures
  // in async paths that didn't explicitly catch still leave a
  // breadcrumb in `_errorHistory` (and in the console). Scoped to the
  // modal's lifetime — installed when the modal mounts, torn down in
  // willDestroy — so we don't leak listeners across reopens.
  //
  // The handlers are deliberately conservative: they filter to events
  // whose error chain mentions the plugin (`npn-critique-reply` in
  // either the message OR the stack trace) so we don't capture
  // unrelated errors from other plugins / Discourse core.
  _setupGlobalErrorCapture() {
    if (typeof window === "undefined") {
      return;
    }
    // Pull anything the error bus already recorded BEFORE the modal
    // mounted — e.g. prompt-tree generation errors that fired on the
    // topic page before the user clicked "Start a Critique".
    try {
      for (const entry of recentPluginErrors()) {
        this._appendBusEntry(entry, { backfill: true });
      }
    } catch {
      // ignore — diagnostic only
    }
    // Live subscription. Any plugin code (component, helper, lib)
    // that calls `recordPluginError(...)` from the bus module fires
    // a CustomEvent here and lands in our history without needing a
    // direct handle to the modal.
    this._pluginErrorBusHandler = (event) => {
      this._appendBusEntry(event?.detail, { backfill: false });
    };
    window.addEventListener(NPN_ERROR_EVENT, this._pluginErrorBusHandler);

    this._unhandledRejectionHandler = (event) => {
      const reason = event?.reason ?? event;
      if (!this._errorMentionsPlugin(reason)) {
        return;
      }
      this._recordError(
        "unhandled_rejection",
        reason instanceof Error ? reason : new Error(String(reason)),
        null,
        "warn"
      );
    };
    this._windowErrorHandler = (event) => {
      const err = event?.error ?? event?.message ?? null;
      if (!this._errorMentionsPlugin(err)) {
        return;
      }
      this._recordError(
        "window_error",
        err instanceof Error ? err : new Error(String(err ?? event?.message)),
        {
          filename: event?.filename ?? null,
          lineno: event?.lineno ?? null,
          colno: event?.colno ?? null,
        },
        "warn"
      );
    };
    window.addEventListener(
      "unhandledrejection",
      this._unhandledRejectionHandler
    );
    window.addEventListener("error", this._windowErrorHandler);
  }

  _teardownGlobalErrorCapture() {
    if (typeof window === "undefined") {
      return;
    }
    if (this._unhandledRejectionHandler) {
      window.removeEventListener(
        "unhandledrejection",
        this._unhandledRejectionHandler
      );
      this._unhandledRejectionHandler = null;
    }
    if (this._windowErrorHandler) {
      window.removeEventListener("error", this._windowErrorHandler);
      this._windowErrorHandler = null;
    }
    if (this._pluginErrorBusHandler) {
      window.removeEventListener(
        NPN_ERROR_EVENT,
        this._pluginErrorBusHandler
      );
      this._pluginErrorBusHandler = null;
    }
  }

  // Append a bus-recorded entry into our local history. Mirrors the
  // shape `_recordError` produces so the "Copy diagnostic" report
  // treats backfilled + live entries uniformly. We DON'T promote
  // these to `_lastFailureReport` — bus entries come from collaborator
  // components, and the modal's own user-visible failure banner is
  // what should populate the report. The bus entries enrich
  // `recentErrors` in the report so chained failures are visible.
  _appendBusEntry(entry, { backfill }) {
    if (!entry || typeof entry !== "object") {
      return;
    }
    const normalized = {
      timestamp: entry.timestamp ?? new Date().toISOString(),
      context: entry.context ?? "plugin_error_bus",
      severity: entry.severity ?? "warn",
      error: entry.error ?? {
        name: null,
        message: String(entry),
        stack: null,
      },
      extra: entry.extra ?? null,
      via: backfill ? "bus_backfill" : "bus_live",
    };
    this._errorHistory.push(normalized);
    if (this._errorHistory.length > 20) {
      this._errorHistory.shift();
    }
  }

  _pluginErrorBusHandler = null;

  // Filters global error events to ones that look like they came from
  // this plugin. Checks both the message and the stack trace for the
  // plugin name. Conservative — false negatives are preferred over
  // capturing unrelated noise.
  _errorMentionsPlugin(thing) {
    if (!thing) {
      return false;
    }
    const text =
      typeof thing === "string"
        ? thing
        : `${thing?.message ?? ""}\n${thing?.stack ?? ""}`;
    return text.includes("npn-critique-reply") || text.includes("npn_critique_reply");
  }

  // -- Textarea wiring: @mention autocomplete + Insert link helper -------
  //
  // Mirrors the npn-submissions NpnField pattern so the two plugins'
  // textareas behave the same way and future Discourse upgrades only
  // need a single review pass.
  //
  //   @mention autocomplete uses dAutocomplete + userSearch, gated on
  //   the site setting `enable_mentions` (silently skipped otherwise).
  //   Setup is wrapped in try/catch so a future Discourse API change
  //   cannot break the modal — the worst case is "no popup", typing
  //   still works.
  //
  //   Insert link reveals an inline form panel (NOT a sub-modal —
  //   Discourse's modal service can't stack), pre-filled with any
  //   currently-selected textarea text. On Insert we write
  //   `[text](url)` at the caret via TextareaTextManipulation, then
  //   dispatch a synthetic bubbling `input` event so the existing
  //   `clearValidationOnInput` handler and the draft autosaver see
  //   the change.

  @action
  setupTextarea(element) {
    this.#textarea = element;
    try {
      this.#textManipulation = new TextareaTextManipulation(getOwner(this), {
        textarea: element,
        eventPrefix: "npn-critique-reply",
      });
      this._uploads.box = this.#textManipulation;
      if (this.siteSettings.enable_mentions) {
        const handler = new TextareaAutocompleteHandler(element);
        dAutocomplete.setupAutocomplete(
          getOwner(this),
          element,
          handler,
          this.#userAutocompleteOptions(element)
        );
      }
    } catch (e) {
      this._recordError("mention_autocomplete_setup", e, null, "warn");
    }

    // Resume-from-dock asks us to land focus in the active writing field
    // (Start / Edit opens don't, so the critic can read the request
    // first). Deferred so it wins after DModal's focus-trap setup.
    if (this.args.model?.focusWriting) {
      setTimeout(() => {
        if (this._destroyed) {
          return;
        }
        element?.focus?.();
      }, 0);
    }
  }

  @action
  setupUploads(element) {
    this._uploads.setup(element);
  }

  // DEditor (rich-editor experiment) counterpart to setupTextarea.
  // `@onSetup` hands us the unified TextManipulation for the CURRENT
  // sub-mode (WYSIWYG or Markdown) and is re-invoked whenever the user
  // toggles between them, so `#textManipulation` always points at the
  // live editor. We deliberately don't wire dAutocomplete/userSearch
  // here — DEditor provides @mention/#hashtag/:emoji autocomplete from
  // @topicId/@categoryId natively. The returned function is DEditor's
  // teardown callback.
  @action
  setupEditorManipulation(textManipulation) {
    // In Markdown mode core's paste turns copied web formatting into Markdown
    // and sends it to the main composer ("composer:insert-text"), which isn't
    // open here, so the paste vanished. With no prefix it goes into this box.
    if ("eventPrefix" in textManipulation) {
      textManipulation.eventPrefix = null;
    }
    this.#textManipulation = textManipulation;
    this._uploads.box = textManipulation;
    this.#usingDEditor = true;

    // Resume-from-dock asks us to land focus in the writing field;
    // deferred so it wins after DModal's focus-trap setup.
    if (this.args.model?.focusWriting) {
      setTimeout(() => {
        if (this._destroyed) {
          return;
        }
        try {
          textManipulation.focus();
        } catch {
          // focus() can throw if the editor is mid-teardown; harmless.
        }
      }, 0);
    }

    return () => {
      // Only clear if this is still the active manipulation (a mode
      // toggle replaces it with a fresh one before tearing down the old).
      if (this.#textManipulation === textManipulation) {
        this.#textManipulation = null;
        this._uploads.box = null;
      }
    };
  }

  // DEditor keeps the markdown internally and notifies us via @change;
  // mirror it into the bound writing context so the markdown-based
  // drafts/preview/post pipeline and inline validation stay in sync.
  // (The legacy <Textarea> uses Ember's two-way binding instead, so this
  // handler only runs on the rich-editor path.)
  // Dedicated @change per writing context. The template renders a SEPARATE
  // rich editor per context (two `{{#if}}` branches), and each writes
  // straight into its OWN markdown field — never via `activeWritingContext`.
  // Two reasons this matters: (1) a single shared editor doesn't re-seed
  // when the incoming markdown equals what it last emitted (core's
  // `#lastSerialized` guard), so switching contexts left the prior text on
  // screen; (2) a late @change from the OUTGOING editor (blur/teardown
  // firing after the context already flipped) would land in the wrong
  // bucket and clobber the context just switched to. A distinct editor +
  // distinct handler per context removes both: each editor is torn down and
  // rebuilt on switch (fresh `#lastSerialized`) and can only write its own
  // field.
  @action
  onOverallCritiqueChange(event) {
    if (isFromInnerField(event)) {
      return;
    }
    this.overallCritiqueText = event?.target?.value ?? "";
    this.#onRichEditorChange(this.overallCritiqueText);
  }

  @action
  onImageNotesChange(event) {
    if (isFromInnerField(event)) {
      return;
    }
    this._activeImageNotes = event?.target?.value ?? "";
    this.#onRichEditorChange(this._activeImageNotes);
  }

  #onRichEditorChange(text) {
    this._uploads.onRichText(text);
    this.clearValidationOnInput();
  }

  // Reveal/hide DEditor's formatting toolbar (rich-editor path). Hidden
  // by default to keep the writing surface uncluttered; the toolbar also
  // carries the built-in Markdown/WYSIWYG toggle, so this is the single
  // "show me the formatting tools" affordance.
  @action
  toggleCritiqueToolbar() {
    this.critiqueToolbarOpen = !this.critiqueToolbarOpen;
  }

  // Whether the workspace is maximized to fill the viewport, like the
  // standard composer's fullscreen. Purely a layout state (a modifier
  // class); it changes nothing about drafts, panes, or tools.
  //
  // In a short window, which is also what a browser zoomed in has, the
  // docked panel shows too little of the photograph and the text. So the
  // workspace is maximized there until the critic says otherwise, with the
  // button or by having set a height of their own.
  get isFullscreen() {
    if (this._fullscreenChoice !== null) {
      return this._fullscreenChoice;
    }
    const hasOwnHeight =
      this.dockedExperimentEnabled && this._dockedHeightPx !== null;
    return this._shortWindow.matches && !hasOwnHeight;
  }

  // Maximize / restore the workspace, like the standard composer's
  // fullscreen toggle. Layout-only: a `--fullscreen` modifier class drives
  // the CSS; no draft/pane/tool state is touched, so toggling is free and
  // reversible. Exiting restores the prior docked height (we never mutate
  // `_dockedHeightPx`).
  @action
  toggleFullscreen() {
    this._fullscreenChoice = !this.isFullscreen;
  }

  // Icon + tooltip/aria for the fullscreen toggle, matching the composer's
  // expand/compress affordance.
  get fullscreenIcon() {
    return this.isFullscreen ? "discourse-compress" : "discourse-expand";
  }

  get fullscreenLabel() {
    return i18n(
      this.isFullscreen
        ? "npn_critique_reply.modal.fullscreen.exit"
        : "npn_critique_reply.modal.fullscreen.enter"
    );
  }

  // Tooltip + aria-label for the icon-only formatting toggle. Flips to a
  // "hide" phrasing while the toolbar is open so the control reads
  // correctly to pointer and screen-reader users alike.
  get formatToggleLabel() {
    return i18n(
      this.critiqueToolbarOpen
        ? "npn_critique_reply.modal.toolbar.formatting_hide"
        : "npn_critique_reply.modal.toolbar.formatting_show"
    );
  }

  // Move focus to whichever writing surface is mounted. The rich editor
  // exposes focus() on its TextManipulation; the legacy textarea is
  // reachable by id. Used by post-insert/post-quote/validation flows.
  _focusWritingSurface() {
    if (this.#usingDEditor && this.#textManipulation) {
      try {
        this.#textManipulation.focus();
        return;
      } catch {
        // Fall through to the id lookup below.
      }
    }
    document.getElementById("npn-critique-reply-textarea")?.focus?.();
  }

  @action
  openLinkForm() {
    // Capture the textarea's selection BEFORE the form's first input
    // gets focus — moving focus to a different input collapses
    // selectionStart/selectionEnd on the textarea, and we want the
    // Insert action to write at the originally-selected range.
    if (this.#textarea) {
      this._linkPreservedSelection = {
        start: this.#textarea.selectionStart,
        end: this.#textarea.selectionEnd,
      };
    } else {
      this._linkPreservedSelection = null;
    }
    let defaultText = "";
    try {
      defaultText = this.#textManipulation?.getSelected()?.value ?? "";
    } catch {
      defaultText = "";
    }
    this.linkFormText = defaultText;
    this.linkFormUrl = "";
    this.linkFormOpen = true;
  }

  @action
  closeLinkForm() {
    this.linkFormOpen = false;
    this.linkFormUrl = "";
    this.linkFormText = "";
    this._linkPreservedSelection = null;
    // Return focus to the writing surface so keyboard users land back on
    // it after dismissing the helper.
    this._focusWritingSurface();
  }

  // ---- Suggest a sequence ------------------------------------------------

  // discourse-npn-submissions' builder service, or null when that plugin
  // isn't installed (then no button is shown).
  get _sequenceBuilderService() {
    return getOwner(this).lookup("service:npn-sequence-builder") ?? null;
  }

  // The project's numbered images; null unless this is an image-method
  // project topic and the builder is available.
  get sequenceImages() {
    return this._sequenceBuilderService?.imagesFor(this.topic) ?? null;
  }

  get SequenceBuilder() {
    return this._sequenceBuilderService?.component ?? null;
  }

  @action
  openSequenceBuilder() {
    if (!this.sequenceImages) {
      return;
    }
    this.linkFormOpen = false;
    let selected = "";
    if (this.#textarea) {
      this._sequencePreservedSelection = {
        start: this.#textarea.selectionStart,
        end: this.#textarea.selectionEnd,
      };
    } else {
      this._sequencePreservedSelection = null;
    }
    try {
      selected = this.#textManipulation?.getSelected()?.value ?? "";
    } catch {
      selected = "";
    }
    // Selecting a suggestion image first reopens it for editing.
    this.sequenceBuilderInitial = this._sequenceBuilderService.initialFor(
      selected,
      this.sequenceImages
    );
    this.sequenceBuilderOpen = true;
  }

  @action
  closeSequenceBuilder() {
    this.sequenceBuilderOpen = false;
    this.sequenceBuilderInitial = null;
    this._sequencePreservedSelection = null;
    this._focusWritingSurface();
  }

  // Puts a suggestion into the critique: replacing the selected one when
  // the tool was reopened from a selection, else replacing the one this
  // critic added earlier under the same name (the builder service remembers
  // it), else as its own block in the overall critique.
  @action
  async insertSequence(markup, label = "") {
    const editing = !!this.sequenceBuilderInitial;
    const builder = this._sequenceBuilderService;
    if (!editing && this.activeWritingContext !== WRITING_CONTEXT_OVERALL) {
      this.setWritingContext(WRITING_CONTEXT_OVERALL);
      await new Promise((resolve) => next(resolve));
    }
    if (editing && this.#textarea && this._sequencePreservedSelection) {
      try {
        this.#textarea.focus();
        this.#textarea.setSelectionRange(
          this._sequencePreservedSelection.start,
          this._sequencePreservedSelection.end
        );
      } catch {
        // Fall through to the textarea's current selection.
      }
    }
    try {
      const tm = this.#textManipulation;
      if (tm) {
        const existing = editing
          ? null
          : builder?.existingSuggestion?.(
              this.overallCritiqueText ?? "",
              this.topic?.id,
              label
            );
        if (editing) {
          tm.addText(tm.getSelected(), markup);
        } else if (existing) {
          tm.replaceText(existing, markup);
        } else {
          // Its own block (in the rich editor addText keeps only inline
          // content, which would glue it to the previous paragraph).
          tm.insertBlock(markup);
        }
        builder?.noteInserted?.(this.topic?.id, label, markup);
        if (!this.#usingDEditor) {
          this.#textarea?.dispatchEvent(new Event("input", { bubbles: true }));
        }
      }
    } catch (e) {
      this._recordError("insert_sequence", e, null, "warn");
    }
    this.closeSequenceBuilder();
  }

  // The tool's saved work in progress; a draft from before "Suggest a
  // hang" brings its keep/cut tags in as the starting point.
  get projectSuggestionState() {
    if (this.projectSuggestion) {
      return this.projectSuggestion;
    }
    const tags = this.legacyEditTags;
    const images = this.sequenceImages;
    if (!tags || !images) {
      return null;
    }
    const order = [
      ...(images.originals ?? [])
        .map((image) => image.number)
        .filter((n) => tags[n] !== "cut"),
      ...(images.alternates ?? [])
        .map((image) => image.number)
        .filter((n) => tags[n] === "bring_in"),
    ];
    const ranks = Object.fromEntries(
      Object.entries(tags).filter(([, tag]) =>
        ["strongest", "keep", "unsure"].includes(tag)
      )
    );
    return { label: "", order, ranks, hang: null };
  }

  get suggestLabel() {
    return (
      this._sequenceBuilderService?.buttonLabelFor?.(this.sequenceImages) ??
      "npn_critique_reply.project_wall.suggest"
    );
  }

  get hasLegacyEditTags() {
    return !!this.legacyEditTags;
  }

  @action
  setProjectSuggestion(state) {
    this.projectSuggestion = state;
    this.legacyEditTags = null;
    this._scheduleProjectDraftSave();
  }

  // ---- Project critique: wall, open image, suggested edit ---------------

  // True for an image-method project critique when the project tools
  // (discourse-npn-submissions) are available.
  // Also true for older project topics with no submission record: the
  // submissions plugin reads their images from the first post (tag
  // fallback) and marks them `source: "post"`.
  get isProjectCritique() {
    const images = this.sequenceImages;
    return (
      !!images &&
      (this.metadata?.submission_type === "project_critique" ||
        images.source === "post")
    );
  }

  // Images read from the post have no per-image entries in the workspace's
  // submission image list, so they can't open in the single-image view;
  // they open larger instead, and the wall is the only left-pane view.
  get projectImagesFromPost() {
    return this.sequenceImages?.source === "post";
  }

  get showProjectWall() {
    return (
      this.isProjectCritique &&
      (this.projectView === PROJECT_VIEW_WALL || this.projectImagesFromPost)
    );
  }

  get showBackToProject() {
    return this.isProjectCritique && this.projectView === PROJECT_VIEW_FOCUS;
  }

  get hasProjectSuggestion() {
    return !!this.projectSuggestion || !!this.legacyEditTags;
  }

  _scheduleProjectDraftSave() {
    if (this._restoringDraft) {
      return;
    }
    this._autosaver?.schedule?.();
  }

  // Original → open it on its own (index = number - 1 in the submission
  // image list); the single-image view keeps every visual tool.
  @action
  openProjectImage(number) {
    const index = parseInt(number, 10) - 1;
    if (!Number.isInteger(index) || index < 0) {
      return;
    }
    if (this.projectImagesFromPost) {
      this.viewProject(index);
      return;
    }
    this.projectView = PROJECT_VIEW_FOCUS;
    if (index !== this._selectedImageIndex) {
      this.selectImage(index);
    }
    this._scheduleProjectDraftSave();
  }

  @action
  backToProject() {
    this.projectView = PROJECT_VIEW_WALL;
    this._scheduleProjectDraftSave();
  }

  @action
  viewProject(startIndex = 0) {
    this._sequenceBuilderService?.viewProject(
      this.sequenceImages?.originals ?? [],
      startIndex
    );
  }

  @action
  viewProjectAlternate(index) {
    this._sequenceBuilderService?.viewProject(
      this.sequenceImages?.alternates ?? [],
      index
    );
  }

  @action
  updateLinkFormUrl(event) {
    this.linkFormUrl = event.target.value;
  }

  @action
  updateLinkFormText(event) {
    this.linkFormText = event.target.value;
  }

  @action
  submitLinkForm(event) {
    event?.preventDefault();
    const url = this.linkFormUrl.trim();
    if (!url) {
      return;
    }
    // Re-apply the captured selection so the insert lands at the
    // original caret/selection range even though focus has been on
    // the URL input. Safe to no-op if the textarea is missing.
    if (this.#textarea && this._linkPreservedSelection) {
      try {
        this.#textarea.focus();
        this.#textarea.setSelectionRange(
          this._linkPreservedSelection.start,
          this._linkPreservedSelection.end
        );
      } catch (_e) {
        // setSelectionRange can throw on hidden/disabled inputs;
        // fall through and let TextareaTextManipulation work from
        // the textarea's current selection state.
      }
    }
    this.#insertLink({ text: this.linkFormText, url });
    // Close + reset only after a successful write so a thrown error
    // (e.g. textManipulation unavailable) leaves the form open.
    this.linkFormOpen = false;
    this.linkFormUrl = "";
    this.linkFormText = "";
    this._linkPreservedSelection = null;
  }

  get linkFormInsertDisabled() {
    return this.linkFormUrl.trim().length === 0;
  }

  // -- private -----------------------------------------------------------

  #userAutocompleteOptions(textarea) {
    return {
      component: UserAutocompleteResults,
      key: UserAutocompleteResults.TRIGGER_KEY,
      width: "100%",
      // `treatAsTextarea` computes the caret coords for a multi-line
      // textarea. We intentionally DON'T set `fixedTextareaPosition` so
      // the suggestion popup anchors at the cursor (like the standard
      // composer) rather than pinned to the textarea's top edge.
      treatAsTextarea: true,
      autoSelectFirstSuggestion: true,
      transformComplete: (obj) => obj.username || obj.name,
      // Pass topic + category context so an empty `@` eagerly surfaces
      // the people active in THIS topic (and category), matching the
      // standard composer. Without `topicId`, userSearch returns nothing
      // until the critic types a character. See `performSearch` /
      // `eagerCompleteSearch` in discourse/lib/user-search.
      dataSource: (term) =>
        userSearch({
          term,
          topicId: this.topic?.id,
          categoryId: this.topic?.category_id,
          includeGroups: true,
        }),
      afterComplete: (text, event) => {
        event.preventDefault();
        textarea.value = text;
        textarea.focus();
        // Keep the parent's input handler in sync with the
        // programmatic write — see comment on the dispatchEvent
        // call in #insertLink below.
        textarea.dispatchEvent(new Event("input", { bubbles: true }));
      },
    };
  }

  #insertLink({ text, url }) {
    if (!this.#textManipulation || !url) {
      return;
    }
    try {
      const tm = this.#textManipulation;
      const sel = tm.getSelected();
      if (sel.start === sel.end) {
        // Caret with no selection: synthesise [linkText](url) at the
        // caret. Falls back to the bare URL when no link text was
        // typed, matching the composer's behaviour.
        const visible = (text || "").trim() || url;
        tm.insertText(`[${visible}](${url})`);
      } else {
        // With a selection: wrap it as the link text.
        tm.applySurround(sel, "[", `](${url})`, "link_description");
      }
      // `activeWritingText` is bound through Ember's two-way Textarea
      // component, which listens to the native `input` event. The
      // helper writes directly to .value, so without this dispatch
      // the tracked property would diverge from the DOM until the
      // user next typed a character. DEditor fires its own @change on
      // programmatic writes, so the dispatch is the textarea path only.
      if (!this.#usingDEditor) {
        this.#textarea?.dispatchEvent(new Event("input", { bubbles: true }));
      }
      this._focusWritingSurface();
    } catch (e) {
      this._recordError("insert_link", e, null, "warn");
    }
  }

  constructor() {
    super(...arguments);
    // Restore prompt visibility preferences from a previous session.
    this.moreIdeasExpanded = readBool(STORAGE_KEY_MORE_IDEAS, false);

    // Opening the workspace — by ANY path (Start, footer Resume,
    // invitation panel, dock Resume, Edit) — means the critique is no
    // longer "minimized", so clear any lingering dock session. Only an
    // explicit Minimize (on close) re-creates it. Prevents a stale dock
    // showing behind/after a workspace opened via a non-dock entry point.
    //
    // Deferred via `next` because the dock (rendered in the application
    // outlet) reads the service's `active` during this same render pass;
    // mutating it synchronously in the constructor trips Ember's
    // "modified after consumed" assertion. Running on the next runloop
    // tick moves the write to a fresh computation. The one-frame window
    // where the dock state is still set is invisible — the modal's
    // backdrop is already covering the page.
    next(() => {
      if (this.isDestroying || this.isDestroyed) {
        return;
      }
      this.npnCritiqueWorkspace.clear();
    });

    // Set up window-level error capture so async failures that bypass
    // our explicit try/catch sites still leave a breadcrumb in
    // _errorHistory. Scoped to modal lifetime (torn down in
    // willDestroy).
    this._setupGlobalErrorCapture();

    this._chooseEditor();

    this.router.on("routeWillChange", this, this._onRouteWillChange);
    window.addEventListener("beforeunload", this._onBeforeUnload);
    window.addEventListener("pagehide", this._saveAsPageGoes);
    document.addEventListener("visibilitychange", this._onVisibilityChange);

    // Docked experiment: keep the dragged panel height within the
    // current viewport. Without this, dragging the panel tall and then
    // shrinking the window leaves the stored px height taller than the
    // viewport, pushing the top-edge grippie off-screen with no way to
    // drag it back down. Re-clamp on every window resize. The pinned ask has
    // fewer lines in a low window, so it may now need its toggle.
    if (this.dockedExperimentEnabled) {
      this.#dockedWindowResize = () => {
        this._reclampDockedHeight();
        this._measurePinnedOverflow();
      };
      window.addEventListener("resize", this.#dockedWindowResize);
    }

    if (this.isEditing) {
      // Edit flow: restore directly from the post's saved metadata
      // and parsed raw — no draft involvement. Drafts are an
      // in-progress concept and don't apply when reopening a
      // posted reply.
      this._initializeFromPost();
    } else if (this.draftsEnabled && this.topic?.id) {
      // New-critique flow: async, so the modal renders an empty
      // workspace first and fills it in once the saved draft arrives (or
      // stays empty if there's no draft).
      this._loadWork();
    }

    // After `_restoreVoiceNoteFromPost`, which yields once for the same
    // reason: no tracked state may be read in this first render frame.
    Promise.resolve().then(() => {
      this._rememberSavedWork();
      this._maybeInsertInitialQuote();
    });
  }

  // Insert a quote handed in via `model.initialQuote` (the post-selection
  // "Copy to Critique" button). External quotes are general commentary, so
  // they land in the Overall Critique.
  //
  // Append through the TRACKED field (`_appendToActiveText`), not the
  // DOM-based `_insertQuoteMarkdown`: this runs before the editor is
  // there. A saved draft that arrives later goes in front of it, like in
  // front of anything else written meanwhile, so multiple quotes accumulate.
  _maybeInsertInitialQuote() {
    if (this._destroyed) {
      return;
    }
    // `initialText` is a reply moved over from the native composer (the
    // "Use critique tools" button, npn-composer-open-workspace.gjs). Same
    // treatment as a quote: it joins the Overall Critique.
    const quote =
      this.args.model?.initialQuote || this.args.model?.initialText;
    if (!quote) {
      return;
    }
    this.activeWritingContext = WRITING_CONTEXT_OVERALL;
    this._appendToActiveText(quote);
    // This quote OPENED the workspace cold (native-Quote → "Start a
    // Critique"), so nothing has focused the editor yet — without this the
    // critique field stays un-highlighted after the modal appears. Once the
    // writing surface is mounted, pull focus into it and land the caret on a
    // fresh line just below the seeded quote so the critic can start typing.
    // Moved-in text has no quote to sit below: caret straight to the end.
    this._focusCaretBelowColdStartQuote(12, !this.args.model?.initialQuote);
  }

  // Cold-start companion to the in-modal quote flow. When a quote opens the
  // workspace from scratch the editor isn't mounted at insert time, so the
  // focus + caret placement has to wait for it: poll briefly for the writing
  // surface, then focus it and drop the caret on a fresh line below the
  // seeded quote (rich path) or at the end of the text (textarea / DEditor
  // markdown path). Self-cancels if the modal tears down or the surface
  // never appears; non-fatal on any error.
  _focusCaretBelowColdStartQuote(attemptsLeft = 12, toEnd = false) {
    if (this._destroyed) {
      return;
    }
    const retry = () => {
      if (attemptsLeft > 0) {
        setTimeout(
          () => this._focusCaretBelowColdStartQuote(attemptsLeft - 1, toEnd),
          30
        );
      }
    };

    const tm = this.#textManipulation;
    // Rich (ProseMirror) editor active → caret on a fresh empty line below
    // the quote (mirrors `_moveCaretBelowInsertedQuote`, but from the END of
    // the doc since the cold-start caret defaults to the start).
    if (tm?.view) {
      try {
        const view = tm.view;
        view.focus();
        const { state } = view;
        const { quote, blockquote, paragraph } = state.schema.nodes;
        // The seeded quote lands at the END of the document; grab the last
        // top-level quote/blockquote node's closing position.
        let quoteEnd = null;
        if (!toEnd) {
          state.doc.forEach((node, offset) => {
            if (node.type === quote || node.type === blockquote) {
              quoteEnd = offset + node.nodeSize;
            }
          });
        }
        let tr = state.tr;
        let caret;
        if (quoteEnd === null) {
          // No quote node (unexpected) — caret to the end of the doc.
          caret = state.doc.content.size;
        } else {
          const following =
            quoteEnd < state.doc.content.size
              ? state.doc.resolve(quoteEnd).nodeAfter
              : null;
          if (
            following &&
            following.type === paragraph &&
            following.content.size === 0
          ) {
            caret = quoteEnd + 1;
          } else {
            tr = tr.insert(quoteEnd, paragraph.createAndFill());
            caret = quoteEnd + 1;
          }
        }
        view.dispatch(
          tr
            .setSelection(state.selection.constructor.create(tr.doc, caret))
            .scrollIntoView()
        );
      } catch {
        // Non-fatal: leave the caret wherever the editor placed it.
      }
      return;
    }

    // A non-ProseMirror surface is active (plain textarea, or DEditor's
    // markdown sub-mode) → focus it and drop the caret at the end.
    const textarea =
      this.#textarea ||
      document.getElementById("npn-critique-reply-textarea");
    if (tm && textarea) {
      try {
        textarea.focus();
        const end = textarea.value.length;
        textarea.setSelectionRange(end, end);
      } catch {
        // Non-fatal.
      }
      return;
    }

    // Nothing ready yet — wait for the writing surface to mount.
    retry();
  }

  // Lifecycle hook for the native-Quote override (see the
  // `topic:quote-post` handler in the api-initializer): advertise this
  // live modal to the workspace service on insert so a Quote selected from
  // the topic routes straight here. Unregistered in willDestroy.
  @action
  registerOpenInstance() {
    this.npnCritiqueWorkspace.registerOpenInstance(
      this,
      this.topic?.id ?? null
    );
    // Suppress core's global topic shortcuts for the lifetime of this
    // workspace (paired with `unpause` in willDestroy). pause() guards
    // its own torn-down state, so this is safe to call unconditionally.
    this.keyboardShortcuts.pause();
    this.modal.show = this._showOtherModal;
  }

  // Public entry point for the native-Quote override: a quote selected from
  // the topic post stream while this workspace is open. Treated as general
  // commentary → Overall Critique context (never image notes). Appends via
  // the TRACKED field (same render-safe path as `_maybeInsertInitialQuote`);
  // the cursor-based `_insertQuoteMarkdown` is wrong here because focus is on
  // the topic, not the textarea, when quoting externally.
  @action
  insertExternalQuote(markdown) {
    if (this._destroyed || !markdown) {
      return;
    }
    this.activeWritingContext = WRITING_CONTEXT_OVERALL;
    this._appendToActiveText(markdown);
    // Pull focus to the Overall Critique textarea so the critic sees the
    // inserted quote and can keep typing. Deferred a tick so the tracked
    // append has flushed to the DOM first.
    setTimeout(() => {
      if (this._destroyed) {
        return;
      }
      this._focusWritingSurface();
    }, 0);
  }

  get metadata() {
    return this.args.model?.metadata ?? null;
  }

  get topic() {
    return this.args.model?.topic ?? null;
  }

  // The photographer (topic OP) display name for the request heading.
  // Prefer their full name (`details.created_by.name`), falling back to
  // username, then null when neither is available (e.g. `details` not
  // loaded) so the heading can use its generic "Photographer's request".
  get photographerName() {
    const createdBy = this.topic?.details?.created_by;
    const name = createdBy?.name?.trim();
    if (name) {
      return name;
    }
    const username = createdBy?.username?.trim();
    return username || null;
  }

  // The photographer (topic OP) user object for the request avatar —
  // carries username + avatar_template so the `dAvatar` helper and the
  // `data-user-card` trigger work exactly like a native Discourse avatar.
  // Null when `details` isn't loaded, so the avatar is simply omitted.
  get photographer() {
    return this.topic?.details?.created_by ?? null;
  }

  // Profile URL for the avatar link (subfolder-safe). Used as the href
  // fallback; the click handler below opens the user card in-place.
  get photographerPath() {
    const username = this.photographer?.username;
    return username ? getURL(`/u/${username}`) : null;
  }

  // Open the native user card for the photographer. Discourse's user-card
  // click delegation is bound to #main-outlet (and a few containers) but
  // never the DModal's portal, so a bare `data-user-card` click never
  // reaches it from inside the workspace. Trigger the same appEvent the
  // topic header (also outside #main-outlet) uses to open the card, and
  // preventDefault the href so we stay in the workspace instead of routing
  // to the profile page.
  @action
  showPhotographerCard(event) {
    const username = this.photographer?.username;
    if (!username) {
      return;
    }
    this.appEvents.trigger(
      "topic-header:trigger-user-card",
      username,
      event.target,
      event
    );
    event.preventDefault();
  }

  // Heading above the request values: "{Photographer}'s request" using the
  // OP's full name when known, else the generic "Photographer's request".
  get requestHeading() {
    const name = this.photographerName;
    return name
      ? i18n("npn_critique_reply.modal.request_heading_named", { name })
      : i18n("npn_critique_reply.modal.request_heading");
  }

  // The photographer's first name only (first token of their full name),
  // for the friendlier "View Mike's Notes" button. Derived from the full
  // name specifically — null when only a username is available, so the
  // button falls back to the generic "View Photographer's Notes" rather
  // than showing a bare username.
  get photographerFirstName() {
    const name = this.topic?.details?.created_by?.name?.trim();
    if (!name) {
      return null;
    }
    return name.split(/\s+/)[0];
  }

  // Label for the notes disclosure button: "View {First}'s Notes" when the
  // OP's first name is known, else the generic "View Photographer's Notes".
  get photographersNotesViewLabel() {
    const name = this.photographerFirstName;
    return name
      ? i18n("npn_critique_reply.modal.photographers_notes.view_named", {
          name,
        })
      : i18n("npn_critique_reply.modal.photographers_notes.view");
  }

  // Title of the notes overlay panel: "{First}'s Notes" when the OP's first
  // name is known, else the generic "Photographer's Notes" — mirrors the
  // View-notes trigger so the panel it opens carries the same name.
  get photographersNotesTitle() {
    const name = this.photographerFirstName;
    return name
      ? i18n("npn_critique_reply.modal.photographers_notes.title_named", {
          name,
        })
      : i18n("npn_critique_reply.modal.photographers_notes.title");
  }

  // Set by callers that open the modal to EDIT an existing critique
  // reply (rather than create a new one). When present the modal:
  //   • restores annotations from `editingPost.npn_visual_notes`
  //   • restores text by parsing the heading + image markdown out of
  //     `editingPost.raw`
  //   • skips draft load/save/clear entirely (drafts are an
  //     in-progress concept; edits go straight to the post)
  //   • flips the primary footer label to "Update Critique" and
  //     calls the PUT update endpoint instead of POST create
  //   • hides Edit-in-Composer and Reply-Normally (escape hatches
  //     for the new-critique flow don't apply when editing)
  get editingPost() {
    return this.args.model?.editingPost ?? null;
  }

  get isEditing() {
    return !!this.editingPost;
  }

  // Footer primary-action label in PREVIEW mode — the actual post /
  // update gate. Swaps on edit / posting state. In edit mode (non-
  // preview), the primary button instead reads "Preview Critique" via
  // `previewButtonLabel` below — Post / Update only happens after the
  // user confirms from the preview view.
  get postButtonLabel() {
    const isUpdate = this.isEditing || this._posted;
    if (this.isPosting) {
      return isUpdate
        ? "npn_critique_reply.modal.updating"
        : "npn_critique_reply.modal.posting";
    }
    return isUpdate
      ? "npn_critique_reply.modal.update_critique"
      : "npn_critique_reply.modal.post_critique";
  }

  // Primary footer label while editing (non-preview). Always "Preview
  // Critique" — Post / Update is the second click, fired from the
  // preview footer. `previewBuilding` swaps in a transient label
  // while the canvas export runs.
  get previewButtonLabel() {
    if (this.previewBuilding) {
      return "npn_critique_reply.modal.preparing_visual_notes";
    }
    return "npn_critique_reply.modal.preview_critique";
  }

  // A preview is allowed any time the workspace has content — text,
  // visual notes, or a processing example. Stays in sync with the
  // existing Post-Critique validation so the gate behaves the same.
  get canPreview() {
    return (
      this.hasUnsavedText ||
      this.hasAnyImageAnnotations ||
      this.hasProcessingExample
    );
  }

  // Title for the Preview button. When the modal has no
  // preview-eligible content the disabled-affordance tooltip
  // surfaces; otherwise undefined so DButton renders without a
  // title. Pulled into a getter because expressing this with
  // `{{unless this.canPreview "..."}}` in the template appears to
  // trip Glimmer's helper-as-component resolution on some Ember
  // versions, surfacing as "Expected a dynamic component
  // definition" mid-render.
  get previewButtonTitle() {
    if (this.canPreview) {
      return null;
    }
    return "npn_critique_reply.modal.preview_critique_disabled_title";
  }

  // Composed CSS class string for the DModal root. Was four inline
  // {{if}} / {{unless}} helper expressions concatenated in the
  // template, which surfaced "Expected a dynamic component
  // definition" errors mid-render — every time one of the gated
  // tracked properties (hasImage, visualFocusMode, cropMode,
  // previewMode) changed, Glimmer re-evaluated the helper chain
  // and tripped its helper-resolution path on some Ember versions.
  // Compute the whole class string here and bind once.
  get modalClassNames() {
    const parts = ["npn-critique-reply-modal", "--workspace"];
    if (!this.hasImage && !this.isProjectCritique) {
      parts.push("npn-critique-reply-modal--no-image");
    }
    if (this.visualFocusMode) {
      parts.push("npn-critique-reply-modal--visual-focus");
    }
    if (this.cropMode) {
      parts.push("npn-critique-reply-modal--crop-mode");
    }
    if (this.previewMode) {
      parts.push("npn-critique-reply-modal--preview");
    }
    if (this.isFullscreen) {
      parts.push("npn-critique-reply-modal--fullscreen");
    }
    if (this.dockedExperimentEnabled) {
      parts.push("npn-critique-reply-modal--docked-experiment");
      if (this._dockedResizing) {
        parts.push("npn-critique-reply-modal--docked-resizing");
      }
    }
    return parts.join(" ");
  }

  // ---- Docked-experiment resize ----------------------------------------
  //
  // Gated by the `npn_critique_reply_docked_experiment` setting. The
  // docked workspace gets a top-edge grippie (rendered in DModal's
  // `<:aboveHeader>` slot) that drags the panel taller/shorter, like the
  // composer. Height is written to `--npn-docked-height` on the modal
  // root (DModal forwards `style` via `...attributes`), inherited by
  // `.d-modal__container` where the SCSS reads it; persisted so the
  // critic's chosen height survives reopen.

  get dockedExperimentEnabled() {
    return this.siteSettings.npn_critique_reply_docked_experiment;
  }

  // EXPERIMENTAL: render the rich (WYSIWYG) DEditor instead of the plain
  // <Textarea> for the critique writing surface. Markdown stays the
  // stored value in both editor modes, so drafts/preview/post are
  // unaffected. Off by default — see the matching site setting.
  get richEditorEnabled() {
    return this.siteSettings.npn_critique_reply_rich_editor_experiment;
  }

  // DEditor shows no box at all when the rich editor's code doesn't come, and
  // says nothing. So the workspace waits for that code first. Without it,
  // DEditor gets its plain Markdown box for as long as this workspace is open.
  // The critic's own choice of editor stays as it is.
  async _chooseEditor() {
    if (this.richEditorEnabled && this.currentUser?.useRichEditor) {
      try {
        await richEditorLoads();
      } catch (e) {
        if (this._destroyed) {
          return;
        }
        this._recordError("rich_editor_load", e, null, "warn");
        this.richEditorLost = true;
      }
    }
    this.editorChosen = true;
  }

  get forcedEditorMode() {
    return this.richEditorLost
      ? USER_OPTION_COMPOSITION_MODES.markdown
      : undefined;
  }

  // Inline `style` for the modal root. Sets the height custom property
  // only when docked AND a height has been chosen — otherwise the SCSS
  // fallback (60vh) applies. Harmless when the setting is off (the var
  // goes unread).
  get dockedStyle() {
    if (!this.dockedExperimentEnabled || this._dockedHeightPx == null) {
      return null;
    }
    return htmlSafe(`--npn-docked-height: ${this._dockedHeightPx}px;`);
  }

  // Site-header height to keep clear above the dock, mirroring the core
  // composer's `100vh - var(--header-offset)`. Read the same CSS var so we
  // track the theme's header height (and sticky banners); fall back to a
  // measured header element, then to ~4em.
  _dockedHeaderOffsetPx() {
    let offset = NaN;
    try {
      offset = parseFloat(
        getComputedStyle(document.documentElement).getPropertyValue(
          "--header-offset"
        )
      );
    } catch {
      offset = NaN;
    }
    if (!offset || Number.isNaN(offset)) {
      const header =
        document.querySelector(".d-header-wrap") ??
        document.querySelector("header.d-header");
      offset = header?.getBoundingClientRect?.().height ?? NaN;
    }
    if (!offset || Number.isNaN(offset)) {
      offset = DOCKED_HEADER_FALLBACK_PX;
    }
    return offset;
  }

  _clampDockedHeight(px) {
    // Grow up to the site header, exactly like the core composer — no gap.
    const max = Math.max(
      DOCKED_MIN_HEIGHT,
      Math.round(window.innerHeight - this._dockedHeaderOffsetPx())
    );
    return Math.min(Math.max(px, DOCKED_MIN_HEIGHT), max);
  }

  @action
  startDockedResize(event) {
    // Primary button / touch / pen only; ignore secondary clicks.
    if (event.button != null && event.button !== 0) {
      return;
    }
    event.preventDefault();

    this._dockedResizing = true;

    const onMove = (moveEvent) => {
      // The grippie sits at the panel's top edge; dragging up grows the
      // panel. Height = distance from the pointer to the viewport bottom.
      const clientY =
        moveEvent.touches?.[0]?.clientY ?? moveEvent.clientY ?? 0;
      const next = this._clampDockedHeight(window.innerHeight - clientY);
      this._dockedHeightPx = next;
    };

    const onUp = () => {
      this._dockedResizing = false;
      window.removeEventListener("pointermove", onMove);
      window.removeEventListener("pointerup", onUp);
      window.removeEventListener("pointercancel", onUp);
      this.#dockedPointerMove = null;
      this.#dockedPointerUp = null;
      if (this._dockedHeightPx != null) {
        writeNumber(STORAGE_KEY_DOCKED_HEIGHT, this._dockedHeightPx);
      }
    };

    this.#dockedPointerMove = onMove;
    this.#dockedPointerUp = onUp;
    window.addEventListener("pointermove", onMove);
    window.addEventListener("pointerup", onUp);
    window.addEventListener("pointercancel", onUp);
  }

  // Keyboard a11y: arrow keys nudge the height when the grippie is
  // focused, so resize isn't mouse-only.
  @action
  nudgeDockedResize(event) {
    const STEP = 32;
    let delta = 0;
    if (event.key === "ArrowUp") {
      delta = STEP;
    } else if (event.key === "ArrowDown") {
      delta = -STEP;
    } else {
      return;
    }
    event.preventDefault();
    const current =
      this._dockedHeightPx ?? Math.round(window.innerHeight * 0.6);
    this._dockedHeightPx = this._clampDockedHeight(current + delta);
    writeNumber(STORAGE_KEY_DOCKED_HEIGHT, this._dockedHeightPx);
  }

  // Re-clamp the stored height to the current viewport. Only ever
  // shrinks (clamp's max is viewport-relative), so a tall panel collapses
  // to fit when the window gets shorter — keeping the top-edge grippie
  // on-screen — and the persisted value follows.
  _reclampDockedHeight() {
    if (this._dockedHeightPx == null) {
      return;
    }
    const clamped = this._clampDockedHeight(this._dockedHeightPx);
    if (clamped !== this._dockedHeightPx) {
      this._dockedHeightPx = clamped;
      writeNumber(STORAGE_KEY_DOCKED_HEIGHT, this._dockedHeightPx);
    }
  }

  _teardownDockedResize() {
    if (this.#dockedPointerMove) {
      window.removeEventListener("pointermove", this.#dockedPointerMove);
      this.#dockedPointerMove = null;
    }
    if (this.#dockedPointerUp) {
      window.removeEventListener("pointerup", this.#dockedPointerUp);
      window.removeEventListener("pointercancel", this.#dockedPointerUp);
      this.#dockedPointerUp = null;
    }
    if (this.#dockedWindowResize) {
      window.removeEventListener("resize", this.#dockedWindowResize);
      this.#dockedWindowResize = null;
    }
  }

  // ---- Image versions --------------------------------------------------

  get imageVersions() {
    return this.metadata?.image_versions ?? null;
  }

  get versions() {
    const v = this.imageVersions?.versions;
    return Array.isArray(v) ? v : [];
  }

  get hasVersions() {
    return this.versions.length > 0;
  }

  get hasMultipleVersions() {
    return this.versions.length > 1;
  }

  // Effective version key: explicit user choice (when set via
  // selectVersion / _restoreDraft) wins, otherwise fall back to the
  // server-supplied default. This used to be a lazy-init that wrote
  // back to the tracked `_selectedVersionKey` on first read, but
  // modern Glimmer asserts on tracked writes during a render
  // computation that already read the same field — the lazy-init
  // pattern was a latent bug and started crashing once an unrelated
  // getter (effectiveImageUrl post the multi-image picker) shifted
  // the read order enough to surface it.
  get selectedVersionKey() {
    return this._selectedVersionKey ?? this.imageVersions?.default_key ?? null;
  }

  get selectedVersion() {
    if (!this.hasVersions) {
      return null;
    }
    const key = this.selectedVersionKey;
    return (
      this.versions.find((v) => v.key === key) ??
      this.versions.find((v) => v.key === this.imageVersions?.default_key) ??
      this.versions[0]
    );
  }

  // Submissions plugin lets the OP attach up to 5 images. The server
  // exposes them via `metadata.submission_images` (array of
  // { index, upload_id, url, label }). The primary image is at index
  // 0 and ALSO appears in `image_versions` (alongside any revisions).
  // The picker UI only renders when there are 2+ images here.
  get submissionImages() {
    const list = this.metadata?.submission_images;
    return Array.isArray(list) ? list : [];
  }

  get hasMultipleSubmissionImages() {
    return this.submissionImages.length >= 2;
  }

  get selectedImageIndex() {
    return this._selectedImageIndex;
  }

  get selectedSubmissionImage() {
    if (!this.hasMultipleSubmissionImages) {
      return null;
    }
    return (
      this.submissionImages.find(
        (img) => img.index === this._selectedImageIndex
      ) ?? this.submissionImages[0]
    );
  }

  // Per-image activity: does this image carry any critique work yet —
  // visual annotations or image-specific notes text? Drives the subtle
  // "has notes" marker on the image-navigation pills. The active image
  // reads its live tracked annotation fields; others read cold storage.
  _imageHasActivity(index) {
    if (index === this._selectedImageIndex) {
      if (this.hasVisualAnnotations) {
        return true;
      }
    } else if (
      snapshotHasAnnotations(this._annotationsByImageIndex.get(index))
    ) {
      return true;
    }
    return this._imageNotesForIndex(index).trim().length > 0;
  }

  // Image-navigation pills enriched with per-image activity + an
  // accessible label, leaving the raw `submissionImages` array untouched.
  // `number` is 1-based for display/aria. Recomputes on image switch
  // (`_selectedImageIndex`) and on active-image annotation/notes edits
  // (tracked), which is when a pill's activity can change.
  get submissionImageNav() {
    return this.submissionImages.map((img) => {
      const hasActivity = this._imageHasActivity(img.index);
      return {
        index: img.index,
        label: img.label,
        hasActivity,
        ariaLabel: i18n(
          hasActivity
            ? "npn_critique_reply.modal.image_picker.pill_active"
            : "npn_critique_reply.modal.image_picker.pill",
          { number: img.index + 1 }
        ),
      };
    });
  }

  // Revision/version chain only applies to the PRIMARY image. When the
  // critic has switched to a secondary submission image, the version
  // picker hides and we don't try to splice in revision URLs.
  get versionSelectorAvailable() {
    return this._selectedImageIndex === 0 && this.hasMultipleVersions;
  }

  get isOnFirstSubmissionImage() {
    return this._selectedImageIndex <= 0;
  }

  get isOnLastSubmissionImage() {
    const count = this.submissionImages.length;
    return count === 0 || this._selectedImageIndex >= count - 1;
  }

  get effectiveImageUrl() {
    // A rebaked rotate/flip bitmap, when present, wins over the
    // version/submission chain. The data URL is a JPEG produced from
    // the original source so the <img> tag swap reuses the same
    // ResizeObserver + Konva re-mount path that version-switching
    // already drives.
    const transformed = this._transformedImageUrls.get(
      this._selectedImageIndex
    );
    if (transformed) {
      return transformed;
    }
    // Secondary submission images (index >= 1) use their own URL
    // directly — they don't currently have a revision chain.
    if (this._selectedImageIndex > 0) {
      const img = this.selectedSubmissionImage;
      if (img?.url) {
        return getURLWithCDN(img.url);
      }
    }
    const version = this.selectedVersion;
    if (version?.url) {
      return getURLWithCDN(version.url);
    }
    return this._legacyImageUrl;
  }


  get hasImage() {
    return !!this.effectiveImageUrl;
  }

  get _legacyImageUrl() {
    const topic = this.topic;
    if (!topic) {
      return null;
    }
    const raw = topic.thumbnails ?? topic.get?.("thumbnails");
    if (Array.isArray(raw) && raw.length > 0) {
      const usable = raw.filter((t) => t?.url);
      if (usable.length > 0) {
        const sorted = [...usable].sort(
          (a, b) =>
            (a.max_width ?? a.width ?? 0) - (b.max_width ?? b.width ?? 0)
        );
        const target = 1280;
        const fitsTarget = [...sorted]
          .reverse()
          .find((t) => (t.max_width ?? t.width ?? 0) <= target);
        return (fitsTarget ?? sorted[sorted.length - 1]).url;
      }
    }
    return topic.image_url ?? topic.get?.("image_url") ?? null;
  }

  get imageAlt() {
    const version = this.selectedVersion;
    const title = this.topic?.title;
    if (version?.label) {
      return title
        ? i18n("npn_critique_reply.modal.image_alt_versioned_with_title", {
            label: version.label,
            title,
          })
        : i18n("npn_critique_reply.modal.image_alt_versioned", {
            label: version.label,
          });
    }
    return title
      ? i18n("npn_critique_reply.modal.image_alt_with_title", { title })
      : i18n("npn_critique_reply.modal.image_alt");
  }

  get showingVersionLabel() {
    // When the large view is the processing example, the caption
    // describes THAT — not the underlying selected reference
    // version. Annotations + version selector still operate on the
    // reference behind the scenes; this caption tracks what the
    // user is looking at.
    if (this.viewingProcessingExample) {
      return i18n(
        "npn_critique_reply.modal.showing_processing_example"
      );
    }
    const v = this.selectedVersion;
    if (!v) {
      return null;
    }
    return i18n("npn_critique_reply.modal.showing_version", { label: v.label });
  }

  // ---- Large-image view --------------------------------------------------

  get viewingProcessingExample() {
    return (
      this.largeImageView === LARGE_IMAGE_VIEW_PROCESSING_EXAMPLE &&
      this.hasProcessingExample
    );
  }

  get viewingReference() {
    // The view defaults to reference whenever there's no processing
    // example to show — guards against a stale "processing_example"
    // flag (e.g. if state goes through a weird intermediate after
    // remove). Annotations + visual tools are gated on this getter.
    return !this.viewingProcessingExample;
  }

  // Single source of truth for what URL the large image area shows.
  // `effectiveImageUrl` keeps pointing at the reference version so
  // the visual-notes canvas export pipeline (which always bakes
  // annotations onto the reference) is unaffected.
  get largeImageUrl() {
    if (this.viewingProcessingExample) {
      return this.processingExample?.url ?? this.effectiveImageUrl;
    }
    return this.effectiveImageUrl;
  }

  get largeImageAlt() {
    if (this.viewingProcessingExample) {
      return i18n(
        "npn_critique_reply.modal.processing_example.large_alt"
      );
    }
    return this.imageAlt;
  }

  @action
  setLargeImageView(view) {
    // Validate against the known enum so a stale draft or external
    // caller can't push the modal into an unknown state.
    if (!LARGE_IMAGE_VIEWS.includes(view)) {
      return;
    }
    // Can't switch INTO processing_example without an upload.
    if (
      view === LARGE_IMAGE_VIEW_PROCESSING_EXAMPLE &&
      !this.hasProcessingExample
    ) {
      return;
    }
    if (this.largeImageView === view) {
      return;
    }
    this.largeImageView = view;
    this._scheduleDraftSaveAfterProcessingExampleChange();
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] set-large-image-view", {
        topicId: this.topic?.id,
        view,
      });
    }
  }

  get revisionNote() {
    const v = this.selectedVersion;
    return v?.kind === "revision" && v.note ? v.note : null;
  }

  // ---- Request summary -------------------------------------------------

  get critiqueStyleLabel() {
    return critiqueStyleLabel(this.metadata?.critique_style);
  }

  get feedbackFocusLabel() {
    return feedbackFocusLabel(this.metadata?.feedback_focus);
  }

  // ---- Artistic focus guidance ----------------------------------------
  //
  // When the photographer asked for Artistic / Expressive feedback on an
  // image, the workspace actively steers the critic toward it: a directive
  // under the request values, a mood-first editor placeholder, the
  // photographer's stated intent pinned beside the ask, mood-anchored Crop /
  // Attention note placeholders, and a reminder on the preview step.
  // Composition and processing stay in scope — the guidance asks that
  // suggestions be tied to how they change the feeling, not dropped.
  // Projects are excluded: the copy speaks about "the image", and project
  // critiques have their own cohesion-oriented prompts.
  get isArtisticFocus() {
    return (
      this.metadata?.feedback_focus === "artistic_expressive" &&
      !this.isProjectCritique
    );
  }

  // "{First} asked for…" when a real name is known, else the full display
  // name / username, else the generic "The photographer asked for…".
  _artisticCopy(key) {
    const name = this.photographerFirstName || this.photographerName;
    return name
      ? i18n(`npn_critique_reply.modal.artistic_focus.${key}_named`, { name })
      : i18n(`npn_critique_reply.modal.artistic_focus.${key}`);
  }

  get artisticDirective() {
    return this.isArtisticFocus ? this._artisticCopy("directive") : null;
  }

  get artisticPreviewReminder() {
    return this.isArtisticFocus ? this._artisticCopy("preview_reminder") : null;
  }

  // Placeholder for the Overall Critique editor. The Visual/Image Notes
  // editor keeps the neutral placeholder — its content is per-annotation.
  get overallCritiquePlaceholder() {
    return this.isArtisticFocus
      ? i18n("npn_critique_reply.modal.artistic_focus.textarea_placeholder")
      : i18n("npn_critique_reply.modal.textarea_placeholder");
  }

  // The photographer's stated intent to pin beside the ask on artistic
  // requests: the most intent-like structured field that's present
  // (in-depth "express or explore" → "why this image" → standard "about
  // this image"). Labelled with the field's own heading so it is never
  // presented as something the photographer didn't write. Null when the
  // focus isn't artistic or no such field exists (pre-plugin topics).
  get pinnedIntentField() {
    if (!this.isArtisticFocus) {
      return null;
    }
    const ORDER = [
      ["creative_direction", "express_or_explore"],
      ["creative_intent", "why_this_image"],
      ["about_this_image", "about_this_image"],
    ];
    for (const [key, labelKey] of ORDER) {
      const raw = this._topicAttr(`npn_${key}`);
      if ((raw ?? "").trim().length > 0) {
        return {
          raw,
          label: i18n(`npn_critique_reply.modal.structured_notes.${labelKey}`),
        };
      }
    }
    return null;
  }

  get pinnedIntentLabel() {
    return this.pinnedIntentField?.label ?? null;
  }

  get weeklyChallengeTitle() {
    return this.metadata?.weekly_challenge_title ?? null;
  }

  get weeklyChallengeDates() {
    return this.metadata?.weekly_challenge_dates ?? null;
  }

  get hasRequestSummary() {
    return !!(
      this.critiqueStyleLabel ||
      this.feedbackFocusLabel ||
      this.weeklyChallengeTitle ||
      this.weeklyChallengeDates
    );
  }

  // ---- Questions to consider ------------------------------------------
  //
  // Thinking aids only. Nothing here ever inserts text into the
  // textarea — the critic's prose stays entirely in their own voice.
  // The default trio adapts to the topic's critique style and feedback
  // focus; the "More ideas" groups are the same expandable bank
  // across every critique, with two conditional groups (visual notes
  // when the visual-tools panel is showing, project sequence for
  // project critiques).

  get _questionsToConsider() {
    return getQuestionsToConsider({
      critiqueStyle: this.metadata?.critique_style,
      feedbackFocus: this.metadata?.feedback_focus,
      submissionType: this.metadata?.submission_type,
      visualToolsEnabled: this.visualNotesAvailable,
    });
  }

  get defaultQuestions() {
    return this._questionsToConsider.defaultQuestions;
  }

  get moreIdeasGroups() {
    return this._questionsToConsider.groups;
  }

  // ---- Writing context (Overall Critique ↔ Image Notes) ---------------

  // The textarea binds to this. Reads/writes whichever context is
  // active, so a single field + single autocomplete/mention setup
  // serves both the overall critique and the selected image's notes.
  get activeWritingText() {
    return this.activeWritingContext === WRITING_CONTEXT_IMAGE
      ? this._activeImageNotes
      : this.overallCritiqueText;
  }

  set activeWritingText(value) {
    const next = value ?? "";
    if (this.activeWritingContext === WRITING_CONTEXT_IMAGE) {
      this._activeImageNotes = next;
    } else {
      this.overallCritiqueText = next;
    }
  }

  get writingContextIsImage() {
    return this.activeWritingContext === WRITING_CONTEXT_IMAGE;
  }

  // Prefix for the visual-notes toolbar icon names. When the site opts into
  // FontAwesome Pro light icons (and the fontawesome-pro plugin supplies the
  // `fal-` symbols — see the matching registration in plugin.rb), every tool
  // button renders in the light weight so the row matches a light-icon
  // theme instead of a mix of light + solid. Empty string (the default)
  // leaves the normal names untouched, so stock Discourse is unaffected.
  get iconPrefix() {
    return this.siteSettings.npn_critique_reply_fontawesome_pro_light_icons
      ? "fal-"
      : "";
  }

  // The overall critique and the notes of each image, for an upload that arrives
  // when another one may be on screen.
  _texts() {
    const modal = this;
    const images = new Set(this._imageNotesByImageIndex.keys());
    images.add(this._selectedImageIndex);
    return [null, ...images].map((index) => ({
      get isOnScreen() {
        return modal.writingContextIsImage
          ? index === modal._selectedImageIndex
          : index === null;
      },
      get value() {
        return index === null
          ? modal.overallCritiqueText
          : modal._imageNotesForIndex(index);
      },
      set value(text) {
        if (index === null) {
          modal.overallCritiqueText = text;
        } else if (index === modal._selectedImageIndex) {
          modal._activeImageNotes = text;
        } else {
          modal._imageNotesByImageIndex.set(index, text);
        }
        modal._autosaver?.schedule?.();
      },
    }));
  }

  // Notes text for a given image index — the active image reads the
  // live tracked field, others read cold storage. Always a string.
  _imageNotesForIndex(index) {
    if (index === this._selectedImageIndex) {
      return this._activeImageNotes ?? "";
    }
    return this._imageNotesByImageIndex.get(index) ?? "";
  }

  // Push the active image's notes into cold storage. Called before any
  // operation that reads the whole per-image map (image switch, draft
  // build, post compose, preview) so the active edits are included.
  _snapshotActiveImageNotes() {
    this._imageNotesByImageIndex.set(
      this._selectedImageIndex,
      this._activeImageNotes ?? ""
    );
  }

  // True when ANY image carries notes text — the active one or any in
  // cold storage. Drives the single-image notes-tab visibility and the
  // preview/post "has content" gates.
  get hasAnyImageNotes() {
    if ((this._activeImageNotes ?? "").trim().length > 0) {
      return true;
    }
    for (const [idx, text] of this._imageNotesByImageIndex) {
      if (idx !== this._selectedImageIndex && (text ?? "").trim().length > 0) {
        return true;
      }
    }
    return false;
  }

  // True when the Overall Critique holds text. Drives the "has content" dot
  // on the Overall tab so the critic can see at a glance their writing is
  // still there after the view auto-switches to Image Notes.
  get hasOverallContent() {
    return (this.overallCritiqueText ?? "").trim().length > 0;
  }

  // The Image Notes / Visual Notes tab. BOTH single- and multi-image
  // critiques open with only Overall Critique — the second context is
  // revealed once it's actually needed, so a plain written critique
  // never sees a tab it doesn't use. It becomes available when:
  //   • the first annotation has been created (sticky `_imageNotesRevealed`),
  //   • the active writing context is already Image Notes (restore/edit
  //     resumed there — never strand the active context without its tab),
  //   • any image carries annotations, or
  //   • any image carries notes text (never hide a field with content).
  get imageNotesTabAvailable() {
    return (
      this._imageNotesRevealed ||
      this.writingContextIsImage ||
      this.hasAnyImageAnnotations ||
      this.hasAnyImageNotes
    );
  }

  // Label for the notes tab: single-image critiques say "Visual Notes"
  // (the marks on the one image); multi-image say "Image Notes".
  get imageNotesTabLabel() {
    return this.hasMultipleSubmissionImages
      ? i18n("npn_critique_reply.modal.writing_context.image_notes")
      : i18n("npn_critique_reply.modal.writing_context.visual_notes");
  }

  get overallTabLabel() {
    return i18n("npn_critique_reply.modal.writing_context.overall");
  }

  // Mark count shown on the notes tab — the SELECTED image's TAGGED
  // annotation count (unlabelled Skip marks don't bump the badge).
  // 0 → no badge.
  get activeImageMarkCount() {
    return this.taggedAnnotationCount;
  }

  // Tooltip + accessible label that disambiguates the numeric badge on
  // the Image Notes tab ("1 visual annotation" / "2 visual annotations"),
  // so the bare "1" can't be misread as the image number or note count.
  // Counting rule: tagged visual annotations on the currently selected
  // image (same value as the badge); image-note text is NOT counted.
  get imageNotesCountLabel() {
    return i18n("npn_critique_reply.modal.writing_context.annotation_count", {
      count: this.taggedAnnotationCount,
    });
  }

  // "Editing notes for Image 2 of 4" — only meaningful for multi-image
  // submissions while the Image Notes context is active. Null otherwise
  // so the template can omit the indicator.
  get imageNotesContextLabel() {
    if (!this.writingContextIsImage || !this.hasMultipleSubmissionImages) {
      return null;
    }
    return i18n("npn_critique_reply.modal.writing_context.editing_image", {
      current: this._selectedImageIndex + 1,
      total: Math.max(this.submissionImages.length, 1),
    });
  }

  // Heading above the textarea, per active context.
  get writingPanelHeading() {
    if (!this.writingContextIsImage) {
      return i18n("npn_critique_reply.modal.your_critique");
    }
    return this.hasMultipleSubmissionImages
      ? i18n("npn_critique_reply.modal.writing_context.image_notes_heading")
      : i18n("npn_critique_reply.modal.writing_context.visual_notes_heading");
  }

  // Helper copy below the heading, per active context.
  // Switch the textarea between Overall Critique and Image Notes. No-op
  // when the target context is already active or when the Image Notes
  // tab isn't available yet (single-image, no marks/notes). Moves focus
  // back into the textarea so keyboard users keep writing.
  @action
  setWritingContext(context) {
    const next =
      context === WRITING_CONTEXT_IMAGE
        ? WRITING_CONTEXT_IMAGE
        : WRITING_CONTEXT_OVERALL;
    if (next === WRITING_CONTEXT_IMAGE && !this.imageNotesTabAvailable) {
      return;
    }
    if (next === this.activeWritingContext) {
      return;
    }
    this._uploads.giveUpUnread();
    this.activeWritingContext = next;
    // Clicking back to Overall Critique means the critic found their
    // writing — retire the reassurance hint for good.
    if (next === WRITING_CONTEXT_OVERALL && this._contextSwitchHintVisible) {
      this._dismissContextSwitchHint();
    }
    this.validationMessage = null;
    setTimeout(() => {
      if (this._destroyed) {
        return;
      }
      this._focusWritingSurface();
    }, 0);
  }

  // Per-user localStorage key for the "seen the reassurance hint" flag.
  get _contextSwitchHintSeenKey() {
    return `${STORAGE_KEY_CONTEXT_HINT_SEEN}.${this.currentUser?.id ?? "anon"}`;
  }

  // Hide the reassurance hint and remember it so it never shows again.
  _dismissContextSwitchHint() {
    this._contextSwitchHintVisible = false;
    writeBool(this._contextSwitchHintSeenKey, true);
  }

  @action
  dismissContextSwitchHint() {
    this._dismissContextSwitchHint();
  }

  // ---- Reply text preparation -----------------------------------------

  get hasUnsavedText() {
    return (
      this.overallCritiqueText.trim().length > 0 ||
      this.hasAnyImageNotes ||
      this.hasVoiceNote
    );
  }

  // ---- Voice note (experimental) ---------------------------------------

  get voiceNoteAvailable() {
    return !!this.siteSettings.npn_critique_reply_voice_note_experiment;
  }

  // A note restored from a posted reply still counts when the setting
  // has since been turned off — otherwise an unrelated edit would
  // silently delete the recording from the post.
  get hasVoiceNote() {
    return !!this.voiceNote;
  }

  @action
  setVoiceBusy(busy, take) {
    this._voiceBusy = busy;
    this._take = take;
  }

  // Posting in the middle of a take ends the take and waits for its upload.
  // Resolves false when that take didn't make it. The recorder says why, and
  // keeps the take. Nothing is posted without it until the critic removes it.
  async _finishVoiceNote() {
    return !this._voiceBusy || this._take.finish();
  }

  @action
  setVoiceNote(voiceNote) {
    this.voiceNote = voiceNote ?? null;
    if (voiceNote) {
      this.validationMessage = null;
    }
    // Save right away rather than waiting for the next keystroke: a
    // finished take is the most expensive thing in the draft to lose.
    if (!this._restoringDraft) {
      this._autosaver?.schedule?.();
    }
  }

  // The recorder started a take: also record where the critic's pointer
  // is over the reference image, so the post can replay it in sync with
  // the audio. Tied to the image on screen NOW — if they switch images
  // mid-take the pointer simply reads as "off the image" until they
  // come back.
  @action
  startVoicePointerCapture() {
    this._voicePointerCapture?.capture.stop();
    const imageIndex = this._selectedImageIndex;
    const capture = new PointerTimelineCapture({
      resolveTarget: () =>
        this._selectedImageIndex === imageIndex
          ? document.querySelector(
              ".npn-critique-reply-modal .npn-critique-image-reference__img"
            )
          : null,
    });
    this._voicePointerCapture = {
      capture,
      imageIndex,
      imageTransform: this._imageTransformForIndex(imageIndex),
    };
    capture.start();
  }

  // The take ended. Returns the fields the recorder merges into the
  // note it hands to `setVoiceNote` (nothing when the take was thrown
  // away or the pointer never touched the image).
  @action
  stopVoicePointerCapture({ discarded } = {}) {
    const session = this._voicePointerCapture;
    this._voicePointerCapture = null;
    if (!session) {
      return null;
    }
    const timeline = session.capture.stop();
    if (discarded || timeline.points.length < 3) {
      return null;
    }
    return {
      timeline,
      imageIndex: session.imageIndex,
      imageTransform: session.imageTransform,
    };
  }

  // `voice_note` request payload. The pointer timeline only goes along
  // when there is an image it still lines up with:
  //   • the image must be oriented as it was during the take (a later
  //     rotate / flip moves everything the pointer was over), and
  //   • the replay image is that image's flattened visual-notes export
  //     when this post has one (so the marks being discussed are
  //     visible), otherwise the plain source image — which only matches
  //     when no rotate / flip is applied.
  // Otherwise the audio still posts, without the pointer.
  _buildVoiceNotePayload(visualBlocks) {
    const note = this.voiceNote;
    if (!note) {
      return null;
    }
    let stageImageUrl = null;
    if (note.timeline) {
      const index = note.imageIndex ?? 0;
      const current = this._imageTransformForIndex(index);
      if (transformKey(current) === transformKey(note.imageTransform)) {
        const block = (visualBlocks ?? []).find((b) => b.index === index);
        stageImageUrl =
          block?.upload?.url ??
          (current ? null : this._sourceUrlForImageIndex(index));
      }
    }
    return buildVoiceNotePayload(note, { stageImageUrl });
  }

  _composeVoiceNoteBlock() {
    return voiceNoteMarkdown(
      this.voiceNote,
      i18n("npn_critique_reply.modal.voice_note.embed_label")
    );
  }

  // The post was changed without the workspace, in a way that it can't fully
  // show (see PostedText on the server).
  @tracked hasUnplacedChanges = false;
  // Which text of the post is being edited.
  _editedTextDigest = null;

  // True while the edited critique's text, which may hold a voice note, isn't
  // here.
  _voiceNoteUnknown = false;

  // Edit mode: carry a previously posted voice note over. Prefer the
  // stored `npn_voice_note` payload (it has the pointer timeline); fall
  // back to finding the audio embed in the reply's markdown — fetching
  // the raw when the post model doesn't have it loaded.
  async _restoreVoiceNoteFromPost(post) {
    // Called from the constructor, i.e. inside the modal's first render
    // computation. Yield first so no tracked state is read or written
    // in that frame — Glimmer asserts on a read-then-write there (and
    // `_recordError` reads enough state to trip the same assertion).
    await Promise.resolve();
    const stored = voiceNoteFromPayload(post.npn_voice_note);
    // A recording that was taken out of the post stays out. Beside visual notes
    // it comes back with a notice (see PostedText), and `raw` may be missing.
    if (stored && (post.npn_visual_notes || post.raw.includes(stored.shortUrl))) {
      this._restoreSavedWork(() => {
        this.voiceNote = stored;
      });
      return;
    }
    try {
      await this._findVoiceNoteInPost(post);
    } catch (e) {
      this._recordError("voice_note_restore", e, null, "warn");
    }
  }

  async _findVoiceNoteInPost(post) {
    this._voiceNoteUnknown = true;
    const raw = post.raw ?? (await loadPostText(post.id)).raw;
    if (this._destroyed) {
      return;
    }
    this._voiceNoteUnknown = false;
    if (!this.voiceNote) {
      this._restoreSavedWork(() => {
        this.voiceNote = parseVoiceNoteFromRaw(raw);
      });
    }
  }

  // Sync path — used when there's no headed visual-notes / example
  // block, i.e. a text-only critique. Adds the "Regarding Revision N:"
  // prefix on revisions; original is returned as-is. Operates on the
  // OVERALL critique text (image notes only ever render under a headed
  // image block, which suppresses this prefix path).
  _textOnlyRaw() {
    const text = this.overallCritiqueText.trim();
    if (!text) {
      return "";
    }
    const v = this.selectedVersion;
    if (v?.kind === "revision" && v.label) {
      return `${revisionLine(v)}\n\n${text}`;
    }
    return text;
  }

  get hasVisualAnnotations() {
    return (
      this.notes.length > 0 ||
      !!this.crop ||
      this.hasEyePath ||
      this.attentionPulls.length > 0 ||
      this.strongAreas.length > 0 ||
      this.directionArrows.length > 0 ||
      this.relationshipArrows.length > 0
    );
  }

  // True when ANY submission image has annotations — the active one
  // OR any cold-storage snapshot. Used by the post / preview gates
  // so a critic who marked up image 2 and then flipped back to image
  // 1 (which is empty) can still post / preview.
  get hasAnyImageAnnotations() {
    if (this.hasVisualAnnotations) {
      return true;
    }
    for (const [idx, snap] of this._annotationsByImageIndex) {
      if (idx !== this._selectedImageIndex && snapshotHasAnnotations(snap)) {
        return true;
      }
    }
    return false;
  }

  // True when the workspace holds something worth persisting as a
  // draft: written text (overall or any image notes), any visual
  // annotation on any image, an attached processing example, or a
  // rotate/flip applied to any image. Drives the autosave/flush
  // emptiness guard so a workspace that's opened-and-closed with
  // nothing done — or one whose draft was just discarded — never
  // (re)creates an empty server draft that would leave the entry-point
  // button stuck on "Resume Critique Draft".
  get hasMeaningfulDraftContent() {
    return (
      this.hasUnsavedText ||
      this.hasAnyImageAnnotations ||
      this.hasProcessingExample ||
      this.hasImageTransform ||
      this.hasProjectSuggestion
    );
  }

  // Whether any image carries a non-identity rotate/flip. The active
  // image's transform lives in `_imageTransform`; other images' live
  // in the per-image map (populated on image switch).
  get hasImageTransform() {
    if (!isIdentityTransform(this._imageTransform)) {
      return true;
    }
    for (const t of this._imageTransformsByImageIndex.values()) {
      if (!isIdentityTransform(t)) {
        return true;
      }
    }
    return false;
  }

  // Walk every image's stored annotation array of the given key
  // (notes / attentionPulls / strongAreas / etc.) and yield each
  // annotation in submission order. Used to compute label uniqueness
  // across the WHOLE critique — A1, D1, E1, [N] should not repeat
  // between images, otherwise the cooked post can't distinguish
  // "D1 on image 1" from "D1 on image 2".
  _allAnnotationsAcrossImages(key) {
    const out = [];
    const indices = new Set([this._selectedImageIndex]);
    for (const i of this._annotationsByImageIndex.keys()) {
      indices.add(i);
    }
    for (const idx of indices) {
      if (idx === this._selectedImageIndex) {
        const live = this[key];
        if (Array.isArray(live)) {
          for (const a of live) {
            out.push(a);
          }
        }
      } else {
        const snap = this._annotationsByImageIndex.get(idx);
        const list = snap?.[key];
        if (Array.isArray(list)) {
          for (const a of list) {
            out.push(a);
          }
        }
      }
    }
    return out;
  }

  _allLabelsAcrossImages(key) {
    return this._allAnnotationsAcrossImages(key)
      .map((a) => a?.label)
      .filter((l) => typeof l === "string" && l.length > 0);
  }

  // Highest pin number used anywhere in the critique. Pin "labels" are
  // the integer number itself, rendered as `[N]` in the post — they
  // need to be unique across images too.
  _maxPinNumberAcrossImages() {
    let max = 0;
    for (const note of this._allAnnotationsAcrossImages("notes")) {
      const n = Number.isInteger(note?.number) ? note.number : 0;
      if (n > max) {
        max = n;
      }
    }
    return max;
  }

  // Count of crops across ALL images. Used by the numbered-crop
  // labeling rule: 1 total → "[Crop]" (unchanged), 2+ total → each
  // crop gets "[Crop N]" with the existing first crop retroactively
  // renamed in the textarea on the 1→2 transition.
  _cropCountAcrossImages() {
    let count = this.crop ? 1 : 0;
    for (const [idx, snap] of this._annotationsByImageIndex) {
      if (idx === this._selectedImageIndex) {
        continue;
      }
      if (snap?.crop) {
        count += 1;
      }
    }
    return count;
  }

  // 1→2 transition: there's exactly one crop in cold storage with no
  // label (the legacy "[Crop]" form). Stamp it as "Crop 1" in the
  // snapshot AND rewrite its image's notes so the token shifts from
  // "[Crop]" to "[Crop 1]". The new (second) crop will be labeled
  // "Crop 2" by the caller. The first crop lives on a non-active image
  // (the active image holds the second crop being added now), so its
  // "[Crop]" token sits in that image's cold-storage notes.
  _retroactivelyLabelFirstCrop() {
    for (const [idx, snap] of this._annotationsByImageIndex) {
      if (idx === this._selectedImageIndex) {
        continue;
      }
      if (snap?.crop && !snap.crop.label) {
        this._annotationsByImageIndex.set(idx, {
          ...snap,
          crop: { ...snap.crop, label: "Crop 1" },
        });
        // Rewrite token in that image's notes text. The only "[Crop]"
        // tokens present at this moment came from that first crop, so
        // replace globally — but never touch a "[Crop N]" that already
        // carries a number.
        const notes = this._imageNotesByImageIndex.get(idx);
        if (typeof notes === "string") {
          this._imageNotesByImageIndex.set(
            idx,
            notes.replace(/\[Crop\](?!\s*\d)/g, "[Crop 1]")
          );
        }
        return;
      }
    }
  }

  // Token format for the ACTIVE image's crop. Used by the popover
  // confirm path to append the right "[Crop]" / "[Crop N]" token to
  // the textarea.
  _activeCropToken() {
    const label = this.crop?.label;
    return label ? `[${label}]` : "[Crop]";
  }

  // Full count of marks on the active image — every shape, labelled or
  // not. Drives the a11y list summary so it matches the list below it
  // (which renders every mark, including unlabelled ones so they stay
  // selectable / removable for screen-reader users).
  get annotationCount() {
    return (
      this.notes.length +
      (this.crop ? 1 : 0) +
      this.eyePathCount +
      this.attentionPulls.length +
      this.strongAreas.length +
      this.directionArrows.length +
      this.relationshipArrows.length
    );
  }

  // Count shown on the Visual Notes tab badge. Counts only TAGGED marks
  // — those carrying a label badge ([N]/[Crop]/[A#]/[S#]/[E#]/[D#]/
  // [R#]). Eye paths and arrows can be left unlabelled via Skip (label
  // ""), and a purely-visual mark with no tag must not bump the badge.
  // Pins, crop, attention pulls, and strong areas are always labelled,
  // so they count as-is.
  get taggedAnnotationCount() {
    return (
      this.notes.length +
      (this.crop ? 1 : 0) +
      this.eyePaths.filter((p) => (p.points?.length ?? 0) > 0 && p.label)
        .length +
      this.attentionPulls.length +
      this.strongAreas.length +
      this.directionArrows.filter((a) => a.label).length +
      this.relationshipArrows.filter((a) => a.label).length
    );
  }

  get selectedAttentionPull() {
    if (!this.selectedAttentionPullId) {
      return null;
    }
    return (
      this.attentionPulls.find(
        (p) => p.id === this.selectedAttentionPullId
      ) ?? null
    );
  }

  get attentionPullsAtMax() {
    return this.attentionPulls.length >= MAX_ATTENTION_PULL_COUNT;
  }

  get selectedStrongArea() {
    if (!this.selectedStrongAreaId) {
      return null;
    }
    return (
      this.strongAreas.find((p) => p.id === this.selectedStrongAreaId) ?? null
    );
  }

  get strongAreasAtMax() {
    return this.strongAreas.length >= MAX_STRONG_AREA_COUNT;
  }

  get selectedDirectionArrow() {
    if (!this.selectedDirectionArrowId) {
      return null;
    }
    return (
      this.directionArrows.find(
        (a) => a.id === this.selectedDirectionArrowId
      ) ?? null
    );
  }

  get directionArrowsAtMax() {
    return this.directionArrows.length >= MAX_DIRECTION_ARROW_COUNT;
  }

  get selectedRelationshipArrow() {
    if (!this.selectedRelationshipArrowId) {
      return null;
    }
    return (
      this.relationshipArrows.find(
        (a) => a.id === this.selectedRelationshipArrowId
      ) ?? null
    );
  }

  get relationshipArrowsAtMax() {
    return this.relationshipArrows.length >= MAX_RELATIONSHIP_ARROW_COUNT;
  }

  // True when at least one eye path with at least one valid point
  // exists. With multi-path support there may be several; the bool
  // here is just "any?". `eyePathCount` is the number of paths;
  // `eyePathPointCount` is the point count of the path that's
  // currently the focus (selected or actively being constructed)
  // — used by the toolbar's per-path UI.
  get hasEyePath() {
    return this.eyePaths.some((p) => (p.points?.length ?? 0) > 0);
  }

  get eyePathCount() {
    return this.eyePaths.filter((p) => (p.points?.length ?? 0) > 0).length;
  }

  // Path currently receiving new points during this eye_path mode
  // session (set on first click that creates a new path; cleared
  // when the user leaves eye_path mode).
  get activeEyePath() {
    if (!this._activeEyePathId) {
      return null;
    }
    return this.eyePaths.find((p) => p.id === this._activeEyePathId) ?? null;
  }

  get selectedEyePath() {
    if (!this.selectedEyePathId) {
      return null;
    }
    return (
      this.eyePaths.find((p) => p.id === this.selectedEyePathId) ?? null
    );
  }

  // The path the toolbar/popover should reference: prefer the
  // actively-constructed path during a session, else fall back to
  // the selected path. Null if neither.
  get focusedEyePath() {
    return this.activeEyePath ?? this.selectedEyePath;
  }

  get eyePathPointCount() {
    return this.focusedEyePath?.points?.length ?? 0;
  }

  get eyePathsAtMax() {
    return this.eyePathCount >= MAX_EYE_PATH_COUNT;
  }

  get hasMultipleEyePaths() {
    return this.eyePathCount > 1;
  }

  // Pin moves are suppressed while the note popover is open — the
  // popover is anchored to the pin's last-known coords, so allowing
  // a drag mid-popover would leave the popover floating in the wrong
  // place. The user dismisses the popover (Add note / Skip / Escape)
  // and can then click-and-drag the still-selected pin freely.
  get pinMoveEnabled() {
    return !this.pendingPin;
  }

  // Attention-pull move/resize is suppressed while its note popover
  // is open — same rationale as pinMoveEnabled.
  get attentionPullEditEnabled() {
    return !this.pendingAttentionPullPopover;
  }

  // Strong-area move/resize is suppressed while its note popover is
  // open — twin of attentionPullEditEnabled.
  get strongAreaEditEnabled() {
    return !this.pendingStrongAreaPopover;
  }

  // First ~60 chars of a pin's note for the accessible list. The
  // textarea remains canonical — this is a screen-reader / keyboard
  // mirror that may drift if the critic edits the textarea later.
  snippetFor = (text) => {
    if (!text) {
      return "";
    }
    const trimmed = String(text).trim();
    return trimmed.length > 60 ? `${trimmed.slice(0, 60)}…` : trimmed;
  };

  // Fired by the Konva stage on pin dragend. Updates the pin's coords
  // without changing identity (number / noteText). The stage updates
  // its own closure-cached pin coords BEFORE invoking this callback,
  // so the next sync sees identical values and skips a redundant
  // re-render (samePins → true).
  @action
  movePin(number, xPct, yPct) {
    if (number == null) {
      return;
    }
    this.notes = this.notes.map((p) =>
      p.number === number ? { ...p, xPct, yPct } : p
    );
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] move-pin", {
        topicId: this.topic?.id,
        number,
        xPct,
        yPct,
      });
    }
  }

  // Direct pin removal by number, used from the accessible list so a
  // keyboard user can remove a specific pin without first selecting it.
  // Behaves like selecting-then-removing — textarea text is preserved.
  @action
  removePinByNumber(number) {
    if (number == null) {
      return;
    }
    this.notes = this.notes.filter((p) => p.number !== number);
    if (this.selectedPinNumber === number) {
      this.selectedPinNumber = null;
    }
    // If the removed pin is the one whose note popover is open,
    // close the popover. The textarea hasn't been touched yet for
    // this pin (we defer the marker until confirm/skip), so removing
    // here cleanly cancels both the pin and any draft note.
    if (this.pendingPin && this.pendingPin.number === number) {
      this.pendingPin = null;
      this.pendingPinNoteText = "";
    }
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] remove-pin-by-number", {
        topicId: this.topic?.id,
        removedNumber: number,
        remainingNumbers: this.notes.map((p) => p.number),
      });
    }
  }

  // Async path — used whenever visual annotations OR a processing
  // example are present. Runs the visual-notes export/upload pipeline
  // when there are annotations (the canvas-baked JPEG), then assembles
  // the final reply body in the canonical order:
  //
  //   visual notes block  → processing example block → critique text
  //
  // Throws errors tagged with a `stage` field so the calling action
  // can show a stage-specific friendly message. The processing
  // example upload happens earlier (on file pick), so this path no
  // longer needs to re-upload — it just reads `this.processingExample`.
  //
  // `skipVisualNotes: true` short-circuits the canvas pipeline so the
  // "Post / Continue without visual notes" fallback button can reuse
  // this same path without re-trying the failed pipeline. A
  // processing example, if present, is still included in the body.
  async _prepareReplyText({ skipVisualNotes = false } = {}) {
    // Snapshot the active image's edits into the per-image maps so we
    // compose the post body from a consistent picture across all images
    // (including the one the critic is currently looking at) — both
    // annotations and notes text.
    this._annotationsByImageIndex.set(
      this._selectedImageIndex,
      this._snapshotCurrentAnnotations()
    );
    this._snapshotActiveImageNotes();

    const annotatedImages = skipVisualNotes
      ? []
      : this._gatherAnnotatedImagesInSubmissionOrder();
    const hasExample = this.hasProcessingExample;

    // Flatten + upload each annotated image, in submission order, so
    // the post body and the structured payload both come out in a
    // stable order regardless of which image the critic edited
    // first. Each iteration updates statusMessage so the modal's
    // progress banner reflects how many images are still to go.
    const visualBlocks = [];
    for (let i = 0; i < annotatedImages.length; i++) {
      const entry = annotatedImages[i];
      this.statusMessage = this._preparingStatusMessage(
        i + 1,
        annotatedImages.length
      );
      const block = await this._flattenAndUploadImage(entry);
      visualBlocks.push(block);
    }

    const exampleBlock = hasExample
      ? this._composeProcessingExampleBlock()
      : "";

    // Body composition — fully explicit, no prose-position inference:
    //   1. overall critique text (the work-as-a-whole response)
    //   2. per-image sections in submission order — heading, that
    //      image's notes text, then its annotated image (when present)
    //   3. processing example
    // An image section renders only when the image has notes text OR an
    // annotated image; empty sections collapse. The image's notes stay
    // attached to that image — text is never moved between contexts.
    const imageSections = this._composeImageSections(visualBlocks);

    // The visual-notes / processing-example headings name the selected
    // image version, so the `_textOnlyRaw` revision prefix would be
    // redundant when any headed block is present. Strip to the bare
    // overall text in that case; otherwise apply the revision prefix.
    const overallText =
      imageSections.length > 0 || exampleBlock
        ? this.overallCritiqueText.trim()
        : this._textOnlyRaw();

    const parts = [];
    if (overallText) {
      parts.push(overallText);
    }
    // Voice note sits with the overall critique, ahead of the per-image
    // sections — it is the critic talking about the work as a whole.
    if (this.hasVoiceNote) {
      parts.push(this._composeVoiceNoteBlock());
    }
    for (const section of imageSections) {
      parts.push(section);
    }
    if (exampleBlock) {
      parts.push(exampleBlock);
    }
    const raw = parts.filter((p) => p && p.length > 0).join("\n\n");

    // Caller uses visualBlocks to build the structured npn_visual_notes
    // payload for the post custom field — see buildVisualAnnotationPayload
    // in the schema module.
    return { raw, visualBlocks };
  }

  // Compose the per-image markdown sections in submission order. An
  // image gets a section when it has an annotated image (a flattened
  // visualBlock) OR non-empty notes text. Each section is heading →
  // notes text → annotated image (whichever parts exist). Assumes
  // active annotations + notes are already snapshotted into the maps.
  _composeImageSections(visualBlocks) {
    const blockByIndex = new Map(visualBlocks.map((b) => [b.index, b]));
    const indices = new Set(visualBlocks.map((b) => b.index));
    const count = Math.max(this.submissionImages.length, 1);
    for (let i = 0; i < count; i++) {
      if (this._imageNotesForIndex(i).trim().length > 0) {
        indices.add(i);
      }
    }
    const ordered = [...indices].sort((a, b) => a - b);
    // Each ordered index has either an annotated image or notes text, so it
    // yields a non-empty section — the count tells the heading whether to
    // label blocks by image ("Visual Notes for Image N") or use the plain
    // single-image "Visual Notes".
    const multiImage = ordered.length > 1;
    const sections = [];
    for (const idx of ordered) {
      const markdown = this._composeVisualNotesBlockForImage(
        idx,
        blockByIndex.get(idx) ?? null,
        this._imageNotesForIndex(idx).trim(),
        multiImage
      );
      if (markdown) {
        sections.push(markdown);
      }
    }
    return sections;
  }

  // Walk image indices in submission order (0..N-1, plus index 0 for
  // the legacy single-image case). Returns entries for each index
  // whose snapshot has any annotations. Order is the order the
  // images appear in the picker pills.
  _gatherAnnotatedImagesInSubmissionOrder() {
    const out = [];
    const count = Math.max(this.submissionImages.length, 1);
    for (let i = 0; i < count; i++) {
      const snap = this._annotationsByImageIndex.get(i);
      if (snapshotHasAnnotations(snap)) {
        out.push({ index: i, snapshot: snap });
      }
    }
    return out;
  }

  // Flatten one image's annotations into a JPEG, upload it, and
  // return the upload reference + source metadata. Shared by the
  // post-output composer above and (potentially) the preview path.
  async _flattenAndUploadImage(entry) {
    const sourceUrl = this._sourceUrlForImageIndex(entry.index);
    if (!sourceUrl) {
      throw this._wrapVisualNotesError(
        "load",
        new Error(`no image url for index ${entry.index}`)
      );
    }
    let image;
    try {
      image = await loadImageForExport(sourceUrl);
    } catch (e) {
      throw this._wrapVisualNotesError("load", e);
    }

    // Apply any rotate/flip transform the critic made to this image
    // BEFORE drawing annotations. Annotations are stored in post-
    // transform coordinate space, so the bitmap they're drawn over
    // must also be in that space for them to line up. The transform
    // is rebaked from the original here (not reused from the in-
    // editor data URL) so the export pipeline stays self-contained.
    const transform = this._imageTransformForIndex(entry.index);
    if (transform) {
      try {
        image = await applyTransformToImage(image, transform);
      } catch (e) {
        throw this._wrapVisualNotesError("load", e);
      }
    }

    let canvas;
    let blob;
    try {
      canvas = buildVisualNotesCanvas({
        image,
        pins: entry.snapshot.notes,
        crop: entry.snapshot.crop,
        eyePaths: entry.snapshot.eyePaths,
        attentionPulls: entry.snapshot.attentionPulls,
        strongAreas: entry.snapshot.strongAreas,
        directionArrows: entry.snapshot.directionArrows,
        relationshipArrows: entry.snapshot.relationshipArrows,
      });
      blob = await exportCanvasToBlob(canvas);
    } catch (e) {
      throw this._wrapVisualNotesError("export", e);
    }

    // Diagnostic snapshot per image — same magic-byte sniff that
    // the single-image path used, so the failure-report shape stays
    // consistent. Captured for the LAST flatten (most useful one
    // when the upload fails); the per-image upload status overwrites
    // it as we go.
    let magic = null;
    try {
      if (blob && blob.size >= 8) {
        const head = new Uint8Array(await blob.slice(0, 8).arrayBuffer());
        magic = Array.from(head)
          .map((b) => b.toString(16).padStart(2, "0"))
          .join(" ");
      }
    } catch {
      // ignore — diagnostic only
    }
    this._lastExportDiagnostic = {
      imageIndex: entry.index,
      canvasWidth: canvas?.width ?? null,
      canvasHeight: canvas?.height ?? null,
      blobSize: blob?.size ?? null,
      blobType: blob?.type ?? null,
      blobMagicBytes: magic,
      filename: this._visualNotesFilenameForImageIndex(entry.index),
      imageNaturalWidth: image?.naturalWidth ?? null,
      imageNaturalHeight: image?.naturalHeight ?? null,
      imageSrc: sourceUrl ?? null,
    };

    let upload;
    try {
      upload = await uploadVisualNotesBlob(
        blob,
        this._visualNotesFilenameForImageIndex(entry.index)
      );
      this._lastUploadDiagnostic = {
        imageIndex: entry.index,
        uploadId: upload?.id ?? null,
        shortUrl: upload?.short_url ?? null,
        width: upload?.width ?? null,
        height: upload?.height ?? null,
      };
    } catch (e) {
      this._lastUploadDiagnostic = {
        imageIndex: entry.index,
        status: e?.jqXHR?.status ?? null,
        statusText: e?.jqXHR?.statusText ?? null,
        serverErrors:
          (Array.isArray(e?.jqXHR?.responseJSON?.errors)
            ? e.jqXHR.responseJSON.errors
            : null) ??
          (typeof e?.jqXHR?.responseJSON?.error === "string"
            ? [e.jqXHR.responseJSON.error]
            : null),
      };
      throw this._wrapVisualNotesError("upload", e);
    }

    return {
      index: entry.index,
      snapshot: entry.snapshot,
      sourceUrl,
      sourceUploadId: this._sourceUploadIdForImageIndex(entry.index),
      sourceLabel: this._sourceLabelForImageIndex(entry.index),
      upload,
    };
  }

  // Image 0 routes through the existing version selector so the
  // critic's choice of original-vs-revision still wins. Images 1+
  // pull straight from the submission_images metadata — they don't
  // have a revision chain today.
  //
  // Important: returns the UN-TRANSFORMED source URL. Callers that
  // need the rotated/flipped bitmap apply `applyTransformToImage`
  // explicitly (the flatten + preview pipelines do). Returning
  // `effectiveImageUrl` here would double-transform: the rebake
  // step would run on top of an already-rebaked data URL, undoing
  // or compounding the user's transform.
  _sourceUrlForImageIndex(index) {
    if (index === 0) {
      const version = this.selectedVersion;
      if (version?.url) {
        return getURLWithCDN(version.url);
      }
      return this._legacyImageUrl;
    }
    const img = this.submissionImages.find((i) => i.index === index);
    return img?.url ? getURLWithCDN(img.url) : null;
  }

  _sourceUploadIdForImageIndex(index) {
    if (index === 0) {
      return this.selectedVersion?.upload_id ?? null;
    }
    const img = this.submissionImages.find((i) => i.index === index);
    return img?.upload_id ?? null;
  }

  _sourceLabelForImageIndex(index) {
    if (index === 0) {
      return this.selectedVersion?.label ?? null;
    }
    const img = this.submissionImages.find((i) => i.index === index);
    return img?.label ?? null;
  }

  _visualNotesFilenameForImageIndex(index) {
    const topicId = this.topic?.id ?? "unknown";
    if (index === 0) {
      const key = this.selectedVersionKey ?? "original";
      return `npn-visual-notes-topic-${topicId}-${key}.jpg`;
    }
    return `npn-visual-notes-topic-${topicId}-image-${index + 1}.jpg`;
  }

  _preparingStatusMessage(current, total) {
    if (total <= 1) {
      return i18n("npn_critique_reply.modal.preparing_visual_notes");
    }
    return i18n("npn_critique_reply.modal.preparing_visual_notes_n", {
      current,
      total,
    });
  }

  // Per-image visual-notes markdown section. Uses the source label
  // (e.g. "Revision 2" for image 0 or "Image 3" for a secondary
  // submission image) when available, otherwise the legacy
  // "original" heading. The cooked-post inline image markdown doesn't
  // change shape — Discourse resolves `short_url` the same way.
  //
  // Order within the section: heading → this image's notes text → the
  // annotated image. `block` is the flattened/uploaded visual-notes
  // image for this index (null when the image has notes but no
  // annotations — then the section is heading + notes only).
  // `notesText` is this image's commentary, taken verbatim from its
  // Image Notes context (never reflowed or split). Returns "" when the
  // section would be heading-only (no notes, no image) so the caller
  // can drop it.
  _composeVisualNotesBlockForImage(index, block, notesText, multiImage) {
    const sourceLabel =
      block?.sourceLabel ?? this._sourceLabelForImageIndex(index);
    const heading = this._visualNotesHeadingForIndex(
      index,
      sourceLabel,
      multiImage
    );
    const parts = [heading];
    if (notesText) {
      parts.push(notesText);
    }
    if (block) {
      const altText = i18n("npn_critique_reply.modal.visual_notes_alt");
      const shortUrl = block.upload?.short_url ?? block.upload?.url ?? "";
      parts.push(`![${altText}](${shortUrl})`);
    }
    if (parts.length === 1) {
      // Heading only — nothing worth rendering.
      return "";
    }
    return parts.join("\n\n");
  }

  // Bridge between the per-image `visualBlocks` returned by
  // _prepareReplyText and the schema-level buildVisualAnnotationPayload
  // call. Hides the "primary image is special" logic from the caller:
  // image_index 0 (if present) flows into the legacy top-level args,
  // everything else goes into `additionalImages`. Returns null when
  // there's nothing to send (no annotated images at all).
  _buildVisualNotesPayload(visualBlocks) {
    if (!Array.isArray(visualBlocks) || visualBlocks.length === 0) {
      return null;
    }
    const primary = visualBlocks.find((b) => b.index === 0) ?? null;
    const additional = visualBlocks
      .filter((b) => b.index > 0)
      .map((b) => ({
        index: b.index,
        sourceUrl: b.sourceUrl,
        sourceUploadId: b.sourceUploadId,
        sourceLabel: b.sourceLabel,
        visualUpload: b.upload,
        notesText: this._imageNotesForIndex(b.index),
        pins: b.snapshot?.notes ?? [],
        crop: b.snapshot?.crop ?? null,
        eyePaths: b.snapshot?.eyePaths ?? [],
        attentionPulls: b.snapshot?.attentionPulls ?? [],
        strongAreas: b.snapshot?.strongAreas ?? [],
        directionArrows: b.snapshot?.directionArrows ?? [],
        relationshipArrows: b.snapshot?.relationshipArrows ?? [],
        imageTransform: this._imageTransformForIndex(b.index),
      }));

    // Persist notes for images that carry commentary but NO annotations
    // (so it round-trips on edit). Such images aren't in visualBlocks,
    // so add them here with empty annotation arrays + a null upload —
    // the schema records the source + notes; the cooked body renders
    // heading + notes with no image.
    const representedIndices = new Set(visualBlocks.map((b) => b.index));
    const imageCount = Math.max(this.submissionImages.length, 1);
    for (let i = 0; i < imageCount; i++) {
      if (representedIndices.has(i)) {
        continue;
      }
      if (this._imageNotesForIndex(i).trim().length === 0) {
        continue;
      }
      additional.push({
        index: i,
        selectedVersion: i === 0 ? this.selectedVersion : null,
        sourceUrl: this._sourceUrlForImageIndex(i),
        sourceUploadId: this._sourceUploadIdForImageIndex(i),
        sourceLabel: this._sourceLabelForImageIndex(i),
        visualUpload: null,
        notesText: this._imageNotesForIndex(i),
        pins: [],
        crop: null,
        eyePaths: [],
        attentionPulls: [],
        strongAreas: [],
        directionArrows: [],
        relationshipArrows: [],
        imageTransform: this._imageTransformForIndex(i),
      });
    }

    // When the only annotated images are non-primary, fall back to
    // passing the FIRST entry as the "primary" so the legacy `source`
    // field is non-empty. Notes-only entries are appended AFTER the
    // annotated ones, so this shift() always picks an annotated image.
    const head = primary ?? additional.shift();
    if (!head) {
      return null;
    }
    return buildVisualAnnotationPayload({
      topic: this.topic,
      selectedVersion:
        head.index === 0
          ? this.selectedVersion
          : {
              key: `image_${head.index}`,
              kind: "submission_image",
              label: head.sourceLabel ?? null,
              upload_id: head.sourceUploadId ?? null,
              url: head.sourceUrl ?? null,
            },
      visualUpload: head.upload ?? head.visualUpload,
      pins: head.snapshot?.notes ?? head.pins ?? [],
      crop: head.snapshot?.crop ?? head.crop ?? null,
      eyePaths: head.snapshot?.eyePaths ?? head.eyePaths ?? [],
      attentionPulls:
        head.snapshot?.attentionPulls ?? head.attentionPulls ?? [],
      strongAreas: head.snapshot?.strongAreas ?? head.strongAreas ?? [],
      directionArrows:
        head.snapshot?.directionArrows ?? head.directionArrows ?? [],
      relationshipArrows:
        head.snapshot?.relationshipArrows ?? head.relationshipArrows ?? [],
      imageTransform: this._imageTransformForIndex(head.index),
      // v2 separated text. Overall critique rides at the top level; the
      // head image's notes ride as headNotesText; each additional image
      // carries its own notesText. Edit-restore reads these back so the
      // contexts stay separate instead of re-parsing the posted body.
      overallCritiqueText: this.overallCritiqueText,
      headNotesText: this._imageNotesForIndex(head.index),
      // Tells the schema the head's REAL image index. When image 0 has
      // no annotations but image 1 does, image 1 gets promoted to head
      // and headImageIndex lets the schema tag annotations + source
      // entries with index 1 instead of collapsing onto 0 — which is
      // what edit-restore reads to bucket annotations back per image.
      headImageIndex: head.index,
      additionalImages: additional,
    });
  }

  // Markdown H2 heading above one image's flattened visual-notes block.
  // Single-image critiques read "Visual Notes"; multi-image critiques name
  // each block by its image ("Visual Notes for Image 1", "…Image 2", …).
  // `multiImage` (whether the post carries more than one image section) is
  // what distinguishes the two — a lone image shouldn't be labelled by
  // number. The primary image (index 0) can be a specific revision; keep
  // that in the heading so the critic knows which version they marked up.
  _visualNotesHeadingForIndex(index, sourceLabel, multiImage) {
    return `## ${this._visualNotesHeadingText(index, sourceLabel, multiImage)}`;
  }

  // Plain heading text (no markdown) shared by the posted body's H2 and the
  // in-modal Preview so both surfaces read the same.
  _visualNotesHeadingText(index, sourceLabel, multiImage) {
    if (index === 0) {
      const v = this.selectedVersion;
      if (v?.kind === "revision" && v.label) {
        return i18n(
          "npn_critique_reply.modal.visual_notes_heading_revision",
          { label: v.label }
        );
      }
    }
    if (multiImage) {
      // The primary image's sourceLabel is a VERSION label ("Original"),
      // not an image label, so number it by position; secondary images
      // carry their own "Image N" picker label.
      const imageLabel =
        index > 0 && sourceLabel ? sourceLabel : `Image ${index + 1}`;
      return i18n("npn_critique_reply.modal.visual_notes_heading_labeled", {
        label: imageLabel,
      });
    }
    return i18n("npn_critique_reply.modal.visual_notes_heading_original");
  }

  // Just the heading + image-markdown lines for the visual-notes
  // block. The full reply body is assembled by `_prepareReplyText`,
  // which interleaves this with the processing-example block (if
  // any) and the critique text.
  _composeVisualNotesBlock(upload) {
    const heading = this._visualNotesHeading();
    const altText = i18n("npn_critique_reply.modal.visual_notes_alt");
    const shortUrl = upload?.short_url ?? upload?.url ?? "";
    return `${heading}\n\n![${altText}](${shortUrl})`;
  }

  _visualNotesHeading() {
    const v = this.selectedVersion;
    if (v?.kind === "revision" && v.label) {
      return i18n("npn_critique_reply.modal.visual_notes_heading_revision", {
        label: v.label,
      });
    }
    return i18n("npn_critique_reply.modal.visual_notes_heading_original");
  }

  _visualNotesFilename() {
    const topicId = this.topic?.id ?? "unknown";
    const key = this.selectedVersionKey ?? "original";
    return `npn-visual-notes-topic-${topicId}-${key}.jpg`;
  }

  _wrapVisualNotesError(stage, cause) {
    const err = new Error(`visual_notes:${stage}`);
    err.stage = stage;
    err.cause = cause;
    return err;
  }

  _visualNotesErrorMessage(stage, cause = null) {
    const base =
      {
        load: i18n("npn_critique_reply.modal.visual_notes_load_failed"),
        export: i18n("npn_critique_reply.modal.visual_notes_export_failed"),
        upload: i18n("npn_critique_reply.modal.visual_notes_upload_failed"),
      }[stage] ?? i18n("npn_critique_reply.modal.visual_notes_generic_failure");

    // When the server returned a specific reason (size / type / rate
    // limit / per-user policy), surface it. Without this the user gets
    // a generic "please try again" which obscures actionable causes —
    // e.g. "Sorry, the maximum filesize for uploads is 4 MB" or
    // "You have reached the maximum number of new posts in this hour".
    const detail = this._extractCauseMessage(cause);
    return detail ? `${base} ${detail}` : base;
  }

  _extractCauseMessage(cause) {
    if (!cause) {
      return null;
    }
    const json = cause?.jqXHR?.responseJSON ?? cause?.responseJSON;
    if (Array.isArray(json?.errors) && json.errors.length > 0) {
      return json.errors.join(". ");
    }
    if (typeof json?.error === "string") {
      return json.error;
    }
    if (typeof cause?.message === "string" && cause.message.length > 0) {
      return cause.message;
    }
    return null;
  }

  // ---- Processing Example ---------------------------------------------

  // Feature gate. Three layers:
  //
  //   1. Master plugin setting (npn_critique_reply_enabled)
  //   2. Feature-specific site setting
  //      (npn_critique_reply_processing_examples_enabled)
  //   3. Per-topic opt-out (npn_processing_examples_allowed): missing
  //      → allowed; only an explicit-false closes the section.
  //
  // Also requires an image — without a reference image there's
  // nothing meaningful to download or process.
  get processingExampleAvailable() {
    if (!this.siteSettings.npn_critique_reply_enabled) {
      return false;
    }
    if (!this.siteSettings.npn_critique_reply_processing_examples_enabled) {
      return false;
    }
    if (!this.hasImage) {
      return false;
    }
    return this.processingExampleAllowedByTopic;
  }

  // Topic-level opt-out. Missing/null → true (backward compat with
  // topics created before the submissions plugin grew the field).
  // Explicit false → disabled.
  get processingExampleAllowedByTopic() {
    const allowed = this.metadata?.processing_examples_allowed;
    return allowed !== false;
  }

  get hasProcessingExample() {
    return !!this.processingExample;
  }

  // Resolved direct-download URL for the currently-selected reference
  // image. Anchor with the `download` attribute points here; cross-
  // origin downloads (Bunny CDN) may fall back to "open in new tab",
  // which is the documented acceptable degradation per spec.
  get processingExampleSourceUrl() {
    return this.effectiveImageUrl ?? null;
  }

  get processingExampleSourceDownloadFilename() {
    return processingExampleSourceFilename(
      this.topic?.id,
      this.selectedVersionKey,
      this.processingExampleSourceUrl
    );
  }

  // Compose the processing-example block (heading + image markdown)
  // for inclusion in the final reply body. Empty string when there's
  // no example, so callers can concatenate unconditionally.
  _composeProcessingExampleBlock() {
    return composeProcessingExampleRaw({
      selectedVersion: this.selectedVersion,
      processingExample: this.processingExample,
    });
  }

  @action
  toggleMobileVisualTools() {
    this.mobileVisualToolsOpen = !this.mobileVisualToolsOpen;
  }

  @action
  toggleMobileProcessingExample() {
    this.mobileProcessingExampleOpen = !this.mobileProcessingExampleOpen;
  }

  // Receives the image-reference component's zoom availability + bound
  // trigger (see `_imageZoomAvailable`). Called on the image's mount, on
  // every image swap, and on teardown.
  @action
  onImageZoomStateChange(canZoom, openFn) {
    this._imageZoomAvailable = !!canZoom;
    this._imageZoomOpen = typeof openFn === "function" ? openFn : null;
  }

  @action
  openImageZoom() {
    this._imageZoomOpen?.();
  }

  @action
  toggleVisualFocusMode() {
    this.visualFocusMode = !this.visualFocusMode;
    // Larger Image collapses to a single (image) column where the notes
    // panel's write-column slot doesn't exist — close it so it can't
    // cover the image. (Its trigger lives in the now-hidden write column,
    // so it can't be reopened until you return to the two-pane view.)
    if (this.visualFocusMode && this.photographersNotesOpen) {
      this.closePhotographersNotes();
    }
    // Entering focus mode clears the fit-to-tools inline cap (focus has
    // its own CSS cap); exiting re-applies it. The layout change also
    // re-fires the pane observer, but do it explicitly so it's immediate.
    requestAnimationFrame(() => {
      if (!this._destroyed) {
        this._fitReferenceImageToTools();
      }
    });
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] visual-focus-mode", {
        topicId: this.topic?.id,
        active: this.visualFocusMode,
      });
    }
  }

  // Intercepts X / Escape / click-outside via DModal's `@beforeClose`
  // hook. Returning `false` cancels the close entirely (no exit
  // animation, no closeModal call) — that's how we keep the workspace
  // open after clicking X while Visual Focus Mode is on.
  //
  // First close attempt while focus mode is on → exits focus mode,
  // returns `false` (modal stays open). Subsequent attempts (now in
  // normal mode) → returns `true` and DModal proceeds with its
  // normal close. Toggling focus off preserves every piece of state
  // (text, annotations, version, processing example, draft).
  //
  // Wrapping `@closeModal` directly doesn't work — DModal runs its
  // exit animation BEFORE invoking the wrapped handler, so the modal
  // is already half-closed by the time we'd get to ignore the call.
  @action
  async beforeClose({ initiatedBy } = {}) {
    // Escape comes here first, even with something on top of the workspace.
    // A photograph's large view (the topic's own too) or a message goes
    // before the workspace does.
    if (window.pswp) {
      window.pswp.close();
      return false;
    }
    if (this.dialog.show && !this._asking) {
      this.dialog.cancel();
      return false;
    }
    // Photographer's Notes panel is the topmost layer — X / Escape /
    // click-outside closes it first, leaving the workspace open. (DModal
    // listens for Escape in the capture phase on documentElement, so an
    // in-panel keydown handler can't beat it; routing through beforeClose
    // is the reliable interception, same pattern as visual-focus below.)
    if (this.photographersNotesOpen) {
      this.closePhotographersNotes();
      return false;
    }
    // Preview is a full-view overlay ON TOP of the editing workspace, so
    // X / Escape / click-outside should step BACK to the critique (same as
    // the "Back to Edit" button), not tear the whole workspace down.
    // Checked before visual-focus so Escape in Preview always exits Preview
    // first, even if focus mode was left on underneath.
    if (this.previewMode) {
      this.exitPreview();
      return false;
    }
    if (this.visualFocusMode) {
      this.visualFocusMode = false;
      if (this.siteSettings.npn_critique_reply_debug_enabled) {
        // eslint-disable-next-line no-console
        console.info(
          "[npn-critique-reply] close intercepted; exited visual-focus-mode",
          { topicId: this.topic?.id }
        );
      }
      return false;
    }
    const canClose = await this.confirmLeave();
    if (!canClose && initiatedBy === CLOSE_INITIATED_BY_SWIPE_DOWN) {
      this._undoSwipe();
    }
    return canClose;
  }

  // DModal leaves a swiped-down modal where the finger let go of it.
  _undoSwipe() {
    document
      .querySelectorAll(
        ".npn-critique-reply-modal .d-modal__container, .d-modal__backdrop"
      )
      .forEach((element) =>
        element.getAnimations().forEach((animation) => animation.cancel())
      );
  }

  // ---- Leaving with unsaved work ---------------------------------------
  //
  // Every way out goes through `confirmLeave`: the X, Escape and a click
  // outside (`beforeClose`), Cancel, Minimize, a route change (Back or a
  // link), and another modal taking the workspace's place.

  // What the critique holds, without what is merely on screen.
  _workSnapshot(payload = this._buildDraftPayload()) {
    return JSON.stringify(withoutView(payload));
  }

  _rememberSavedWork() {
    if (!this._destroyed) {
      this._savedWork = this._workSnapshot();
    }
  }

  // Runs a restore that arrives late from the server, without it counting
  // as a change made by the critic.
  _restoreSavedWork(restore) {
    const changed = this._changedSinceSave;
    restore();
    if (!changed) {
      this._rememberSavedWork();
    }
  }

  get _changedSinceSave() {
    return this._savedWork !== null && this._workSnapshot() !== this._savedWork;
  }

  // Whether closing now throws something away: a take or a photograph that
  // isn't attached yet, or work that is neither in the post nor in the server
  // draft.
  get wouldLoseWork() {
    if (this._leaving) {
      return false;
    }
    if (this._voiceBusy || this.keptExample || this._uploads.isUploading) {
      return true;
    }
    if (this.draftsEnabled && !this.hasMeaningfulDraftContent) {
      return false;
    }
    return (
      (!this.draftsEnabled && this.processingExampleUploading) ||
      this._changedSinceSave
    );
  }

  // Resolves true when the workspace may close. A new critique saves its
  // draft first. Asks if closing would still lose work, with Discourse's own
  // words for discarding an edit.
  async confirmLeave() {
    if (this._leaveCheck || this._asking) {
      return false;
    }
    this._leaveCheck = true;
    try {
      if (this.wouldLoseWork || this._unsettled) {
        // The answer to the save also tells whether the critique is posted.
        await this._saveDraftBeforeLeaving();
      } else if (!this._leaving) {
        // Nothing to lose, but the draft also keeps what was on screen. If that
        // hasn't changed either, nothing is sent (see DraftAutosaver).
        this._flushDraftBestEffort();
      }
      if (this._destroyed) {
        return false;
      }
      if (this.wouldLoseWork) {
        const draftFailed =
          this.draftsEnabled && !this._voiceBusy && !this._uploads.isUploading;
        const discard = await this._ask({
          message: i18n("post.cancel_composer.confirm_edit"),
          confirmButtonLabel: "post.cancel_composer.discard_edit",
        });
        if (this._destroyed) {
          return false;
        }
        if (!discard) {
          if (draftFailed) {
            this._bringMessageIntoView();
            this.errorMessage = i18n(
              "npn_critique_reply.modal.minimize.save_failed"
            );
          }
          return false;
        }
      }
      return true;
    } finally {
      this._leaveCheck = false;
    }
  }

  // Gives up after a while: a connection that hangs must not hold the
  // workspace open without a word.
  async _saveDraftBeforeLeaving() {
    if (!this.draftsEnabled) {
      return;
    }
    let timer;
    await Promise.race([
      this._saveDraft(),
      new Promise((resolve) => (timer = setTimeout(resolve, LEAVE_SAVE_MS))),
    ]);
    clearTimeout(timer);
  }

  // Words written before the saved draft arrived can only be saved with it.
  async _saveDraft() {
    this._awaitingSave = true;
    try {
      await this._workSettled;
      await this._autosaver?.flush();
    } finally {
      this._awaitingSave = false;
    }
  }

  // Asks on top of the workspace, and resolves true for the red button.
  // There is one dialog for the whole site, and another message can take it
  // over. The question then never gets its answer, so that counts as a no.
  async _ask(options) {
    if (this._asking) {
      return false;
    }
    let replaced;
    this._asking = true;
    window.addEventListener("keydown", this._onQuestionKeydown, true);
    try {
      return await new Promise((resolve) => {
        this.dialog
          .deleteConfirm({ ...options, class: QUESTION_CLASS })
          .then(resolve);
        replaced = () => {
          if (this.dialog.show && this.dialog.class !== QUESTION_CLASS) {
            resolve(false);
          }
        };
        addObserver(this.dialog, "class", replaced);
      });
    } finally {
      removeObserver(this.dialog, "class", replaced);
      window.removeEventListener("keydown", this._onQuestionKeydown, true);
      this._asking = false;
    }
  }

  // DModal cancels every key pressed outside it, so the question on top
  // could not be answered from the keyboard. Keep the keys from it.
  _onQuestionKeydown = (event) => {
    event.stopPropagation();
    if (event.key === "Escape") {
      this.dialog.cancel();
    }
  };

  // Core closes the workspace after any completed route change, so ask
  // before the change happens.
  async _onRouteWillChange(transition) {
    if (transition.isAborted || this._leaving) {
      return;
    }
    // The router starts the change inside the browser's own history event.
    const wentBack = window.event?.type === "popstate";
    if (wentBack && this._undoingBack) {
      transition.abort();
      return;
    }
    // Back with the full-size view open closes only the view.
    if (wentBack && window.pswp) {
      transition.abort();
      this._undoBack();
      window.pswp.close();
      return;
    }
    if (!this.wouldLoseWork) {
      this._flushDraftBestEffort();
      return;
    }
    transition.abort();
    if (await this.confirmLeave()) {
      this._leaving = true;
      this.args.closeModal?.();
      transition.retry();
    } else if (wentBack) {
      this._undoBack();
    }
  }

  // The browser has already moved to the other address when the router
  // hears of it. Staying means returning to this page's own history entry,
  // or the next press of Back would skip a page. Forward, and a jump from
  // the browser's history list, arrive here too. A browser that doesn't
  // tell its place in the history is taken to have gone one page back, unless
  // the address is still, or again, this topic's.
  _undoBack() {
    const index = historyIndex();
    let steps;
    if (this._historyIndex === undefined || index === undefined) {
      const address = `${window.location.pathname}/`;
      steps = address.startsWith(`${this.topic?.url}/`) ? 0 : 1;
    } else {
      steps = this._historyIndex - index;
    }
    if (steps === 0) {
      return;
    }
    this._undoingBack = true;
    window.addEventListener("popstate", () => (this._undoingBack = false), {
      once: true,
    });
    window.history.go(steps);
  }

  // Only one modal shows at a time: opening another one (Share, a flag, a
  // second critique) replaces the workspace without asking it, and the
  // docked workspace leaves the topic in reach. So while the workspace is
  // open, this stands in for the modal service's `show`.
  _showOtherModal = async (...args) => {
    if (!(await this.confirmLeave())) {
      return;
    }
    this._stopGuardingModal();
    return this.modal.show(...args);
  };

  _stopGuardingModal() {
    if (this.modal.show === this._showOtherModal) {
      delete this.modal.show;
    }
  }

  _onBeforeUnload = (event) => {
    this._saveAsPageGoes();
    if (this.wouldLoseWork) {
      event.preventDefault();
    }
  };

  // Not when all is saved: another tab may have a newer draft by now.
  // beforeunload leaves the request the most time to get out, but phones
  // skip it, and may close a page that is out of sight without a word.
  _saveAsPageGoes = () => {
    if (!this._leaving && this._changedSinceSave) {
      this._autosaver?.saveAsPageGoes();
    }
  };

  _onVisibilityChange = () => {
    if (document.visibilityState === "hidden") {
      this._saveAsPageGoes();
    }
  };

  // Footer Cancel button. Calls `closeModal` directly (it doesn't
  // route through DModal's `beforeClose` because the button isn't
  // a DModal close trigger). Mirrors the same first-press-exits-
  // focus-mode behaviour as the X so the two close paths behave
  // consistently.
  @action
  async cancelOrExitFocus() {
    if (this.visualFocusMode) {
      this.visualFocusMode = false;
      return;
    }
    if (await this.confirmLeave()) {
      this.args.closeModal?.();
    }
  }

  // Fire-and-forget flush used by the plain close paths. Swallows
  // everything — the autosaver reports failures on the error bus, and a
  // plain close makes no "saved" promise (unlike Minimize, which awaits
  // the flush and only docks on success).
  _flushDraftBestEffort() {
    if (!this._autosaver) {
      return;
    }
    try {
      this._autosaver.flush?.();
    } catch (_e) {
      // ignore — best effort
    }
  }

  // Minimize the workspace: save the draft, hand the session to the
  // dock service, then close. Unlike a plain close, this AWAITS the save
  // and only minimizes on success — the dock must never claim "Draft
  // saved" unless it's true. On failure we keep the workspace open and
  // surface the error so the critic can retry or close manually.
  @action
  async minimize() {
    if (this.isPosting) {
      return;
    }
    // The save below keeps everything but a take, and a photograph that is
    // still on its way.
    if (
      (this._voiceBusy || this._uploads.isUploading || !this.draftsEnabled) &&
      this.wouldLoseWork &&
      !(await this.confirmLeave())
    ) {
      return;
    }
    // Preview is ephemeral; resume always returns to edit mode.
    if (this.previewMode) {
      this.exitPreview();
    }
    // Without server drafts there's nothing for the dock to resume from,
    // so fall back to a normal close.
    if (!this.draftsEnabled) {
      this.args.closeModal?.();
      return;
    }

    this.errorMessage = null;
    // Before the saved draft has arrived, there is nothing to save unless
    // the critic wrote something. Resuming looks for the draft again.
    if (!this.workPending || this.wouldLoseWork) {
      this._minimizing = true;
      const posted = this._posted;
      try {
        await this._saveDraft();
      } catch (_e) {
        // flush() resolves even on failure (status is reported via
        // _onDraftSaveStatus); guard anyway.
      }
      if (this._destroyed || this._leaving) {
        return;
      }
      this._minimizing = false;
      if (this._posted !== posted) {
        // It turned out to be posted, so there is no draft to come back to.
        return;
      }
    }

    if (
      this.draftStatus === DRAFT_STATUS.ERROR ||
      (this.workPending && this.wouldLoseWork)
    ) {
      // Save failed — do NOT minimize (no false "saved"). Surface the
      // error inline; the critic can retry Minimize or close manually.
      this._bringMessageIntoView();
      this.errorMessage = i18n(
        "npn_critique_reply.modal.minimize.save_failed"
      );
      return;
    }

    this.npnCritiqueWorkspace.minimize({
      topic: this.topic,
      status: "saved",
      summary: this._minimizeSummary(),
    });
    this.args.closeModal?.();
  }

  // Small snapshot for the dock label — which image + writing context the
  // critic was on. Durable content stays in the server draft.
  _minimizeSummary() {
    return {
      imageIndex: this._selectedImageIndex,
      imageCount: Math.max(this.submissionImages.length, 1),
      activeContext: this.activeWritingContext,
    };
  }

  // Minimize is only meaningful when there's a server draft to resume
  // from, and only in edit mode (resume always returns to edit, so we
  // don't offer it from the preview footer).
  get canMinimize() {
    return this.draftsEnabled && !this.previewMode;
  }

  // ---- Structured request fields (from the submission row) --------------
  //
  // discourse-npn-submissions exposes the photographer's structured answers
  // on topic_view (npn_feedback_requested, npn_about_this_image, …), sourced
  // live from the submission row. We pin the ask above the editor and build
  // the notes panel from these sections; when no row exists (pre-plugin /
  // imported topics) all are absent and we fall back to the cooked OP body.

  // Read a topic_view serializer attribute robustly across Ember model /
  // plain-object shapes (mirrors the initializer's `topic.get?.(x) ?? x`).
  _topicAttr(name) {
    const t = this.topic;
    if (!t) {
      return undefined;
    }
    return t.get?.(name) ?? t[name];
  }

  // The pinned "Feedback Requested" ask (raw markdown), or null. Present for
  // standard & in-depth submissions (required); reaction style has no
  // feedback_requested — its ask is questions_for_viewers, shown in the
  // notes panel — so reaction submissions simply get no pin.
  get pinnedFeedbackRaw() {
    const raw = this._topicAttr("npn_feedback_requested");
    return (raw ?? "").trim().length > 0 ? raw : null;
  }

  // Ordered structured sections present on the submission row, for the
  // notes panel. The ask (Feedback Requested / Questions for Viewers) leads,
  // then About, in-depth extras, Technical. Empty when there is no
  // submission row → the panel falls back to the cooked OP body.
  get structuredNotesFields() {
    const t = this.topic;
    if (!t) {
      return [];
    }
    // [topic serializer attr suffix, i18n label key]
    const ORDER = [
      ["feedback_requested", "feedback_requested"],
      ["questions_for_viewers", "questions_for_viewers"],
      ["about_this_image", "about_this_image"],
      ["creative_intent", "why_this_image"],
      ["creative_direction", "express_or_explore"],
      ["technical_details", "technical_details"],
      ["feedback_after", "feedback_after"],
    ];
    return ORDER.map(([key, labelKey]) => ({
      key,
      // Resolve the heading here (plain string) rather than with a nested
      // {{i18n (concat …)}} in the template, which Glimmer rejects in an
      // {{#each}} content position.
      label: i18n(
        `npn_critique_reply.modal.structured_notes.${labelKey}`
      ),
      raw: this._topicAttr(`npn_${key}`),
    })).filter((s) => (s.raw ?? "").trim().length > 0);
  }

  get hasStructuredNotes() {
    return this.structuredNotesFields.length > 0;
  }

  // Cook one raw-markdown field through Discourse's standard pipeline
  // (markdown-it + sanitize) → SafeString. Never throws: a failed cook
  // yields empty so one bad field can't blank the pin/panel.
  async _cookField(raw) {
    const trimmed = (raw ?? "").trim();
    if (!trimmed) {
      return htmlSafe("");
    }
    try {
      const cooked = await cook(trimmed);
      return htmlSafe(cooked?.toString?.() ?? String(cooked ?? ""));
    } catch (e) {
      this._recordError("structured_field_cook", e, null, "warn");
      return htmlSafe("");
    }
  }

  // Flatten cooked HTML to ONE run of plain text for the clamped pins.
  // CSS line-clamp over cooked, multi-paragraph HTML is unreliable: the
  // paragraphs after the clamp point can paint over the clamped line (seen
  // in the composer request hint). A single text block clamps cleanly.
  // Media is dropped — the clamped pin is a text excerpt.
  _plainTextFromCooked(cooked) {
    const holder = document.createElement("div");
    holder.innerHTML = cooked?.toString?.() ?? "";
    holder
      .querySelectorAll("img, video, iframe, aside, .lightbox-wrapper")
      .forEach((el) => el.remove());
    return holder.textContent.replace(/\s+/g, " ").trim();
  }

  // didInsert on the CLAMPED pinned-feedback body (re-fires each time the
  // pin collapses): cook the ask once, then measure whether the clamped
  // text overflows (→ whether to show a Show more/less toggle).
  @action
  async setupPinnedFeedback(element) {
    this._pinnedFeedbackEl = element;
    if (this._pinnedFeedbackCooked == null && this.pinnedFeedbackRaw) {
      const cooked = await this._cookField(this.pinnedFeedbackRaw);
      this._pinnedFeedbackText = this._plainTextFromCooked(cooked);
      this._pinnedFeedbackCooked = cooked;
    }
    next(() => this._measurePinnedOverflow());
  }

  _measurePinnedOverflow() {
    const el = this._pinnedFeedbackEl;
    // Expanded, the clamped element is gone and the toggle stays, to collapse
    // the pin again.
    if (!el?.isConnected || this._destroyed) {
      return;
    }
    // Measured while clamped (CSS line-clamp): scrollHeight past the clamped
    // clientHeight means there's more than fits.
    this._pinnedFeedbackOverflows = el.scrollHeight > el.clientHeight + 1;
  }

  @action
  togglePinnedFeedback() {
    this._pinnedFeedbackExpanded = !this._pinnedFeedbackExpanded;
  }

  // didInsert on the pinned-intent body (artistic requests): cook once,
  // then measure overflow for the Show more/less toggle — mirrors
  // setupPinnedFeedback.
  @action
  async setupPinnedIntent(element) {
    this._pinnedIntentEl = element;
    const raw = this.pinnedIntentField?.raw;
    if (this._pinnedIntentCooked == null && raw) {
      const cooked = await this._cookField(raw);
      this._pinnedIntentText = this._plainTextFromCooked(cooked);
      this._pinnedIntentCooked = cooked;
    }
    next(() => {
      const el = this._pinnedIntentEl;
      if (!el || this._destroyed) {
        return;
      }
      // A field with no text at all (media only) would leave a bare
      // label, so drop the pin entirely.
      if (this._pinnedIntentCooked != null && !this._pinnedIntentText) {
        this._pinnedIntentEmpty = true;
        return;
      }
      if (el.scrollHeight > el.clientHeight + 1) {
        this._pinnedIntentOverflows = true;
      }
    });
  }

  @action
  togglePinnedIntent() {
    this._pinnedIntentExpanded = !this._pinnedIntentExpanded;
  }

  // Cook the ordered structured sections for the notes panel (once).
  async _cookStructuredNotes() {
    if (this._structuredNotesCooked != null) {
      return;
    }
    const fields = this.structuredNotesFields;
    const parts = await Promise.all(
      fields.map(async (s) => {
        const cooked = await this._cookField(s.raw);
        const heading = (s.label ?? "").replace(
          /[&<>"]/g,
          (ch) =>
            ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[ch])
        );
        return (
          `<section class="npn-critique-reply-modal__notes-section">` +
          `<h3 class="npn-critique-reply-modal__notes-section-heading">${heading}</h3>` +
          `${cooked?.toString?.() ?? ""}</section>`
        );
      })
    );
    if (!this._destroyed) {
      // Assemble ONE this-rooted SafeString. Strict-mode Glimmer renders
      // {{this.x}} SafeStrings fine (like opCookedSafe / the pin), whereas a
      // block-param {{section.html}} in an {{#each}} throws ("Expected a
      // dynamic component definition"). The cooked bodies are already
      // sanitized by `cook`; headings are escaped above.
      this._structuredNotesCooked = htmlSafe(parts.join(""));
    }
  }

  // ---- Photographer's Notes lazy-load -----------------------------------

  get opCookedSafe() {
    if (!this._opCookedHtml) {
      return null;
    }
    return htmlSafe(this._opCookedHtml);
  }

  // Open / close the Photographer's Notes overlay panel. First open
  // triggers a single GET to /posts/<op>.json; subsequent opens reuse
  // the cached cooked HTML. The OP's first post id comes from either the
  // topic model's `first_post_id` or the post stream — we tolerate both
  // shapes so a future Discourse upgrade that reshapes the topic JSON
  // still resolves.
  @action
  togglePhotographersNotes() {
    if (this.photographersNotesOpen) {
      this.closePhotographersNotes();
      return;
    }
    this.photographersNotesOpen = true;
    // Prefer the structured sections from the submission row; only fetch +
    // show the cooked OP body when there's no row (pre-plugin / imported).
    if (this.hasStructuredNotes) {
      this._cookStructuredNotes();
    } else if (!this._opCookedFetched && !this._opCookedLoading) {
      this._loadOpCooked();
    }
  }

  // Close the panel and return focus to the critique textarea. Resets
  // the floating Quote button (the selection-listener teardown runs via
  // the panel body's willDestroy when the panel leaves the DOM).
  @action
  closePhotographersNotes() {
    if (!this.photographersNotesOpen) {
      return;
    }
    this.photographersNotesOpen = false;
    this._quoteButtonPosition = null;
    this._quoteSelectionText = "";
    setTimeout(() => {
      if (this._destroyed) {
        return;
      }
      this._focusWritingSurface();
    }, 0);
  }

  // Move focus into the panel on open so keyboard + screen-reader users
  // land in the dialog (the panel root is `tabindex=-1`). Focus is
  // restored to the textarea on close (see `closePhotographersNotes`).
  @action
  focusNotesPanel(element) {
    element?.focus?.();
  }

  async _loadOpCooked() {
    const topic = this.topic;
    if (!topic) {
      return;
    }
    const firstPostId =
      topic.first_post_id ??
      topic.get?.("first_post_id") ??
      topic.postStream?.posts?.[0]?.id ??
      topic.post_stream?.posts?.[0]?.id ??
      null;
    if (!firstPostId) {
      this._opCookedError = true;
      this._opCookedFetched = true;
      return;
    }

    this._opCookedLoading = true;
    try {
      const json = await ajax(`/posts/${firstPostId}.json`);
      if (this._destroyed) {
        return;
      }
      const cooked = json?.cooked ?? null;
      if (cooked) {
        this._opCookedHtml = this._filterOpCooked(cooked);
        // Capture attribution data for the Quote action. Username may
        // be missing on heavily redacted responses; post_number falls
        // back to 1 since the OP is always the first post. We do NOT
        // block the feature when these are missing — the quote falls
        // back to the unattributed `[quote]…[/quote]` form.
        this._opUsername = json?.username ?? null;
        this._opPostNumber = json?.post_number ?? 1;
      } else {
        this._opCookedError = true;
      }
    } catch (e) {
      if (this._destroyed) {
        return;
      }
      this._opCookedError = true;
      this._recordError(
        "photographers_notes_fetch",
        e,
        { topicId: topic?.id, firstPostId },
        "warn"
      );
    } finally {
      if (!this._destroyed) {
        this._opCookedLoading = false;
        this._opCookedFetched = true;
      }
    }
  }

  // ---- Photographer's Notes quote action -----------------------------

  // Attached via `{{didInsert}}` on the panel body. Captures the
  // container DOM ref + registers a debounced selectionchange listener.
  // Document-level listening is the standard pattern — `selectionchange`
  // only fires on `document`. We filter by container.contains() so
  // selections elsewhere in the modal are ignored.
  @action
  setupPhotographersNotes(element) {
    this._photographersNotesElement = element;
    if (this._selectionChangeHandler) {
      return;
    }
    this._selectionChangeHandler = () => {
      // rAF throttle: selectionchange fires every few ms during a
      // drag. We only need the latest state per paint to position
      // the button.
      if (this._selectionChangeRaf) {
        return;
      }
      this._selectionChangeRaf = requestAnimationFrame(() => {
        this._selectionChangeRaf = null;
        if (this._destroyed) {
          return;
        }
        this._updateQuoteButtonFromSelection();
      });
    };
    document.addEventListener("selectionchange", this._selectionChangeHandler);
    document.addEventListener("mousedown", this._maybeDismissQuoteButton, true);
  }

  // Called when the panel body unmounts (panel collapses, modal
  // closes, or cooked HTML re-renders for any reason). Drops the
  // container ref + listener so a stale node can't leak past teardown.
  @action
  teardownPhotographersNotes() {
    if (this._selectionChangeHandler) {
      document.removeEventListener(
        "selectionchange",
        this._selectionChangeHandler
      );
      this._selectionChangeHandler = null;
    }
    document.removeEventListener(
      "mousedown",
      this._maybeDismissQuoteButton,
      true
    );
    if (this._selectionChangeRaf) {
      cancelAnimationFrame(this._selectionChangeRaf);
      this._selectionChangeRaf = null;
    }
    this._photographersNotesElement = null;
    this._quoteButtonPosition = null;
    this._quoteSelectionText = "";
  }

  // ---- Pane "more below" scroll cue ---------------------------------

  // Captures the pane element so the click handler can scroll it.
  // The sentinel observer is wired up separately via
  // `setupPaneSentinel` so the sentinel's `did-insert` fires AFTER
  // the pane element is mounted regardless of children order.
  @action
  setupLeftPane(element) {
    this._leftPaneElement = element;

    // Publish the pane's live visible height as a CSS custom property so
    // the Larger-Image (focus-mode) cap can size the reference image
    // against the ACTUAL available space instead of a viewport-proportional
    // `75vh` guess. That way the image shrinks only when the pane is
    // genuinely short — lifting the visual-tools toolbar clear of the
    // "More below" gradient on a 1366×768 screen — while staying large on
    // tall screens (where `75vh` was needlessly cropping it). `clientHeight`
    // is the scroll viewport (padding box) and is independent of the
    // image's own height, so there's no measure→resize feedback loop.
    if (typeof ResizeObserver !== "undefined") {
      const recompute = () => {
        if (this._destroyed || !element.isConnected) {
          return;
        }
        element.style.setProperty("--npn-pane-px", `${element.clientHeight}px`);
        this._fitReferenceImageToTools();
      };
      recompute();
      this._paneResizeObserver?.disconnect?.();
      this._paneResizeObserver = new ResizeObserver(recompute);
      this._paneResizeObserver.observe(element);
      // Also watch the image and the tool row: re-fit when the image
      // loads / swaps (aspect changes its rendered height) or the
      // toolbar wraps. Setting the image's max-height changes its size
      // and re-fires this observer, but `_fitReferenceImageToTools`
      // writes the same value on the second pass and bails (no-op), so
      // it converges without looping.
      const img = element.querySelector(".npn-critique-image-reference__img");
      if (img) {
        this._paneResizeObserver.observe(img);
      }
      const toolbar = element.querySelector(
        ".npn-critique-reply-modal__visual-notes-toolbar"
      );
      if (toolbar) {
        this._paneResizeObserver.observe(toolbar);
      }
      // Watch the whole visual-tools block too: in focus mode the image
      // is sized to keep this entire block (toolbar + contextual action
      // row) above the fold, so when a mode swap changes the action
      // row's height (crop's aspect chips, a delete button appearing,
      // helper text wrapping) we must re-fit. The block's height is
      // independent of the image's height, so observing it can't feed
      // back into a resize loop.
      const controls = element.querySelector(
        ".npn-critique-reply-modal__optional-visual-notes"
      );
      if (controls) {
        this._paneResizeObserver.observe(controls);
      }
    }
  }

  // Grow the reference image as large as possible while keeping the
  // FIRST row of visual-note tools fully above the fold. We deliberately
  // fit to the first row's bottom (not the whole toolbar) so the image
  // isn't over-shrunk: when the toolbar wraps to a second row, that row
  // is left partly visible below the fold as a "there's more" peek.
  //
  // A fixed CSS reserve can't do this — the content ABOVE the image
  // varies (multi-image picker, version/status rows, docked vs normal
  // modal) — so we measure the real layout. `aboveImage` and the offset
  // from the image's bottom to the first row's bottom (heading + helper
  // + row 1) are both INDEPENDENT of the image's own height, so this is
  // a stable one-shot computation — no oscillation. Visual Focus Mode is
  // left to its own CSS cap (it hides the write column), so we clear the
  // inline override there.
  _fitReferenceImageToTools() {
    const pane = this._leftPaneElement;
    if (!pane) {
      return;
    }
    const img = pane.querySelector(".npn-critique-image-reference__img");
    if (!img) {
      return;
    }
    const paneRect = pane.getBoundingClientRect();
    const imgRect = img.getBoundingClientRect();
    const aboveImage = imgRect.top - paneRect.top;
    if (this.visualFocusMode) {
      // Focus mode hides the write column and grows the image to fill
      // the modal. Unlike the normal layout (which fits to the FIRST
      // tool row and lets the rest peek/scroll — there's a second pane
      // to fall back on), here the image-only column IS the only place
      // the tools live, so the WHOLE visual-tools block must stay above
      // the fold: the toolbar AND the contextual action row beneath it
      // (delete area, clear, crop's aspect chips, "Finish …", etc.).
      // Measure down to the controls block's bottom and shrink the image
      // to reserve exactly that. `aboveImage` and the offset from the
      // image bottom to the controls bottom are both independent of the
      // image's own height (content above/below shifts with the image
      // but its extent doesn't), so this converges in one pass.
      const controls = pane.querySelector(
        ".npn-critique-reply-modal__optional-visual-notes"
      );
      if (!controls) {
        if (img.style.maxHeight) {
          img.style.maxHeight = "";
        }
        return;
      }
      const controlsRect = controls.getBoundingClientRect();
      const imageBottomToControlsBottom = controlsRect.bottom - imgRect.bottom;
      if (
        imgRect.height <= 0 ||
        imageBottomToControlsBottom <= 0 ||
        aboveImage < 0
      ) {
        return;
      }
      // Breathing room below the last control so it isn't flush against
      // the footer / pane edge.
      const margin = 16;
      const maxImg = Math.max(
        260,
        Math.round(
          paneRect.height - aboveImage - imageBottomToControlsBottom - margin
        )
      );
      const next = `${maxImg}px`;
      if (img.style.maxHeight !== next) {
        img.style.maxHeight = next;
      }
      return;
    }
    const toolbar = pane.querySelector(
      ".npn-critique-reply-modal__visual-notes-toolbar"
    );
    // First row = the first toolbar item (it always lives in row 1, even
    // when the toolbar wraps); its bottom is the row-1 bottom edge.
    const firstItem = toolbar && toolbar.firstElementChild;
    if (!firstItem) {
      return;
    }
    const firstRowRect = firstItem.getBoundingClientRect();
    // Bail on degenerate / mid-relayout measurements: if the row or image
    // isn't laid out yet (zero-size), or the row isn't below the image,
    // the math would produce a garbage cap. The next observer tick (after
    // layout settles) recomputes cleanly.
    const imageBottomToFirstRowBottom = firstRowRect.bottom - imgRect.bottom;
    // A photograph that is still loading has a place but no size yet. It gets
    // its cap now. Shrinking it once the observer has seen it grow makes the
    // browser report a "ResizeObserver loop".
    const isLoading = !img.complete && paneRect.height > 0;
    if (
      firstRowRect.height <= 0 ||
      (imgRect.height <= 0 && !isLoading) ||
      imageBottomToFirstRowBottom <= 0 ||
      aboveImage < 0
    ) {
      return;
    }
    // Small peek below row 1: enough that a wrapped second row shows a
    // sliver (the toolbar's row gap is ~8px), without wasting space when
    // the toolbar is a single row.
    const peek = 20;
    const maxImg = Math.max(
      220,
      Math.round(
        paneRect.height - aboveImage - imageBottomToFirstRowBottom - peek
      )
    );
    const next = `${maxImg}px`;
    if (img.style.maxHeight !== next) {
      img.style.maxHeight = next;
    }
  }

  @action
  setupRightPane(element) {
    this._rightPaneElement = element;
  }

  // Wired to the sentinel <span> at the very end of each pane's
  // scrollable content. Uses an IntersectionObserver whose `root` is
  // the pane element — when the sentinel is intersecting the pane's
  // visible viewport, the user is at the bottom (or there's nothing
  // to scroll). Otherwise there's more content below the fold.
  //
  // Resolves the root via `element.closest(...)` instead of reading
  // `this._leftPaneElement`. Glimmer fires modifiers bottom-up, so
  // the sentinel's did-insert can run BEFORE the pane element's
  // did-insert sets the ref — closest() gives us the right node
  // synchronously regardless of ordering. setupLeftPane /
  // setupRightPane still cache the pane refs for the scroll-down
  // action.
  @action
  setupPaneSentinel(key, element) {
    if (!element || typeof IntersectionObserver === "undefined") {
      return;
    }
    const paneClass =
      key === "left"
        ? ".npn-critique-reply-modal__left-pane"
        : ".npn-critique-reply-modal__write-col";
    const root = element.closest(paneClass);
    if (!root) {
      return;
    }
    // Cache the ref here too as a defensive fallback in case
    // setupLeftPane/setupRightPane didn't run for any reason.
    if (key === "left" && !this._leftPaneElement) {
      this._leftPaneElement = root;
    } else if (key === "right" && !this._rightPaneElement) {
      this._rightPaneElement = root;
    }
    const observer = new IntersectionObserver(
      (entries) => {
        if (this._destroyed) {
          return;
        }
        const intersecting = entries[0]?.isIntersecting ?? true;
        // The cue goes away at the end of the pane. Take its place, so that
        // Tab goes on from here.
        if (
          intersecting &&
          document.activeElement === element.nextElementSibling
        ) {
          element.focus({ preventScroll: true });
        }
        if (key === "left") {
          this._leftPaneHasMore = !intersecting;
        } else {
          this._rightPaneHasMore = !intersecting;
        }
      },
      // Small bottom rootMargin: hide the cue once the sentinel is within
      // 20px of the visible bottom — i.e. the trailing content (e.g. the
      // Processing Example download/upload buttons) has effectively come
      // into view. An earlier value of 64px hid the cue while that content
      // was still below the fold ("disappears too soon"). 20px stays clear
      // of zero: in the docked layout the cue is `position: sticky` and so
      // adds its own height to scrollHeight, and hiding it at exactly the
      // bottom (rootMargin 0) would clamp scrollTop and flip the sentinel
      // back out — a show→hide oscillation. A nonzero dead zone makes the
      // cue hide before that boundary, so its removal never re-fires here.
      { root, rootMargin: "0px 0px 20px 0px", threshold: 0.01 }
    );
    observer.observe(element);
    this._paneSentinelObservers.push(observer);
  }

  @action
  scrollPaneDown(key) {
    const pane =
      key === "left" ? this._leftPaneElement : this._rightPaneElement;
    if (!pane) {
      return;
    }
    // Scroll by ~75% of the pane's visible height — enough to bring
    // the next section into view without skipping past it.
    const distance = Math.max(120, Math.round(pane.clientHeight * 0.75));
    try {
      pane.scrollBy({ top: distance, behavior: "smooth" });
    } catch {
      pane.scrollTop += distance;
    }
  }

  _teardownPaneSentinels() {
    for (const observer of this._paneSentinelObservers) {
      try {
        observer.disconnect();
      } catch {
        // Observer may have been GC'd along with its target — fine.
      }
    }
    this._paneSentinelObservers = [];
    try {
      this._paneResizeObserver?.disconnect?.();
    } catch {
      // Target may already be gone — fine.
    }
    this._paneResizeObserver = null;
    this._leftPaneElement = null;
    this._rightPaneElement = null;
  }

  // Bound arrow form so the same identity can be added + removed
  // through addEventListener / removeEventListener. Hides the Quote
  // button when the user clicks outside the panel AND outside the
  // button itself — clicking the button is what fires the insert.
  _maybeDismissQuoteButton = (event) => {
    if (!this._quoteButtonPosition) {
      return;
    }
    const target = event.target;
    if (!(target instanceof Node)) {
      return;
    }
    if (this._photographersNotesElement?.contains(target)) {
      return;
    }
    // Closest .npn-critique-reply-modal__quote-button — the button
    // itself fires the insert; don't dismiss before its click runs.
    if (target instanceof Element &&
        target.closest(".npn-critique-reply-modal__quote-button")) {
      return;
    }
    this._quoteButtonPosition = null;
    this._quoteSelectionText = "";
  };

  _updateQuoteButtonFromSelection() {
    const container = this._photographersNotesElement;
    if (!container) {
      this._quoteButtonPosition = null;
      this._quoteSelectionText = "";
      return;
    }
    const selection = window.getSelection?.();
    if (!selection || selection.rangeCount === 0 || selection.isCollapsed) {
      this._quoteButtonPosition = null;
      this._quoteSelectionText = "";
      return;
    }
    const range = selection.getRangeAt(0);
    // Both endpoints must live inside the panel. `contains` returns
    // true for the container itself, which is fine — text-node
    // ancestors resolve through the same chain.
    if (
      !container.contains(range.startContainer) ||
      !container.contains(range.endContainer)
    ) {
      this._quoteButtonPosition = null;
      this._quoteSelectionText = "";
      return;
    }
    const raw = selection.toString();
    const normalized = this._normalizeQuoteText(raw);
    if (!normalized) {
      this._quoteButtonPosition = null;
      this._quoteSelectionText = "";
      return;
    }
    this._quoteSelectionText = normalized;

    // Position the button near the END of the selection (above it
    // by default; below if the selection is near the top of the
    // viewport). Viewport coords from getBoundingClientRect work
    // with position: fixed.
    const rect = range.getBoundingClientRect();
    if (rect.width === 0 && rect.height === 0) {
      this._quoteButtonPosition = null;
      return;
    }
    const BUTTON_HEIGHT = 32;
    const GAP = 6;
    // Anchor above the selection's top edge when there's room;
    // otherwise sit just below the selection so the button doesn't
    // cover the page chrome (modal header).
    let top = rect.top - BUTTON_HEIGHT - GAP;
    if (top < 8) {
      top = rect.bottom + GAP;
    }
    // Horizontally align to the right of the selection.
    let left = rect.right - 70;
    if (left < 8) {
      left = 8;
    }
    if (left > window.innerWidth - 90) {
      left = window.innerWidth - 90;
    }
    this._quoteButtonPosition = { top, left };
  }

  // Plain-text normalizer for selection content. `selection.toString()`
  // already inserts newlines between block elements; we just collapse
  // runs of whitespace WITHIN a line (not across newlines) and trim
  // each line. Empty trailing/leading lines are dropped. The result
  // either has paragraph breaks ("\n\n") between blocks or is a
  // single line for inline selections.
  _normalizeQuoteText(raw) {
    if (!raw) {
      return "";
    }
    const lines = raw
      .split(/\r?\n/)
      .map((line) => line.replace(/[ \t ]+/g, " ").trim());
    // Collapse runs of empty lines into a single paragraph break.
    const out = [];
    let lastBlank = true;
    for (const line of lines) {
      if (line === "") {
        if (!lastBlank) {
          out.push("");
          lastBlank = true;
        }
      } else {
        out.push(line);
        lastBlank = false;
      }
    }
    // Strip leading/trailing blanks
    while (out.length && out[0] === "") {
      out.shift();
    }
    while (out.length && out[out.length - 1] === "") {
      out.pop();
    }
    return out.join("\n");
  }

  // Read the live text selection IF it lies entirely within the
  // Photographer's Notes panel; returns the normalized quote text or "".
  // Shared fallback for the quote handler so quoting works even when the
  // floating button's selectionchange snapshot is empty (e.g. the
  // always-visible header button, or the rich-editor selection quirk).
  _readNotesSelection() {
    const container = this._photographersNotesElement;
    if (!container) {
      return "";
    }
    const selection = window.getSelection?.();
    if (!selection || selection.rangeCount === 0 || selection.isCollapsed) {
      return "";
    }
    const range = selection.getRangeAt(0);
    if (
      !container.contains(range.startContainer) ||
      !container.contains(range.endContainer)
    ) {
      return "";
    }
    return this._normalizeQuoteText(selection.toString());
  }

  // Click handler for the Quote buttons (the floating one that appears on
  // selection, and the always-visible one in the notes panel header).
  // Builds the quote BBCode and inserts it into the active writing
  // context, then closes the panel so the critic sees the result.
  @action
  insertQuoteFromPhotographersNotes(event) {
    // Preventing default on mousedown keeps the text selection alive
    // through the click so we can read it.
    event?.preventDefault?.();
    // Prefer the snapshot captured on selectionchange (the floating
    // button), but fall back to reading the live selection. The
    // always-visible header Quote button relies on the fallback, and it
    // also covers cases where the floating button's selectionchange
    // capture doesn't fire with the rich (ProseMirror) editor mounted.
    const text = this._quoteSelectionText || this._readNotesSelection();
    if (!text) {
      this._quoteButtonPosition = null;
      return;
    }
    const attribution = this._buildQuoteAttribution();
    this._insertQuoteMarkdown(this._buildQuoteBlock(text, attribution));
    this._quoteButtonPosition = null;
    this._quoteSelectionText = "";
    // Clear the OP-side text selection so a stale highlight doesn't
    // linger after the quote has moved into the textarea.
    try {
      window.getSelection?.()?.removeAllRanges?.();
    } catch {
      // Some browsers throw on removeAllRanges in odd states; not
      // critical — the highlight will clear on the next click.
    }
    // Close the notes panel so the critic sees the quote that just
    // landed in their critique (the insert is otherwise invisible behind
    // the open panel) and can keep typing from there. closePhotographers-
    // Notes also returns focus to the textarea.
    this.closePhotographersNotes();
  }

  // Insert a fully-formed `[quote=…]…[/quote]` block into the ACTIVE
  // writing context at the caret, padded with blank lines so it reads
  // as its own paragraph. Shared by the Photographer's-Notes quote
  // button and the Import Copied Quote toolbar action — the quote lands
  // wherever the critic is currently writing (overall critique or the
  // selected image's notes); the visible tab is the destination, so we
  // never switch context here. Dispatches a synthetic `input` event so
  // the bound `activeWritingText` + draft autosaver see the change,
  // then refocuses the textarea.
  _insertQuoteMarkdown(quoteText) {
    // Rich-editor path: insertBlock drops the quote at the caret as its
    // own block (handling the surrounding blank lines itself) and fires
    // @change, so we skip the textarea `.value`/synthetic-input plumbing.
    if (this.#usingDEditor && this.#textManipulation) {
      try {
        this.#textManipulation.insertBlock(quoteText);
        // insertBlock leaves the caret INSIDE the quote; move it onto a
        // fresh line below so the critic keeps writing their own words.
        this._moveCaretBelowInsertedQuote();
      } catch (e) {
        this._recordError("quote_insert", e, null, "warn");
        this._appendToActiveText(quoteText);
      }
      this._focusWritingSurface();
      return;
    }
    if (!this.#textManipulation || !this.#textarea) {
      // Defensive fallback — append to the end of the active context.
      // The textarea ref is set by didInsert and lives for the modal's
      // lifetime, so this path is unexpected in practice.
      this._appendToActiveText(quoteText);
    } else {
      try {
        const tm = this.#textManipulation;
        const sel = tm.getSelected();
        const value = this.#textarea.value ?? "";
        const before = value.slice(0, sel.start);
        const after = value.slice(sel.end);
        let payload = quoteText;
        if (before && !/\n\n$/.test(before)) {
          payload = (before.endsWith("\n") ? "\n" : "\n\n") + payload;
        }
        if (after && !/^\n\n/.test(after)) {
          payload = payload + (after.startsWith("\n") ? "\n" : "\n\n");
        } else if (!after) {
          payload = payload + "\n";
        }
        tm.insertText(payload);
      } catch (e) {
        // Last-resort fallback — append to end of the active context.
        this._recordError("quote_insert", e, null, "warn");
        this._appendToActiveText(quoteText);
      }
    }
    this.#textarea?.dispatchEvent(new Event("input", { bubbles: true }));
    this.#textarea?.focus();
  }

  // After `insertBlock` drops the quote at the caret, ProseMirror leaves
  // the caret INSIDE the quote block. Critics want to keep writing their
  // own response, so nudge the caret onto a fresh empty line just below
  // the quote — reusing an empty paragraph that already follows, or
  // inserting one. Operates directly on the ProseMirror view; any failure
  // is non-fatal (the caret simply stays where insertBlock left it). No-op
  // on the textarea path, where insertText already lands the caret after
  // the trailing blank line.
  _moveCaretBelowInsertedQuote() {
    const view = this.#textManipulation?.view;
    if (!view) {
      return;
    }
    try {
      const { state } = view;
      const sel = state.selection;
      const $from = sel.$from;
      if ($from.depth < 1) {
        return;
      }
      // The top-level block the caret sits in is the quote we just
      // inserted (a `quote` node for attributed [quote=…] blocks, a
      // `blockquote` for the plain fallback). Bail if it's anything else
      // so we never strand a stray empty paragraph mid-document.
      const topNode = $from.node(1);
      const { quote, blockquote, paragraph } = state.schema.nodes;
      if (topNode.type !== quote && topNode.type !== blockquote) {
        return;
      }
      const after = $from.after(1);
      let tr = state.tr;
      const following = state.doc.resolve(after).nodeAfter;
      let caret;
      if (
        following &&
        following.type === paragraph &&
        following.content.size === 0
      ) {
        // An empty line already follows the quote — just drop the caret in.
        caret = after + 1;
      } else {
        tr = tr.insert(after, paragraph.createAndFill());
        caret = after + 1;
      }
      view.dispatch(
        tr.setSelection(sel.constructor.create(tr.doc, caret)).scrollIntoView()
      );
    } catch {
      // Non-fatal: leave the caret where insertBlock placed it.
    }
  }

  _buildQuoteAttribution() {
    const username = (this._opUsername || "").trim();
    const topicId = this.topic?.id;
    const postNumber = this._opPostNumber;
    if (!username || !topicId || !postNumber) {
      return null;
    }
    return `${username}, post:${postNumber}, topic:${topicId}`;
  }

  _buildQuoteBlock(text, attribution) {
    const open = attribution ? `[quote="${attribution}"]` : "[quote]";
    return `${open}\n${text}\n[/quote]`;
  }

  // Strip duplicated content from the OP cooked HTML so the
  // Photographer's Notes panel shows the prose only. Removed:
  //   • `<img>` / `<picture>` / `a.lightbox` / `.lightbox-wrapper`
  //     / `.image-wrapper` — the reference image and its Discourse
  //     lightbox chrome. The critic is already looking at this
  //     image at full size; no need to re-render it here.
  //   • `.npn-critique-guidance` — the structured block the
  //     submissions plugin injects into the OP with Critique Style
  //     + Feedback Focus. The same info renders at the top of the
  //     right pane in the Photographer's Request card; duplicating
  //     it here makes the notes panel feel noisier than it is.
  //
  // Uses DOMParser rather than a regex so attribute-encoded ">"
  // characters and odd whitespace in tag attributes don't slip
  // through. Runs once at fetch time and the result is cached, so
  // the cost is paid exactly once per modal session.
  _filterOpCooked(html) {
    if (!html) {
      return html;
    }
    try {
      const doc = new DOMParser().parseFromString(html, "text/html");
      const selector = [
        "img",
        "picture",
        "a.lightbox",
        ".lightbox-wrapper",
        ".image-wrapper",
        ".npn-critique-guidance",
      ].join(",");
      doc.body.querySelectorAll(selector).forEach((el) => el.remove());
      // After the strip, the wrapping paragraphs/divs that USED to
      // hold the lightbox image are often left empty. They contribute
      // visible whitespace above the first real heading — the empty
      // gap where the photo used to be. Walk the body and drop any
      // node whose normalized text content is empty AND has no
      // remaining element children.
      doc.body
        .querySelectorAll("p, div, figure")
        .forEach((el) => {
          if (
            el.textContent.trim() === "" &&
            el.children.length === 0
          ) {
            el.remove();
          }
        });
      return doc.body.innerHTML;
    } catch (_e) {
      // If parsing fails for any reason, fall back to the original
      // cooked HTML rather than dropping the photographer's notes
      // entirely. Worst case: duplicated content shows.
      return html;
    }
  }

  @action
  toggleProcessingExampleMenu() {
    if (this.processingExampleMenuOpen) {
      this._closeProcessingExampleMenu();
    } else {
      this._openProcessingExampleMenu();
    }
  }

  _openProcessingExampleMenu() {
    this.processingExampleMenuOpen = true;
    // Defer wiring the click-outside listener so the same click that
    // opened the menu doesn't immediately re-close it.
    requestAnimationFrame(() => {
      if (this._destroyed || !this.processingExampleMenuOpen) {
        return;
      }
      this._processingExampleMenuOutsideHandler = (event) => {
        const root = document.getElementById(
          "npn-critique-reply-processing-example-menu"
        );
        const trigger = document.getElementById(
          "npn-critique-reply-processing-example-trigger"
        );
        if (!root) {
          return;
        }
        if (root.contains(event.target) || trigger?.contains(event.target)) {
          return;
        }
        this._closeProcessingExampleMenu();
      };
      document.addEventListener(
        "pointerup",
        this._processingExampleMenuOutsideHandler,
        true
      );
    });
  }

  _closeProcessingExampleMenu() {
    this.processingExampleMenuOpen = false;
    if (this._processingExampleMenuOutsideHandler) {
      document.removeEventListener(
        "pointerup",
        this._processingExampleMenuOutsideHandler,
        true
      );
      this._processingExampleMenuOutsideHandler = null;
    }
  }

  @action
  closeProcessingExampleMenu() {
    this._closeProcessingExampleMenu();
  }

  @action
  onProcessingExampleMenuKeydown(event) {
    if (event.key === "Escape") {
      event.preventDefault();
      this._closeProcessingExampleMenu();
      // Return focus to the trigger button so keyboard users land
      // back on the control that opened the menu.
      document
        .getElementById("npn-critique-reply-processing-example-trigger")
        ?.focus?.();
    }
  }

  // Opens the hidden file input. The handler below reads the selected
  // file, uploads via Discourse's standard endpoint, and stores the
  // resulting upload reference in `this.processingExample`.
  @action
  triggerProcessingExampleFilePicker() {
    if (this.processingExampleUploading || this.isPosting) {
      return;
    }
    if (!this.keptExample) {
      this.processingExampleError = null;
    }
    const input = document.getElementById(
      "npn-critique-reply-processing-example-input"
    );
    input?.click?.();
  }

  @action
  async onProcessingExampleFileChange(event) {
    const file = event?.target?.files?.[0];
    // Reset the input so re-picking the same file fires `change` again.
    if (event?.target) {
      event.target.value = "";
    }
    if (!file) {
      return;
    }
    await this._uploadExample({
      file,
      versionKey: this.selectedVersionKey,
      versionLabel: this.selectedVersion?.label,
    });
  }

  @action
  retryProcessingExample() {
    if (!this.keptExample || this.isPosting) {
      return;
    }
    return this._uploadExample(this.keptExample);
  }

  // An example from before stays.
  @action
  removeKeptExample() {
    if (this.isPosting) {
      return;
    }
    this.keptExample = null;
    this.processingExampleError = null;
    this._takeBackHeldBack();
  }

  // It is about an example that is now sent again, or gone.
  _takeBackHeldBack() {
    if (this.errorMessage === this._heldBackMessage) {
      this.errorMessage = null;
    }
  }

  get processingExampleUploading() {
    return !!this._uploadingExample;
  }

  // Resolves to whether the file made it.
  _uploadExample(example) {
    this._exampleUpload = this._uploadProcessingExampleFile(example);
    return this._exampleUpload;
  }

  async _uploadProcessingExampleFile(example) {
    const { file, versionKey, versionLabel } = example;
    // Discarding the draft drops it.
    const isDropped = () =>
      this._destroyed || this._uploadingExample !== example;
    this._uploadingExample = example;
    this.keptExample = null;
    this.processingExampleError = null;
    this._takeBackHeldBack();
    try {
      const filename = processingExampleFilename(
        this.topic?.id,
        versionKey,
        file.name
      );
      const upload = await uploadProcessingExampleFile(file, filename);
      if (isDropped()) {
        return false;
      }
      this.processingExample = {
        sourceImageVersionKey: versionKey ?? null,
        sourceImageVersionLabel: versionLabel ?? null,
        uploadId: upload?.upload_id ?? null,
        url: upload?.url ?? null,
        shortUrl: upload?.short_url ?? null,
        filename:
          upload?.original_filename ??
          file.name ??
          filename,
      };
      // Auto-switch the large image area to the freshly uploaded
      // example so the critic can immediately evaluate / write about
      // what they just submitted. Replace flows hit the same code
      // path and benefit from the same switch.
      this.largeImageView = LARGE_IMAGE_VIEW_PROCESSING_EXAMPLE;
      // Keep the mobile Processing Example disclosure expanded after
      // a fresh / replacement upload so the Replace and Remove
      // actions are reachable without another tap.
      this.mobileProcessingExampleOpen = true;
      // Close the header quick-access menu so the user immediately
      // sees the just-uploaded example at large size instead of the
      // menu covering it. The below-image section still surfaces
      // the uploaded state.
      this._closeProcessingExampleMenu();
      this._scheduleDraftSaveAfterProcessingExampleChange();
      return true;
    } catch (e) {
      if (isDropped()) {
        return false;
      }
      // The forum would refuse the same file again, and says why.
      const refused = wasRefused(e?.cause);
      if (!refused) {
        this.keptExample = example;
      }
      const stage = e?.stage ?? "upload";
      this.processingExampleError = {
        stage,
        message:
          (refused && this._extractCauseMessage(e.cause)) ||
          this._processingExampleErrorMessage(stage),
      };
      this._recordError("processing_example_upload", e, { stage }, "warn");
      return false;
    } finally {
      if (!isDropped()) {
        this._uploadingExample = null;
      }
    }
  }

  // Posting while the example uploads waits for it, and tries again with one
  // that got no answer. Resolves false when it didn't make it, and the critic
  // decides what to post.
  async _finishExample() {
    if (!this.processingExampleUploading && !this.keptExample) {
      return true;
    }
    this.errorMessage = null;
    this.statusMessage = i18n(
      "npn_critique_reply.modal.processing_example.uploading"
    );
    const uploaded = await (this.keptExample
      ? this._uploadExample(this.keptExample)
      : this._exampleUpload);
    if (!this._destroyed) {
      this.statusMessage = null;
      if (!uploaded) {
        this.errorMessage = this._heldBackMessage = i18n(
          this.keptExample
            ? "npn_critique_reply.modal.processing_example.held_back_kept"
            : "npn_critique_reply.modal.processing_example.held_back"
        );
      }
    }
    return uploaded;
  }

  // Posting while a photograph in the text uploads waits for it. Resolves false
  // when it didn't make it. Discourse has said why, and the photograph is no
  // longer in the text, so the next press posts without it.
  async _finishPhotographs() {
    if (!this._uploads.isUploading) {
      return true;
    }
    this.errorMessage = null;
    this.statusMessage = i18n("npn_critique_reply.modal.photograph.uploading");
    const arrived = await this._uploads.finish();
    if (!this._destroyed) {
      this.statusMessage = null;
      if (!arrived) {
        this.errorMessage = i18n(
          "npn_critique_reply.modal.photograph.held_back"
        );
      }
    }
    return arrived;
  }

  @action
  removeProcessingExample() {
    if (this.processingExampleUploading || this.isPosting) {
      return;
    }
    this.processingExample = null;
    this.processingExampleError = null;
    this.keptExample = null;
    // Switch the large area back to the reference image — there's
    // nothing else to show, and visual tools become relevant again.
    this.largeImageView = LARGE_IMAGE_VIEW_REFERENCE;
    // Close the header menu so the user immediately sees the
    // restored reference image.
    this._closeProcessingExampleMenu();
    this._scheduleDraftSaveAfterProcessingExampleChange();
  }

  // The draft autosaver listens for changes via the didUpdate
  // modifier on `draftSignature`. We compose that signature from a
  // subset of fields; manually scheduling here covers the case where
  // an action mutates only processingExample (no other tracked field
  // changes in the same tick).
  _scheduleDraftSaveAfterProcessingExampleChange() {
    if (this._restoringDraft) {
      return;
    }
    this._autosaver?.schedule?.();
  }

  _processingExampleErrorMessage(stage) {
    return (
      {
        upload: i18n(
          "npn_critique_reply.modal.processing_example.upload_failed"
        ),
      }[stage] ??
      i18n("npn_critique_reply.modal.processing_example.generic_failure")
    );
  }

  // ---- Actions ---------------------------------------------------------

  // Switch to a different submission image (submissions can carry up
  // to 5). Annotations are PRESERVED per-image — each image keeps its
  // own set of pins, crop, eye paths, areas, and arrows so the critic
  // can flip back and forth without losing work. The current image's
  // state is snapshotted on its way out and the target image's is
  // restored on the way in. Initial visits land on an empty set.
  @action
  selectImage(index) {
    if (
      typeof index !== "number" ||
      index < 0 ||
      index === this._selectedImageIndex
    ) {
      return;
    }
    this._switchImage(index);
  }

  @action
  selectPreviousImage() {
    if (this._selectedImageIndex <= 0) {
      return;
    }
    this.selectImage(this._selectedImageIndex - 1);
  }

  @action
  selectNextImage() {
    const count = this.submissionImages.length;
    if (count <= 1 || this._selectedImageIndex >= count - 1) {
      return;
    }
    this.selectImage(this._selectedImageIndex + 1);
  }

  _switchImage(index) {
    if (this.writingContextIsImage) {
      this._uploads.giveUpUnread();
    }

    const oldIndex = this._selectedImageIndex;
    // Snapshot the outgoing image's annotations so we can restore
    // them when the critic flips back. Tracked fields stay as the
    // active-image state; the map is the per-image cold storage.
    this._annotationsByImageIndex.set(
      oldIndex,
      this._snapshotCurrentAnnotations()
    );
    // Same idea for the outgoing image's notes text. The active notes
    // live in the tracked `_activeImageNotes` field; stash them in cold
    // storage keyed by the old index so flipping back restores them.
    this._imageNotesByImageIndex.set(oldIndex, this._activeImageNotes ?? "");
    // Same idea for the rotate/flip state. Each image keeps its own
    // independent orientation — switching back to a previously-rotated
    // image restores the rebake.
    if (!isIdentityTransform(this._imageTransform)) {
      this._imageTransformsByImageIndex.set(oldIndex, this._imageTransform);
    } else {
      this._imageTransformsByImageIndex.delete(oldIndex);
    }
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] select-image", {
        topicId: this.topic?.id,
        from: oldIndex,
        to: index,
        snapshottedAnnotations: countSnapshotAnnotations(
          this._annotationsByImageIndex.get(oldIndex)
        ),
      });
    }
    // The chosen version of image 0 stays chosen meanwhile, since the marks
    // on image 0 belong to it.
    this._selectedImageIndex = index;
    // Restore the incoming image's snapshot (or empty if first visit).
    this._restoreAnnotationsFromSnapshot(
      this._annotationsByImageIndex.get(index)
    );
    // Restore the incoming image's notes text into the tracked field so
    // the textarea reflects it when Image Notes is the active context.
    // Overall critique text is untouched by image switches.
    this._activeImageNotes = this._imageNotesByImageIndex.get(index) ?? "";
    this._imageTransform = this._imageTransformsByImageIndex.get(index)
      ? { ...this._imageTransformsByImageIndex.get(index) }
      : { ...IDENTITY_TRANSFORM };
    // The transformed-URL map is already keyed by image index, so the
    // effectiveImageUrl getter picks the right entry on its own.
    this._closeRotateMenu();
    this._closeFlipMenu();
  }

  // Build a plain-object snapshot of the current image's annotation
  // state. Used both during image switches (to stash before swapping)
  // and at draft-build time (to capture the active image's edits
  // before serializing the per-image map). Selection IDs and pending
  // popovers are NOT snapshotted — they're transient UI state that
  // shouldn't survive an image switch.
  _snapshotCurrentAnnotations() {
    return {
      notes: cloneAnnotationArray(this.notes),
      crop: this.crop ? { ...this.crop } : null,
      eyePaths: cloneEyePathsForSnapshot(this.eyePaths),
      attentionPulls: cloneAnnotationArray(this.attentionPulls),
      strongAreas: cloneAnnotationArray(this.strongAreas),
      directionArrows: cloneAnnotationArray(this.directionArrows),
      relationshipArrows: cloneAnnotationArray(this.relationshipArrows),
    };
  }

  // Apply a snapshot (or undefined for a first-time visit) to the
  // tracked active-image fields. Also clears all transient selection
  // state, since the visual layer is about to re-mount around the
  // new image.
  _restoreAnnotationsFromSnapshot(snapshot) {
    this.notes = snapshot?.notes ? cloneAnnotationArray(snapshot.notes) : [];
    this.crop = snapshot?.crop ? { ...snapshot.crop } : null;
    this.eyePaths = snapshot?.eyePaths
      ? cloneEyePathsForSnapshot(snapshot.eyePaths)
      : [];
    this.attentionPulls = snapshot?.attentionPulls
      ? cloneAnnotationArray(snapshot.attentionPulls)
      : [];
    this.strongAreas = snapshot?.strongAreas
      ? cloneAnnotationArray(snapshot.strongAreas)
      : [];
    this.directionArrows = snapshot?.directionArrows
      ? cloneAnnotationArray(snapshot.directionArrows)
      : [];
    this.relationshipArrows = snapshot?.relationshipArrows
      ? cloneAnnotationArray(snapshot.relationshipArrows)
      : [];
    // Transient state always resets on image swap.
    this._activeEyePathId = null;
    this._eyePathStarterInserted = false;
    this.eyePathCreating = true;
    this.selectedPinNumber = null;
    this.cropSelected = false;
    this.selectedEyePathId = null;
    this.selectedAttentionPullId = null;
    this.selectedStrongAreaId = null;
    this.selectedDirectionArrowId = null;
    this.selectedRelationshipArrowId = null;
    this.visualMode = null;
    this.pendingPin = null;
    this.pendingPinNoteText = "";
    this.pendingAttentionPullPopover = null;
    this.pendingAttentionPullPopoverText = "";
    this.pendingStrongAreaPopover = null;
    this.pendingStrongAreaPopoverText = "";
    this.pendingEyePathPopover = null;
    this.pendingEyePathPopoverText = "";
    this.pendingDirectionArrowPopover = null;
    this.pendingDirectionArrowPopoverText = "";
    this.pendingRelationshipArrowPopover = null;
    this.pendingRelationshipArrowPopoverText = "";
    this.pendingCropPopover = null;
    this.pendingCropPopoverText = "";
  }

  // Version switch (revision change) wipes the current image's
  // annotations — revisions share the SAME submission position so
  // there's no separate snapshot slot for them. We also clear the
  // per-image map's entry for this index so the cleared state
  // sticks if the critic flips to another image and back. Multi-
  // image picker uses the snapshot path instead — see _switchImage.
  _resetAnnotationsForImageSwitch() {
    this._annotationsByImageIndex.delete(this._selectedImageIndex);
    this._restoreAnnotationsFromSnapshot(null);
    // A revision change replaces the source bitmap entirely, so any
    // rebake of the previous source is no longer meaningful. Drop the
    // cached HTMLImageElement so the next transform reloads from the
    // new revision's URL.
    this._imageTransform = { ...IDENTITY_TRANSFORM };
    this._imageTransformsByImageIndex.delete(this._selectedImageIndex);
    this._originalImageElementsByImageIndex.delete(this._selectedImageIndex);
    const next = new Map(this._transformedImageUrls);
    next.delete(this._selectedImageIndex);
    this._transformedImageUrls = next;
  }

  // -- Image transform (rotate/flip) ---------------------------------

  // Load the original (un-transformed) source image for the given
  // submission-image index. Cached so repeated transforms during a
  // single session don't refetch. Returns Promise<HTMLImageElement>.
  _loadOriginalImageElement(imageIndex) {
    const cached = this._originalImageElementsByImageIndex.get(imageIndex);
    if (cached) {
      return Promise.resolve(cached);
    }
    const url = this._sourceUrlForImageIndex(imageIndex);
    if (!url) {
      return Promise.reject(
        new Error(`No source URL for image index ${imageIndex}`)
      );
    }
    return new Promise((resolve, reject) => {
      const el = new Image();
      // CORS for the data-URL pipeline. Discourse's CDN serves images
      // with the right ACAO header for canvas read-back; the same flag
      // the export pipeline (`loadImageForExport`) uses.
      el.crossOrigin = "anonymous";
      el.onload = () => {
        this._originalImageElementsByImageIndex.set(imageIndex, el);
        resolve(el);
      };
      el.onerror = (e) => reject(e);
      el.src = url;
    });
  }

  // Open/close pair for the Rotate menu. Mirrors the processing-
  // example menu pattern: defer the click-outside binding by one
  // RAF so the click that opened the menu doesn't immediately
  // re-close it. Opening one transform menu auto-closes the other
  // so only a single popover ever floats above the toolbar.
  // `pointerup`, because a tap on the photograph with a tool chosen
  // sends no mouse events. A scroll sends none, and keeps the menu.
  @action
  toggleRotateMenu() {
    if (this._rotateMenuOpen) {
      this._closeRotateMenu();
    } else {
      this._closeFlipMenu();
      this._openRotateMenu();
    }
  }

  _openRotateMenu() {
    this._rotateMenuOpen = true;
    this._attachTransformMenuReposition(
      "npn-critique-reply-rotate-trigger",
      "npn-critique-reply-rotate-menu"
    );
    requestAnimationFrame(() => {
      if (this._destroyed || !this._rotateMenuOpen) {
        return;
      }
      this._rotateMenuOutsideHandler = (event) => {
        const root = document.getElementById(
          "npn-critique-reply-rotate-menu"
        );
        const trigger = document.getElementById(
          "npn-critique-reply-rotate-trigger"
        );
        if (!root) {
          return;
        }
        if (root.contains(event.target) || trigger?.contains(event.target)) {
          return;
        }
        this._closeRotateMenu();
      };
      document.addEventListener(
        "pointerup",
        this._rotateMenuOutsideHandler,
        true
      );
    });
  }

  _closeRotateMenu() {
    this._rotateMenuOpen = false;
    this._detachTransformMenuReposition();
    if (this._rotateMenuOutsideHandler) {
      document.removeEventListener(
        "pointerup",
        this._rotateMenuOutsideHandler,
        true
      );
      this._rotateMenuOutsideHandler = null;
    }
  }

  @action
  closeRotateMenu() {
    this._closeRotateMenu();
  }

  @action
  onRotateMenuKeydown(event) {
    if (event.key === "Escape") {
      event.preventDefault();
      this._closeRotateMenu();
      document.getElementById("npn-critique-reply-rotate-trigger")?.focus?.();
    }
  }

  // Same pattern for the Flip menu.
  @action
  toggleFlipMenu() {
    if (this._flipMenuOpen) {
      this._closeFlipMenu();
    } else {
      this._closeRotateMenu();
      this._openFlipMenu();
    }
  }

  _openFlipMenu() {
    this._flipMenuOpen = true;
    this._attachTransformMenuReposition(
      "npn-critique-reply-flip-trigger",
      "npn-critique-reply-flip-menu"
    );
    requestAnimationFrame(() => {
      if (this._destroyed || !this._flipMenuOpen) {
        return;
      }
      this._flipMenuOutsideHandler = (event) => {
        const root = document.getElementById("npn-critique-reply-flip-menu");
        const trigger = document.getElementById(
          "npn-critique-reply-flip-trigger"
        );
        if (!root) {
          return;
        }
        if (root.contains(event.target) || trigger?.contains(event.target)) {
          return;
        }
        this._closeFlipMenu();
      };
      document.addEventListener(
        "pointerup",
        this._flipMenuOutsideHandler,
        true
      );
    });
  }

  _closeFlipMenu() {
    this._flipMenuOpen = false;
    this._detachTransformMenuReposition();
    if (this._flipMenuOutsideHandler) {
      document.removeEventListener(
        "pointerup",
        this._flipMenuOutsideHandler,
        true
      );
      this._flipMenuOutsideHandler = null;
    }
  }

  @action
  closeFlipMenu() {
    this._closeFlipMenu();
  }

  @action
  onFlipMenuKeydown(event) {
    if (event.key === "Escape") {
      event.preventDefault();
      this._closeFlipMenu();
      document.getElementById("npn-critique-reply-flip-trigger")?.focus?.();
    }
  }

  // Keep a transform dropdown inside the left pane's visible width.
  //
  // The menu opens UPWARD (CSS `bottom: 100%`) over the image, so the
  // vertical axis is safe. Horizontally it's clamped here: the
  // Rotate/Flip triggers wrap between the toolbar's right end and the
  // next line's left edge, so a static left/right anchor clips on one
  // side or the other against the pane's `overflow`. `position: fixed`
  // can't escape that clip either — the toolbar's `container-type`
  // captures fixed positioning, keeping the menu inside the clip — so
  // instead we shift the (absolutely-positioned) menu just enough that
  // its whole width stays within the pane's bounds, where nothing
  // clips it. `did-insert` calls this; resize/scroll re-runs it.
  @action
  positionTransformMenu(key, menuEl) {
    const triggerId =
      key === "rotate"
        ? "npn-critique-reply-rotate-trigger"
        : "npn-critique-reply-flip-trigger";
    this._clampTransformMenu(triggerId, menuEl);
  }

  _clampTransformMenu(triggerId, menuEl) {
    const trigger = document.getElementById(triggerId);
    const wrap = menuEl?.parentElement;
    if (!trigger || !wrap) {
      return;
    }
    const pad = 8;
    // Reset to the natural left-aligned position before measuring.
    menuEl.style.right = "auto";
    menuEl.style.left = "0px";
    const wrapRect = wrap.getBoundingClientRect();
    const menuW = menuEl.offsetWidth;
    // Clamp within the left pane (its overflow is what clips); fall back
    // to the viewport if the pane can't be found.
    const pane = menuEl.closest(".npn-critique-reply-modal__left-pane");
    const bounds = pane
      ? pane.getBoundingClientRect()
      : { left: 0, right: window.innerWidth };
    const minLeft = bounds.left + pad;
    const maxLeft = bounds.right - pad - menuW;
    // Desired = aligned to the trigger/wrap; clamp into [min, max].
    let desiredLeft = wrapRect.left;
    if (maxLeft >= minLeft) {
      desiredLeft = Math.min(Math.max(desiredLeft, minLeft), maxLeft);
    } else {
      // Menu wider than the available width — pin to the left edge.
      desiredLeft = minLeft;
    }
    // `left` is relative to the wrap (the abs-pos containing block).
    menuEl.style.left = `${Math.round(desiredLeft - wrapRect.left)}px`;
  }

  _attachTransformMenuReposition(triggerId, menuId) {
    this._detachTransformMenuReposition();
    this._transformMenuReposition = () => {
      const menuEl = document.getElementById(menuId);
      if (menuEl) {
        this._clampTransformMenu(triggerId, menuEl);
      }
    };
    // Capture phase so the left pane's own scroll is caught too.
    window.addEventListener("scroll", this._transformMenuReposition, true);
    window.addEventListener("resize", this._transformMenuReposition);
  }

  _detachTransformMenuReposition() {
    if (this._transformMenuReposition) {
      window.removeEventListener("scroll", this._transformMenuReposition, true);
      window.removeEventListener("resize", this._transformMenuReposition);
      this._transformMenuReposition = null;
    }
  }

  @action
  rotateImageCw() {
    return this._applyImageTransformAction(IMAGE_TRANSFORM_ACTIONS.ROTATE_CW);
  }

  @action
  rotateImageCcw() {
    return this._applyImageTransformAction(IMAGE_TRANSFORM_ACTIONS.ROTATE_CCW);
  }

  @action
  flipImageHorizontal() {
    return this._applyImageTransformAction(IMAGE_TRANSFORM_ACTIONS.FLIP_H);
  }

  @action
  flipImageVertical() {
    return this._applyImageTransformAction(IMAGE_TRANSFORM_ACTIONS.FLIP_V);
  }

  @action
  resetImageTransform() {
    return this._applyImageTransformAction(IMAGE_TRANSFORM_ACTIONS.RESET);
  }

  // Orchestrates a single rotate/flip operation:
  //   1. Composes the new cumulative transform.
  //   2. Rebakes the original source bitmap through a canvas with the
  //      new transform applied; the resulting data URL becomes the
  //      modal's effectiveImageUrl, swapping the <img> the Konva stage
  //      observes and triggering the same stage re-mount path that
  //      version-switching already drives.
  //   3. Walks the in-memory annotation arrays and applies the same
  //      incremental coordinate transform so existing markers stay
  //      pinned to the same pixels.
  //
  // RESET is implemented as the inverse sequence of incremental
  // forward actions ((360 - R) / 90 ROTATE_CW, then FLIP_H if still
  // flipped, then FLIP_V if still flipped) so the same coordinate-
  // transform code path covers both forward and reset paths.
  async _applyImageTransformAction(action) {
    if (this._imageTransformApplying) {
      return;
    }
    if (
      action === IMAGE_TRANSFORM_ACTIONS.RESET &&
      isIdentityTransform(this._imageTransform)
    ) {
      this._closeRotateMenu();
      this._closeFlipMenu();
      return;
    }
    this._imageTransformApplying = true;
    const debug = this.siteSettings.npn_critique_reply_debug_enabled;
    try {
      const imageIndex = this._selectedImageIndex;
      const current = normalizeTransform(this._imageTransform);
      const sequence = [];
      let target;
      if (action === IMAGE_TRANSFORM_ACTIONS.RESET) {
        target = { ...IDENTITY_TRANSFORM };
        // Rotate back to 0 first, then clear residual flips.
        const rotations = ((360 - current.rotation) / 90) % 4;
        for (let i = 0; i < rotations; i++) {
          sequence.push(IMAGE_TRANSFORM_ACTIONS.ROTATE_CW);
        }
        // After clearing rotation, the flip state is unchanged.
        if (current.flipH) {
          sequence.push(IMAGE_TRANSFORM_ACTIONS.FLIP_H);
        }
        if (current.flipV) {
          sequence.push(IMAGE_TRANSFORM_ACTIONS.FLIP_V);
        }
      } else {
        target = composeTransform(current, action);
        sequence.push(action);
      }
      // Rebake first so a failure (e.g. CORS) doesn't leave the
      // annotations in a half-transformed state.
      let nextUrl = null;
      if (!isIdentityTransform(target)) {
        const original = await this._loadOriginalImageElement(imageIndex);
        const rebaked = await applyTransformToImage(original, target);
        nextUrl = rebaked.src;
      }
      // Apply the incremental coordinate transforms.
      let bundle = this._snapshotCurrentAnnotations();
      for (const step of sequence) {
        bundle = transformAnnotationPercentages(bundle, step);
      }
      // Commit. The tracked-field write order matters only insofar as
      // _imageTransform should reflect the new state before
      // effectiveImageUrl re-reads (which happens on the next render).
      this._restoreAnnotationsFromSnapshot(bundle);
      this._imageTransform = target;
      const nextMap = new Map(this._transformedImageUrls);
      if (nextUrl) {
        nextMap.set(imageIndex, nextUrl);
      } else {
        nextMap.delete(imageIndex);
      }
      this._transformedImageUrls = nextMap;
      if (debug) {
        // eslint-disable-next-line no-console
        console.info("[npn-critique-reply] image-transform", {
          action,
          imageIndex,
          target,
          steps: sequence.length,
        });
      }
    } catch (e) {
      if (debug) {
        // eslint-disable-next-line no-console
        console.warn("[npn-critique-reply] image-transform failed", e);
      }
    } finally {
      this._imageTransformApplying = false;
      this._closeRotateMenu();
      this._closeFlipMenu();
    }
  }

  // Per-image transform read for payload builders. Returns the
  // active image's transform if the supplied index matches the
  // currently displayed image (tracked state is freshest there);
  // otherwise reads from the snapshot map. Identity collapses to
  // null so callers can omit the field.
  _imageTransformForIndex(imageIndex) {
    const t =
      imageIndex === this._selectedImageIndex
        ? this._imageTransform
        : this._imageTransformsByImageIndex.get(imageIndex);
    if (!t || isIdentityTransform(t)) {
      return null;
    }
    return normalizeTransform(t);
  }

  // Build the `image_transforms_by_image` draft field. Walks the
  // same index set the annotations map uses so the draft can re-mount
  // each image with its saved orientation. Identity transforms are
  // omitted so the map stays compact.
  _collectImageTransformsByImage(orderedIndices) {
    const out = {};
    for (const idx of orderedIndices) {
      const t = this._imageTransformForIndex(idx);
      if (t) {
        out[String(idx)] = t;
      }
    }
    return out;
  }

  // Per-image notes map for the draft payload: { "0": "...", ... }.
  // The active image's notes were just snapshotted into the map, so we
  // read straight from cold storage. Blank entries are skipped; the
  // server normalizer also drops blanks defensively.
  _collectImageNotesByImage() {
    const out = {};
    for (const [idx, text] of this._imageNotesByImageIndex) {
      if (typeof text === "string" && text.trim().length > 0) {
        out[String(idx)] = this._uploads.withoutPlaceholders(text);
      }
    }
    return out;
  }

  // Reset-disabled state for the menu button. The reset row is greyed
  // out when there's nothing to undo so a click on it doesn't churn.
  get _resetTransformDisabled() {
    return isIdentityTransform(this._imageTransform);
  }

  @action
  selectVersion(key) {
    if (key === this.selectedVersionKey) {
      return;
    }
    // All visual annotations (pins, crop, eye path) are anchored to the
    // current image's pixel space. Warn the critic if any exist;
    // confirm wipes all of them. Cancelling keeps the current version
    // and annotations untouched.
    if (this.hasVisualAnnotations) {
      this.dialog.confirm({
        message: i18n(
          "npn_critique_reply.visual_notes.confirm_clear_all_on_switch"
        ),
        confirmButtonLabel: "npn_critique_reply.visual_notes.switch_and_clear",
        didConfirm: () => this._switchVersion(key),
      });
      return;
    }
    this._switchVersion(key);
  }

  _switchVersion(key) {
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] select-version", {
        topicId: this.topic?.id,
        key,
        clearedNotes: this.notes.length,
        clearedCrop: !!this.crop,
        clearedEyePath: this.hasEyePath,
      });
    }
    this._selectedVersionKey = key;
    // Always reset annotations — they're tied to the previous image's
    // pixel layout. The textarea (including [N] lines and any starter
    // text from the crop or eye-path tools) is intentionally left
    // alone per spec. Shared with the submission-image switch flow.
    this._resetAnnotationsForImageSwitch();
  }

  // -- Visual Notes ------------------------------------------------------

  get visualNotesAvailable() {
    if (!this.siteSettings.npn_critique_reply_visual_notes_enabled) {
      return false;
    }
    if (!this.hasImage) {
      return false;
    }
    return !!this.currentUser?.npn_critique_reply_can_use_visual_notes;
  }

  // Convenience getters so existing toolbar branches still read well.
  get noteMode() {
    return this.visualMode === "numbered_notes";
  }
  get cropMode() {
    return this.visualMode === "crop_suggestion";
  }
  get eyePathMode() {
    return this.visualMode === "eye_path";
  }
  get attentionPullMode() {
    return this.visualMode === "attention_pull";
  }
  get strongAreaMode() {
    return this.visualMode === "strong_area";
  }
  get directionArrowMode() {
    return this.visualMode === "direction_arrow";
  }
  get relationshipArrowMode() {
    return this.visualMode === "relationship_arrow";
  }

  // Unified contextual help line for the visual tools. Replaces the
  // per-mode inline hints that used to sit inside each tool's
  // secondary-toolbar branch. Beta feedback: testers wanted ONE
  // consistent place that explains what the current tool / sub-tool
  // does, updating as they pick things. Order matters here — sub-tool
  // states are checked before the parent tool so Eye Path / Area /
  // Crop sub-mode copy takes precedence over the generic tool copy.
  get activeToolHelpText() {
    // Retrace is a transient sub-action; same hint applies whether
    // it's an attention pull or a strong area being retraced.
    if (this.retracingAttentionPullId || this.retracingStrongAreaId) {
      return i18n("npn_critique_reply.visual_notes.tools_help.retrace");
    }
    if (this.eyePathMode) {
      if (this.eyePathInteractionMode === "points") {
        return i18n(
          "npn_critique_reply.visual_notes.tools_help.eye_path_points"
        );
      }
      if (this.eyePathInteractionMode === "stroke") {
        return i18n(
          "npn_critique_reply.visual_notes.tools_help.eye_path_stroke"
        );
      }
      return i18n("npn_critique_reply.visual_notes.tools_help.eye_path");
    }
    if (this.attentionPullMode || this.strongAreaMode) {
      if (this.areaShapeMode === "oval") {
        return i18n("npn_critique_reply.visual_notes.tools_help.area_oval");
      }
      if (this.areaShapeMode === "rectangle") {
        return i18n(
          "npn_critique_reply.visual_notes.tools_help.area_rectangle"
        );
      }
      if (this.areaShapeMode === "path") {
        return i18n("npn_critique_reply.visual_notes.tools_help.area_draw");
      }
      return i18n("npn_critique_reply.visual_notes.tools_help.area");
    }
    if (this.cropMode) {
      const ratio = this.cropAspectRatio;
      if (!ratio || ratio === "free") {
        return i18n("npn_critique_reply.visual_notes.tools_help.crop_free");
      }
      // Named ratio (e.g. 4:5) — drop the ratio name into the copy so
      // the help line tells the user exactly what they're about to
      // draw.
      return i18n(
        "npn_critique_reply.visual_notes.tools_help.crop_named_ratio",
        { ratio }
      );
    }
    if (this.noteMode) {
      return i18n("npn_critique_reply.visual_notes.tools_help.notes");
    }
    if (this.directionArrowMode) {
      return i18n("npn_critique_reply.visual_notes.tools_help.arrow");
    }
    if (this.relationshipArrowMode) {
      return i18n("npn_critique_reply.visual_notes.tools_help.relationship");
    }
    return i18n("npn_critique_reply.visual_notes.tools_help.default");
  }

  @action
  toggleNoteMode() {
    this._setVisualMode(this.noteMode ? null : "numbered_notes");
  }

  @action
  toggleCropMode() {
    this._setVisualMode(this.cropMode ? null : "crop_suggestion");
  }

  @action
  toggleEyePathMode() {
    this._setVisualMode(this.eyePathMode ? null : "eye_path");
  }

  @action
  toggleAttentionPullMode() {
    this._setVisualMode(this.attentionPullMode ? null : "attention_pull");
  }

  @action
  toggleStrongAreaMode() {
    this._setVisualMode(this.strongAreaMode ? null : "strong_area");
  }

  @action
  toggleDirectionArrowMode() {
    this._setVisualMode(
      this.directionArrowMode ? null : "direction_arrow"
    );
  }

  @action
  toggleRelationshipArrowMode() {
    this._setVisualMode(
      this.relationshipArrowMode ? null : "relationship_arrow"
    );
  }

  // Label for the "Finish <tool>" completion button shown in the sub-tool
  // row, or null when no completable tool is active. The toolbar toggle
  // keeps the tool's own label while active, so this is the explicit exit.
  // Eye Path has its own Finish button (inside its block), so it's omitted
  // here. Exactly one tool is active at a time.
  get activeVisualToolFinishLabel() {
    let key = null;
    if (this.noteMode) {
      key = "note_finish";
    } else if (this.cropMode) {
      key = "crop_finish";
    } else if (this.attentionPullMode) {
      key = "area_note_finish";
    } else if (this.strongAreaMode) {
      key = "strong_area_finish";
    } else if (this.directionArrowMode) {
      key = "direction_arrow_finish";
    } else if (this.relationshipArrowMode) {
      key = "relationship_arrow_finish";
    }
    return key ? i18n(`npn_critique_reply.visual_notes.${key}`) : null;
  }

  @action
  finishActiveVisualTool() {
    // Exit whatever tool is active (its annotations are preserved) — the
    // same thing toggling the active tool off does, mirroring Eye Path.
    this._setVisualMode(null);
  }

  _setVisualMode(mode) {
    if (mode === this.visualMode) {
      return;
    }
    // Leaving numbered-notes mode while a popover is open is treated
    // as Skip — append the bare marker so the critic doesn't lose
    // the visual/written connection on the pin they just placed.
    if (this.pendingPin && mode !== "numbered_notes") {
      this._appendPinMarker(this.pendingPin.number, "");
      this.pendingPin = null;
      this.pendingPinNoteText = "";
    }
    // Leaving attention_pull mode dismisses its popover (Skip-equivalent
    // — no text appended). Same for strong_area and eye_path modes.
    if (this.pendingAttentionPullPopover && mode !== "attention_pull") {
      this.pendingAttentionPullPopover = null;
      this.pendingAttentionPullPopoverText = "";
    }
    if (this.pendingStrongAreaPopover && mode !== "strong_area") {
      this.pendingStrongAreaPopover = null;
      this.pendingStrongAreaPopoverText = "";
    }
    if (this.pendingEyePathPopover && mode !== "eye_path") {
      // Leaving the tool with the describe popover still open = implicit
      // Skip: keep the path but unlabeled (no [E#]), matching the Skip
      // button. Previously the path kept its auto-assigned label, so a
      // tool switch silently left a numbered note behind.
      const path = this.activeEyePath ?? this.selectedEyePath;
      if (path?.id) {
        this.eyePaths = this.eyePaths.map((p) =>
          p.id === path.id ? { ...p, label: "" } : p
        );
      }
      this.pendingEyePathPopover = null;
      this.pendingEyePathPopoverText = "";
    }
    if (this.pendingCropPopover && mode !== "crop_suggestion") {
      this.pendingCropPopover = null;
      this.pendingCropPopoverText = "";
    }
    if (
      this.pendingDirectionArrowPopover &&
      mode !== "direction_arrow"
    ) {
      // Implicit Skip — keep the arrow but unlabeled (no [D#]).
      const { id } = this.pendingDirectionArrowPopover;
      this.directionArrows = this.directionArrows.map((a) =>
        a.id === id ? { ...a, label: "" } : a
      );
      this.pendingDirectionArrowPopover = null;
      this.pendingDirectionArrowPopoverText = "";
    }
    if (
      this.pendingRelationshipArrowPopover &&
      mode !== "relationship_arrow"
    ) {
      // Implicit Skip — keep the arrow but unlabeled (no [R#]).
      const { id } = this.pendingRelationshipArrowPopover;
      this.relationshipArrows = this.relationshipArrows.map((a) =>
        a.id === id ? { ...a, label: "" } : a
      );
      this.pendingRelationshipArrowPopover = null;
      this.pendingRelationshipArrowPopoverText = "";
    }
    const previousMode = this.visualMode;
    this.visualMode = mode;
    // Switching modes drops any active selection so toolbar context
    // stays in sync with the chosen tool. Existing annotations of all
    // kinds are preserved — only the selection state resets.
    this.selectedPinNumber = null;
    this.cropSelected = false;
    this.selectedEyePathId = null;
    this.selectedAttentionPullId = null;
    this.selectedStrongAreaId = null;
    this.selectedDirectionArrowId = null;
    this.selectedRelationshipArrowId = null;
    // Cancel any in-flight retrace — the marker it targeted is now
    // unselected (and the new tool may not even support retrace).
    this.retracingAttentionPullId = null;
    this.retracingStrongAreaId = null;
    // Eye-path session tracking. A path session ends when its
    // description popover is dismissed (Confirm or Skip) or when the
    // user leaves eye_path mode — at that point the next click /
    // drag begins a new path. Stroke mode commits a whole path per
    // drag, so the popover opens immediately and dismissal moves on
    // to the next path. Points mode keeps the session open across
    // clicks; dismissing the popover finalises the current path.
    // Re-entering eye_path mode also resets the session pointer.
    if (mode === "eye_path" && previousMode !== "eye_path") {
      this._activeEyePathId = null;
      this._eyePathStarterInserted = false;
      // Enter ready-to-draw only when there's nothing to edit yet.
      // If a path already exists, start in the edit sub-state so the
      // user can reshape it; drawing another requires "New eye path".
      this.eyePathCreating = !this.hasEyePath;
    } else if (previousMode === "eye_path" && mode !== "eye_path") {
      this._activeEyePathId = null;
    }
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] set-visual-mode", {
        topicId: this.topic?.id,
        visualMode: this.visualMode,
      });
    }
  }

  @action
  clearNotes() {
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] clear-notes", {
        topicId: this.topic?.id,
        clearedCount: this.notes.length,
      });
    }
    // Per spec: clearing pins does NOT alter the textarea. Critics can
    // edit/remove the [N] lines themselves — auto-removing them would
    // risk eating user-written context attached to those numbers.
    this.notes = [];
    this.selectedPinNumber = null;
    // Any in-flight popover refers to a pin we're about to discard;
    // close without writing anything (the pin will be gone, so the
    // marker would dangle).
    this.pendingPin = null;
    this.pendingPinNoteText = "";
  }

  // Per-pin selection / removal --------------------------------------
  //
  // Click a pin → select it (toggle if clicked again). Selection shows
  // a non-color cue on the pin itself (scale + outer ring) plus a
  // "Remove note N" button in the toolbar. Removing a pin leaves the
  // remaining pins' numbers stable so any prose the critic already
  // wrote against [1], [2], [3]… continues to make sense.

  @action
  selectPin(pin) {
    if (!pin) {
      return;
    }
    // Clicking a shape activates the corresponding tool mode so the
    // user can immediately move / resize / edit it without a separate
    // toolbar click. `_setVisualMode` is a no-op when the mode is
    // already active, and it resets every selection state — we then
    // re-set the one we want below.
    this._setVisualMode("numbered_notes");
    // Selecting a pin deselects all other annotation kinds. The
    // toolbar only ever surfaces one Remove button at a time, so we
    // keep the model in sync across pin / crop / eye path / attention
    // pull / strong area.
    this.cropSelected = false;
    this.selectedEyePathId = null;
    this.selectedAttentionPullId = null;
    this.selectedStrongAreaId = null;
    this.selectedDirectionArrowId = null;
    this.selectedRelationshipArrowId = null;
    if (this.selectedPinNumber === pin.number) {
      this.selectedPinNumber = null;
    } else {
      this.selectedPinNumber = pin.number;
    }
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] select-pin", {
        topicId: this.topic?.id,
        number: pin.number,
        selected: this.selectedPinNumber,
      });
    }
  }

  // ---- Crop ------------------------------------------------------------

  @action
  addCrop(xPct, yPct, widthPct, heightPct) {
    if (this.visualMode !== "crop_suggestion") {
      return;
    }
    if (this.crop) {
      // Stage shouldn't emit add events when crop already exists, but
      // belt-and-braces here.
      return;
    }
    // Numbered crop labels kick in only when 2+ crops exist across
    // the whole critique. Singles stay as "[Crop]" (legacy
    // aesthetic). On the 1→2 transition we retroactively label the
    // existing crop "Crop 1" — both its stored label and the
    // textarea token it left behind — and assign "Crop 2" to the
    // new one. Beyond that, each new crop is "Crop {existing+1}".
    const existingCropCount = this._cropCountAcrossImages();
    let cropLabel = null;
    if (existingCropCount === 1) {
      this._retroactivelyLabelFirstCrop();
      cropLabel = "Crop 2";
    } else if (existingCropCount >= 2) {
      cropLabel = `Crop ${existingCropCount + 1}`;
    }
    // Tie the crop's id to the active image's index so two images
    // each carrying a crop don't both arrive at the server as
    // `crop_1` — the server's seen-id dedupe would drop the second
    // one and the cooked post would lose Crop 2. Image 0's crop is
    // still `crop_1` (matching the legacy single-image case).
    this.crop = {
      id: `crop_${this._selectedImageIndex + 1}`,
      label: cropLabel,
      xPct,
      yPct,
      widthPct,
      heightPct,
      aspectRatio: this.cropAspectRatio,
    };
    // Auto-select on placement so the Transformer mounts immediately
    // and the user can move/resize without an extra click.
    this.cropSelected = true;
    this.selectedPinNumber = null;

    // Open the description popover anchored at the centre of the new
    // crop. Mirrors the attention-pull / strong-area / arrow flow:
    // user types optional text → confirm → `[CROP] {text}` appended.
    // Skip closes without writing anything (the styled [CROP] pill
    // in the cooked post acts as the marker by itself if the user
    // doesn't type a description).
    //
    // If a stale popover from a previous crop is still open, treat
    // this new add as implicit Skip on it.
    if (this.pendingCropPopover) {
      this.pendingCropPopover = null;
      this.pendingCropPopoverText = "";
    }
    this.pendingCropPopover = {
      anchorXPct: xPct + widthPct / 2,
      anchorYPct: yPct + heightPct / 2,
    };
    this.pendingCropPopoverText = "";

    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] add-crop", {
        topicId: this.topic?.id,
        crop: this.crop,
      });
    }
  }

  @action
  selectCrop() {
    if (!this.crop) {
      return;
    }
    // Clicking a shape activates the corresponding tool mode (see
    // selectPin for rationale). `_setVisualMode` resets every
    // selection — we re-set ours below.
    this._setVisualMode("crop_suggestion");
    this.selectedPinNumber = null;
    this.selectedEyePathId = null;
    this.selectedAttentionPullId = null;
    this.selectedStrongAreaId = null;
    this.selectedDirectionArrowId = null;
    this.selectedRelationshipArrowId = null;
    this.cropSelected = !this.cropSelected;
  }

  // Fired by the Konva stage on dragend / transformend. Updates the
  // crop's coordinates without changing identity (id / aspectRatio).
  // The next stage.update() call sees identical coords and skips the
  // re-render — see sameCrop() in the stage module.
  @action
  updateCrop(xPct, yPct, widthPct, heightPct) {
    if (!this.crop) {
      return;
    }
    this.crop = {
      ...this.crop,
      xPct,
      yPct,
      widthPct,
      heightPct,
    };
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] update-crop", {
        topicId: this.topic?.id,
        crop: this.crop,
      });
    }
  }

  // ---- Crop aspect ratio ----------------------------------------------

  // Order matches the toolbar layout: Free, square, then portrait/
  // landscape pairs grouped together (2:3 ↔ 3:2, 4:5 ↔ 5:4),
  // ending with wide. Keys must match ASPECT_RATIO_VALUES in the
  // Konva stage.
  cropRatioOptions = [
    "free",
    "1:1",
    "2:3",
    "3:2",
    "4:5",
    "5:4",
    "16:9",
  ];

  @action
  setCropAspectRatio(ratio) {
    if (this.cropAspectRatio === ratio) {
      return;
    }
    this.cropAspectRatio = ratio;
    // Keep the schema's aspect_ratio field on the active crop in sync.
    // The Konva stage will see the new ratio in its next `update()`
    // call and snap the geometry — its onUpdateCrop callback will
    // then bring x/y/width/height back through `updateCrop`.
    if (this.crop) {
      this.crop = { ...this.crop, aspectRatio: ratio };
    }
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] set-crop-aspect-ratio", {
        topicId: this.topic?.id,
        aspectRatio: ratio,
      });
    }
  }

  @action
  clearCrop() {
    if (!this.crop) {
      return;
    }
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] clear-crop", {
        topicId: this.topic?.id,
      });
    }
    this.crop = null;
    this.cropSelected = false;
    // Textarea text stays; the critic decides if they want to edit it.
  }

  @action
  replaceCrop() {
    // Same effect as Clear, but keeps the modal in crop mode so the
    // critic can immediately drag a new rectangle.
    this.clearCrop();
    this._setVisualMode("crop_suggestion");
  }

  // ---- Eye path / Visual Flow ----------------------------------------

  // Commit a multi-point eye-path in one state mutation. Used by the
  // drag-to-trace gesture in the Konva stage: the stage samples many
  // points during a single pointer drag and hands them all to this
  // action on pointerup. Calling addEyePathPoint N times would also
  // work but would trigger N tracked-state reflows; this path is one
  // update for the whole shape.
  //
  // Stroke is a one-shot gesture: each drag commits a complete path,
  // immediately clears the active-session pointer, and opens the
  // description popover. Dismissing the popover ends the path session
  // so the next gesture (in either mode) starts a brand-new path.
  //
  // Caps + dedup happen here so the stage stays dumb:
  //   • bail when at MAX_EYE_PATH_COUNT (no more paths allowed)
  //   • truncate to MAX_EYE_PATH_POINTS (40, per schema)
  //   • require ≥ 2 points (a single-point "drag" falls back to
  //     a regular click via addEyePathPoint instead)
  @action
  commitEyePath(points) {
    if (this.visualMode !== "eye_path") {
      return;
    }
    if (!Array.isArray(points) || points.length < 2) {
      return;
    }
    if (this.eyePathsAtMax) {
      return;
    }

    const trimmed = points.slice(0, MAX_EYE_PATH_POINTS).map((p, i) => ({
      number: i + 1,
      xPct: p.xPct,
      yPct: p.yPct,
    }));

    // Eye-path id/label are both global across all submission images.
    // Without the global id, two images would each get `eye_path_1`
    // and the server's seen-id dedupe would drop the second path
    // from the stored payload — the cooked post would then have no
    // label for [E2] and the badge decorator would leave it as
    // plain text.
    const newId = nextEyePathId(
      this._allAnnotationsAcrossImages("eyePaths").map((p) => p.id)
    );
    const newLabel = nextEyePathLabel(this._allLabelsAcrossImages("eyePaths"));
    // commitEyePath fires from drag-to-trace → always a stroke path
    // regardless of the toggle. The toggle position is the user's
    // intent for the NEXT interaction; this callback comes from an
    // interaction that already completed in stroke form.
    const newPath = {
      id: newId,
      label: newLabel,
      mode: "stroke",
      points: trimmed,
    };

    this.eyePaths = [...this.eyePaths, newPath];
    // Stroke is a one-shot gesture — the drag IS the whole path. Clear
    // the active-session pointer immediately so the next gesture (in
    // either mode) starts a new path. Selection still points at the
    // just-committed path so the popover's `selectedEyePath` fallback
    // attaches noteText to the right shape.
    this._activeEyePathId = null;
    this.selectedEyePathId = newId;
    // One path per gesture: leave the create sub-state so the path is
    // finished. Its waypoints become draggable and the curve becomes
    // selectable; the next empty-canvas press no longer spawns a
    // second path. Drawing another requires the "New eye path" action.
    this.eyePathCreating = false;

    // Same description popover trigger the click flow uses — opens
    // at the end of the just-drawn path so the user can label it.
    // Anchored to the path's last point.
    const last = trimmed[trimmed.length - 1];
    this.pendingEyePathPopover = {
      anchorXPct: last.xPct,
      anchorYPct: last.yPct,
    };
    this.pendingEyePathPopoverText = "";
    this._eyePathStarterInserted = true;
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] commit-eye-path", {
        topicId: this.topic?.id,
        pathId: newId,
        pointCount: trimmed.length,
      });
    }
  }

  @action
  addEyePathPoint(xPct, yPct) {
    if (this.visualMode !== "eye_path") {
      return;
    }

    let activePath = this.activeEyePath;

    // No active path yet in this mode-entry session — start one. Cap
    // enforced here as well as in the normalizer so the user can't
    // build past the limit on the client even if some bug let the
    // tool stay enabled.
    if (!activePath) {
      if (this.eyePathsAtMax) {
        if (this.siteSettings.npn_critique_reply_debug_enabled) {
          // eslint-disable-next-line no-console
          console.info("[npn-critique-reply] add-eye-path-point at cap", {
            topicId: this.topic?.id,
            existing: this.eyePathCount,
            cap: MAX_EYE_PATH_COUNT,
          });
        }
        return;
      }
      // Same global id/label rule as the stroke commit path above.
      const newId = nextEyePathId(
        this._allAnnotationsAcrossImages("eyePaths").map((p) => p.id)
      );
      const newLabel = nextEyePathLabel(
        this._allLabelsAcrossImages("eyePaths")
      );
      // Click-to-add → tag as Points. In Stroke mode the Konva stage
      // shouldn't fire this callback at all (short presses are
      // dropped); defensive tag here in case it does.
      activePath = {
        id: newId,
        label: newLabel,
        mode: "points",
        points: [],
      };
      this.eyePaths = [...this.eyePaths, activePath];
      this._activeEyePathId = newId;
      this.selectedEyePathId = newId;
    }

    const currentPoints = activePath.points ?? [];
    if (currentPoints.length >= MAX_EYE_PATH_POINTS) {
      return;
    }
    const nextNumber = currentPoints.length + 1;
    const newPoints = [...currentPoints, { number: nextNumber, xPct, yPct }];

    this.eyePaths = this.eyePaths.map((p) =>
      p.id === this._activeEyePathId ? { ...p, points: newPoints } : p
    );

    // Open the description popover once per session, anchored at the
    // second point (the moment the path becomes "meaningful" — it
    // has a direction). _eyePathStarterInserted is reset whenever
    // the user enters eye_path mode, so each session gets exactly
    // one prompt.
    if (newPoints.length === 2 && !this._eyePathStarterInserted) {
      this._eyePathStarterInserted = true;
      this.pendingEyePathPopover = {
        anchorXPct: xPct,
        anchorYPct: yPct,
      };
      this.pendingEyePathPopoverText = "";
    }
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] add-eye-path-point", {
        topicId: this.topic?.id,
        pathId: this._activeEyePathId,
        number: nextNumber,
        xPct,
        yPct,
        starterInsertedThisSession: this._eyePathStarterInserted,
      });
    }
  }

  // Fired by the Konva stage on per-point dragend. Updates the
  // matching point's coords without changing its number. The stage
  // updates its own closure-cached path BEFORE invoking this
  // callback, so the next sync sees identical values and skips a
  // redundant re-render.
  @action
  moveEyePathPoint(pathId, number, xPct, yPct) {
    if (!pathId || number == null) {
      return;
    }
    this.eyePaths = this.eyePaths.map((p) =>
      p.id === pathId
        ? {
            ...p,
            points: (p.points ?? []).map((pt) =>
              pt.number === number ? { ...pt, xPct, yPct } : pt
            ),
          }
        : p
    );
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] move-eye-path-point", {
        topicId: this.topic?.id,
        pathId,
        number,
        xPct,
        yPct,
      });
    }
  }

  // Toolbar "Remove last point" — operates on the path the user is
  // focused on (the active session path during construction, or the
  // selected path otherwise). If removing the last point would empty
  // the path, drop it from the eyePaths array entirely.
  @action
  removeLastEyePathPoint() {
    const targetPath = this.focusedEyePath;
    if (!targetPath) {
      return;
    }
    const targetId = targetPath.id;
    const current = targetPath.points ?? [];
    if (current.length === 0) {
      return;
    }
    const next = current.slice(0, -1);
    if (next.length === 0) {
      this.eyePaths = this.eyePaths.filter((p) => p.id !== targetId);
      if (this.selectedEyePathId === targetId) {
        this.selectedEyePathId = null;
      }
      if (this._activeEyePathId === targetId) {
        this._activeEyePathId = null;
      }
      if (this.eyePaths.length === 0) {
        this.eyePathCreating = true;
      }
      // Popover only ever anchored to the path currently being built;
      // if we just removed THAT path, clear the popover too.
      this.pendingEyePathPopover = null;
      this.pendingEyePathPopoverText = "";
    } else {
      this.eyePaths = this.eyePaths.map((p) =>
        p.id === targetId ? { ...p, points: next } : p
      );
    }
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] remove-last-eye-path-point", {
        topicId: this.topic?.id,
        pathId: targetId,
        remaining: next.length,
      });
    }
  }

  // Drop the path with the given id. Used by the a11y list's per-row
  // Remove button (one row per path with multi-path support).
  @action
  removeEyePathById(pathId) {
    if (!pathId) {
      return;
    }
    if (!this.eyePaths.some((p) => p.id === pathId)) {
      return;
    }
    this.eyePaths = this.eyePaths.filter((p) => p.id !== pathId);
    if (this.selectedEyePathId === pathId) {
      this.selectedEyePathId = null;
    }
    if (this._activeEyePathId === pathId) {
      this._activeEyePathId = null;
      this._eyePathStarterInserted = false;
    }
    if (this.eyePaths.length === 0) {
      this.eyePathCreating = true;
    }
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] remove-eye-path-by-id", {
        topicId: this.topic?.id,
        pathId,
      });
    }
  }

  // Toolbar "Remove selected path" — drops the selected path entirely.
  // Mirrors the per-pin / per-attention-pull remove pattern. Returns
  // the modal to "no eye-path selected" state without leaving
  // eye_path mode (so the user can start another path immediately).
  @action
  removeSelectedEyePath() {
    const targetId = this.selectedEyePathId ?? this._activeEyePathId;
    if (!targetId) {
      return;
    }
    this.eyePaths = this.eyePaths.filter((p) => p.id !== targetId);
    if (this.selectedEyePathId === targetId) {
      this.selectedEyePathId = null;
    }
    if (this._activeEyePathId === targetId) {
      this._activeEyePathId = null;
      this._eyePathStarterInserted = false;
    }
    // If that was the last path, re-arm create so the user can draw
    // again without first pressing "New eye path".
    if (this.eyePaths.length === 0) {
      this.eyePathCreating = true;
    }
    this.pendingEyePathPopover = null;
    this.pendingEyePathPopoverText = "";
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] remove-eye-path", {
        topicId: this.topic?.id,
        pathId: targetId,
      });
    }
  }

  // Click on a path (curve hit-zone or waypoint dot). Toggles
  // selection: clicking the currently-selected path deselects it,
  // clicking a different path swaps selection to it. Also switches
  // tool mode to eye_path so the toolbar shows path-specific
  // controls (matches the pattern other annotation selects use).
  @action
  selectEyePath(pathId) {
    if (!pathId) {
      return;
    }
    if (!this.eyePaths.some((p) => p.id === pathId)) {
      return;
    }
    this._setVisualMode("eye_path");
    // Mirror the cross-kind selection mutex.
    this.selectedPinNumber = null;
    this.cropSelected = false;
    this.selectedAttentionPullId = null;
    this.selectedStrongAreaId = null;
    this.selectedDirectionArrowId = null;
    this.selectedRelationshipArrowId = null;
    // Selecting an EXISTING path takes over from the active session
    // — the next click on empty stage should still start a new path
    // (active session = null), which preserves the user's expectation
    // that selection ≠ extension.
    this._activeEyePathId = null;
    this.selectedEyePathId =
      this.selectedEyePathId === pathId ? null : pathId;
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] select-eye-path", {
        topicId: this.topic?.id,
        pathId,
        selected: this.selectedEyePathId,
      });
    }
  }

  // Toolbar "New eye path" — explicit "I'm done with the current
  // path, start another one without toggling the tool off and on."
  // Resets only the session pointers; existing paths stay drawn and
  // selectable. The next click on empty stage will create a new
  // path (same path as the first-click-of-a-fresh-mode-entry flow).
  //
  // Also dismisses any open description popover as Skip-equivalent
  // — the popover anchors to the path the user is about to leave
  // behind, so it would otherwise read as "describe this path"
  // when the user has already moved on.
  @action
  startNewEyePath() {
    if (this.visualMode !== "eye_path") {
      return;
    }
    if (this.eyePathsAtMax) {
      return;
    }
    this._activeEyePathId = null;
    this._eyePathStarterInserted = false;
    this.selectedEyePathId = null;
    // Re-arm the create sub-state — the next empty-canvas gesture
    // draws a fresh path again.
    this.eyePathCreating = true;
    if (this.pendingEyePathPopover) {
      this.pendingEyePathPopover = null;
      this.pendingEyePathPopoverText = "";
    }
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] start-new-eye-path", {
        topicId: this.topic?.id,
        existing: this.eyePathCount,
      });
    }
  }

  // Toolbar "Clear all paths" — wipes every eye path. Distinct from
  // removeSelectedEyePath which only drops the focused one.
  @action
  clearEyePath() {
    if (this.eyePaths.length === 0) {
      return;
    }
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] clear-eye-path", {
        topicId: this.topic?.id,
        cleared: this.eyePaths.length,
      });
    }
    this.eyePaths = [];
    this.selectedEyePathId = null;
    this._activeEyePathId = null;
    this._eyePathStarterInserted = false;
    // Nothing left to edit — re-arm the create sub-state so the next
    // gesture draws again.
    this.eyePathCreating = true;
    this.pendingEyePathPopover = null;
    this.pendingEyePathPopoverText = "";
    // Textarea text stays; the critic decides if they want to edit
    // the starter line they wrote against.
  }

  // ---- Attention Pull ------------------------------------------------

  // Fired by the Konva stage on a drag-release in attention_pull mode.
  // Creates a new marker (silently dropping drags below the schema's
  // tiny-marker floor — the stage also enforces this). On the FIRST
  // attention pull of the session, inserts a single textarea starter
  // — never re-inserted for additional markers.
  @action
  setAreaShapeMode(mode) {
    if (mode !== "oval" && mode !== "path" && mode !== "rectangle") {
      return;
    }
    this.areaShapeMode = mode;
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] area-shape-mode", { mode });
    }
  }

  // Eye Path mode toggle (Stroke / Points). Switching mid-session
  // doesn't touch existing paths — already-committed paths keep
  // their stored `mode`. The next new path takes the freshly-
  // selected mode.
  @action
  setEyePathInteractionMode(mode) {
    if (mode !== "stroke" && mode !== "points") {
      return;
    }
    this.eyePathInteractionMode = mode;
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] eye-path-mode", { mode });
    }
  }

  // Path-shape commit for Attention. The Konva stage samples + DP-
  // simplifies during drag and hands us the trimmed point array on
  // release. Geometry stored alongside the existing ellipse pulls;
  // a `shape: "path"` discriminator marks the new variant so the
  // renderer + exporter + server normalizer can branch correctly.
  @action
  addAttentionPullPath(points) {
    if (this.visualMode !== "attention_pull") {
      return;
    }
    if (this.attentionPullsAtMax) {
      return;
    }
    if (!Array.isArray(points) || points.length < 4) {
      return;
    }
    if (this.pendingAttentionPullPopover) {
      this.pendingAttentionPullPopover = null;
      this.pendingAttentionPullPopoverText = "";
    }
    this._attentionPullIdCounter += 1;
    const id = `attention_pull_${this._attentionPullIdCounter}`;
    // Area labels (A1, A2, ...) are global across submission images.
    const label = nextAttentionPullLabel(
      this._allLabelsAcrossImages("attentionPulls")
    );
    // Bounding box for popover anchoring + note placement
    const xs = points.map((p) => p.xPct);
    const ys = points.map((p) => p.yPct);
    const minX = Math.min(...xs);
    const maxX = Math.max(...xs);
    const minY = Math.min(...ys);
    const maxY = Math.max(...ys);

    const newPull = {
      id,
      label,
      shape: "path",
      points: points.map((p) => ({ xPct: p.xPct, yPct: p.yPct })),
    };
    this.attentionPulls = [...this.attentionPulls, newPull];
    this.selectedAttentionPullId = id;
    this.selectedPinNumber = null;
    this.cropSelected = false;
    this.selectedEyePathId = null;

    this.pendingAttentionPullPopover = {
      id,
      anchorXPct: (minX + maxX) / 2,
      anchorYPct: (minY + maxY) / 2,
    };
    this.pendingAttentionPullPopoverText = "";

    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] add-attention-pull-path", {
        topicId: this.topic?.id,
        id,
        pointCount: newPull.points.length,
      });
    }
  }

  @action
  addAttentionPull(xPct, yPct, widthPct, heightPct) {
    if (this.visualMode !== "attention_pull") {
      return;
    }
    if (this.attentionPullsAtMax) {
      return;
    }
    // If a popover is still open for a previous pull, treat the new
    // creation as an implicit Skip on it — same idea as the pin
    // popover. Keeps the rapid-place workflow viable.
    if (this.pendingAttentionPullPopover) {
      this.pendingAttentionPullPopover = null;
      this.pendingAttentionPullPopoverText = "";
    }
    this._attentionPullIdCounter += 1;
    const id = `attention_pull_${this._attentionPullIdCounter}`;
    // Area labels (A1, A2, ...) are global across submission images.
    const label = nextAttentionPullLabel(
      this._allLabelsAcrossImages("attentionPulls")
    );
    const newPull = { id, label, xPct, yPct, widthPct, heightPct };
    // The stage reports the same dragged box for Oval and Rectangle;
    // the active shape decides which one it becomes. Ovals stay
    // untagged (the long-standing in-memory model).
    if (this.areaShapeMode === "rectangle") {
      newPull.shape = "rectangle";
    }
    this.attentionPulls = [...this.attentionPulls, newPull];
    // Newly-placed marker is implicitly the "active" one — mirror
    // the crop pattern of auto-select-on-place so the toolbar's
    // Remove button is immediately available.
    this.selectedAttentionPullId = id;
    this.selectedPinNumber = null;
    this.cropSelected = false;
    this.selectedEyePathId = null;

    // No textarea write on marker creation — only on Add note (the
    // popover writes "[A_N] <user text>"). Skip leaves the textarea
    // alone, since auto-inserting filler "because..." reads as
    // prescriptive and the critic may not want a textarea line for
    // every marker they place.
    //
    // Open the inline note popover, anchored to the ellipse's center.
    // Move/resize is suppressed via attentionPullEditEnabled while
    // it's open (see the corresponding getter).
    this.pendingAttentionPullPopover = {
      id,
      anchorXPct: xPct + widthPct / 2,
      anchorYPct: yPct + heightPct / 2,
    };
    this.pendingAttentionPullPopoverText = "";

    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] add-attention-pull", {
        topicId: this.topic?.id,
        id,
        xPct,
        yPct,
        widthPct,
        heightPct,
        starterInsertedThisSession: this._attentionPullStarterInserted,
      });
    }
  }

  @action
  selectAttentionPull(id) {
    if (!id) {
      return;
    }
    const exists = this.attentionPulls.some((p) => p.id === id);
    if (!exists) {
      return;
    }
    // Clicking a shape activates the corresponding tool mode (see
    // selectPin for rationale).
    this._setVisualMode("attention_pull");
    // Mirror the pin/crop/eye-path/strong-area mutex.
    this.selectedPinNumber = null;
    this.cropSelected = false;
    this.selectedEyePathId = null;
    this.selectedStrongAreaId = null;
    this.selectedDirectionArrowId = null;
    this.selectedRelationshipArrowId = null;
    if (this.selectedAttentionPullId === id) {
      // Clicking the already-selected marker deselects (parallel
      // with pin / crop toggle behavior).
      this.selectedAttentionPullId = null;
    } else {
      this.selectedAttentionPullId = id;
    }
    // Selection change cancels retrace — the user is now interacting
    // with a different marker (or none), so the pending retrace is
    // no longer the intent.
    this.retracingAttentionPullId = null;
    this.retracingStrongAreaId = null;
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] select-attention-pull", {
        topicId: this.topic?.id,
        id,
        selected: this.selectedAttentionPullId,
      });
    }
  }

  @action
  removeSelectedAttentionPull() {
    if (!this.selectedAttentionPullId) {
      return;
    }
    this.removeAttentionPullById(this.selectedAttentionPullId);
  }

  // Direct removal by id — used from the toolbar's "Remove selected"
  // and the a11y annotation list's "Remove" button.
  @action
  removeAttentionPullById(id) {
    if (!id) {
      return;
    }
    this.attentionPulls = this.attentionPulls.filter((p) => p.id !== id);
    if (this.selectedAttentionPullId === id) {
      this.selectedAttentionPullId = null;
    }
    if (this.retracingAttentionPullId === id) {
      this.retracingAttentionPullId = null;
    }
    // Close the popover if it was anchored to the removed marker.
    if (this.pendingAttentionPullPopover?.id === id) {
      this.pendingAttentionPullPopover = null;
      this.pendingAttentionPullPopoverText = "";
    }
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] remove-attention-pull", {
        topicId: this.topic?.id,
        id,
        remaining: this.attentionPulls.length,
      });
    }
  }

  @action
  clearAttentionPulls() {
    if (this.attentionPulls.length === 0) {
      return;
    }
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] clear-attention-pulls", {
        topicId: this.topic?.id,
        clearedCount: this.attentionPulls.length,
      });
    }
    this.attentionPulls = [];
    this.selectedAttentionPullId = null;
    this.retracingAttentionPullId = null;
    this.pendingAttentionPullPopover = null;
    this.pendingAttentionPullPopoverText = "";
    // Textarea text (including the starter) stays — same convention as
    // crop / eye path. Critics own their prose.
  }

  // Fired by the Konva stage on dragend / transformend for a selected
  // attention pull. Updates the marker's geometry without changing
  // its id. The stage updates its closure-cached pull array BEFORE
  // invoking this callback, so the next sync sees identical values
  // and skips a redundant re-render.
  @action
  updateAttentionPull(id, xPct, yPct, widthPct, heightPct) {
    if (!id) {
      return;
    }
    this.attentionPulls = this.attentionPulls.map((p) =>
      p.id === id ? { ...p, xPct, yPct, widthPct, heightPct } : p
    );
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] update-attention-pull", {
        topicId: this.topic?.id,
        id,
        xPct,
        yPct,
        widthPct,
        heightPct,
      });
    }
  }

  // ---- Attention-pull popover ----------------------------------------

  @action
  updatePendingAttentionPullPopoverText(event) {
    this.pendingAttentionPullPopoverText = event?.target?.value ?? "";
  }

  @action
  confirmPendingAttentionPullPopover() {
    if (!this.pendingAttentionPullPopover) {
      return;
    }
    const text = this.pendingAttentionPullPopoverText.trim();
    const { id } = this.pendingAttentionPullPopover;
    const pull = this.attentionPulls.find((p) => p.id === id);
    if (text && pull) {
      // Append only the user's text, prefixed with the [label]
      // reference so the textarea line still connects back to the
      // visual marker. No filler scaffolding.
      const line = i18n(
        "npn_critique_reply.visual_notes.area_note_line_template",
        { label: pull.label, text }
      );
      this._appendToImageNotes(line);
      // Stash on the marker for the a11y list snippet (same as pins).
      this.attentionPulls = this.attentionPulls.map((p) =>
        p.id === id ? { ...p, noteText: text } : p
      );
    }
    this.pendingAttentionPullPopover = null;
    this.pendingAttentionPullPopoverText = "";
  }

  @action
  cancelPendingAttentionPullPopover() {
    if (!this.pendingAttentionPullPopover) {
      return;
    }
    const { id } = this.pendingAttentionPullPopover;
    this.attentionPulls = this.attentionPulls.filter((p) => p.id !== id);
    if (this.selectedAttentionPullId === id) {
      this.selectedAttentionPullId = null;
    }
    this.pendingAttentionPullPopover = null;
    this.pendingAttentionPullPopoverText = "";
  }

  @action
  redrawPendingAttentionPullPopover() {
    this.cancelPendingAttentionPullPopover();
  }

  // ---- Strong Area ----------------------------------------------------

  // Twin of addAttentionPullPath — same shape, different kind/label.
  @action
  addStrongAreaPath(points) {
    if (this.visualMode !== "strong_area") {
      return;
    }
    if (this.strongAreasAtMax) {
      return;
    }
    if (!Array.isArray(points) || points.length < 4) {
      return;
    }
    if (this.pendingStrongAreaPopover) {
      this.pendingStrongAreaPopover = null;
      this.pendingStrongAreaPopoverText = "";
    }
    this._strongAreaIdCounter += 1;
    const id = `strong_area_${this._strongAreaIdCounter}`;
    const label = nextStrongAreaLabel(
      this._allLabelsAcrossImages("strongAreas")
    );
    const xs = points.map((p) => p.xPct);
    const ys = points.map((p) => p.yPct);
    const minX = Math.min(...xs);
    const maxX = Math.max(...xs);
    const minY = Math.min(...ys);
    const maxY = Math.max(...ys);

    const newArea = {
      id,
      label,
      shape: "path",
      points: points.map((p) => ({ xPct: p.xPct, yPct: p.yPct })),
    };
    this.strongAreas = [...this.strongAreas, newArea];
    this.selectedStrongAreaId = id;
    this.selectedPinNumber = null;
    this.cropSelected = false;
    this.selectedEyePathId = null;
    this.selectedAttentionPullId = null;

    this.pendingStrongAreaPopover = {
      id,
      anchorXPct: (minX + maxX) / 2,
      anchorYPct: (minY + maxY) / 2,
    };
    this.pendingStrongAreaPopoverText = "";

    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] add-strong-area-path", {
        topicId: this.topic?.id,
        id,
        pointCount: newArea.points.length,
      });
    }
  }

  // ---- Retrace (path-shape only) -------------------------------------

  // Toggle retrace for the currently-selected Attention Pull. If the
  // selected marker is already being retraced, this acts as a cancel.
  // Only valid when the selected marker has `shape === "path"`; the
  // template only renders the button in that case, but we re-check
  // defensively.
  @action
  toggleRetraceAttentionPull() {
    const pull = this.selectedAttentionPull;
    if (!pull || pull.shape !== "path") {
      return;
    }
    if (this.retracingAttentionPullId === pull.id) {
      this.retracingAttentionPullId = null;
      return;
    }
    this.retracingAttentionPullId = pull.id;
    this.retracingStrongAreaId = null;
  }

  @action
  toggleRetraceStrongArea() {
    const area = this.selectedStrongArea;
    if (!area || area.shape !== "path") {
      return;
    }
    if (this.retracingStrongAreaId === area.id) {
      this.retracingStrongAreaId = null;
      return;
    }
    this.retracingStrongAreaId = area.id;
    this.retracingAttentionPullId = null;
  }

  // Commit a retrace by replacing `points` on the existing marker.
  // The id, label, shape ("path"), and any noteText are preserved so
  // the textarea snippet that references [Aₙ] / [Sₙ] keeps pointing
  // at the same marker. Clears retracing state on success or no-op
  // (too-few points means the drag is treated as cancel).
  @action
  retraceAttentionPullPath(id, points) {
    if (!id || this.retracingAttentionPullId !== id) {
      return;
    }
    if (!Array.isArray(points) || points.length < 4) {
      this.retracingAttentionPullId = null;
      return;
    }
    const target = this.attentionPulls.find((p) => p.id === id);
    if (!target || target.shape !== "path") {
      this.retracingAttentionPullId = null;
      return;
    }
    const nextPoints = points.map((p) => ({ xPct: p.xPct, yPct: p.yPct }));
    this.attentionPulls = this.attentionPulls.map((p) =>
      p.id === id ? { ...p, points: nextPoints } : p
    );
    this.retracingAttentionPullId = null;
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] retrace-attention-pull", {
        topicId: this.topic?.id,
        id,
        pointCount: nextPoints.length,
      });
    }
  }

  @action
  retraceStrongAreaPath(id, points) {
    if (!id || this.retracingStrongAreaId !== id) {
      return;
    }
    if (!Array.isArray(points) || points.length < 4) {
      this.retracingStrongAreaId = null;
      return;
    }
    const target = this.strongAreas.find((p) => p.id === id);
    if (!target || target.shape !== "path") {
      this.retracingStrongAreaId = null;
      return;
    }
    const nextPoints = points.map((p) => ({ xPct: p.xPct, yPct: p.yPct }));
    this.strongAreas = this.strongAreas.map((p) =>
      p.id === id ? { ...p, points: nextPoints } : p
    );
    this.retracingStrongAreaId = null;
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] retrace-strong-area", {
        topicId: this.topic?.id,
        id,
        pointCount: nextPoints.length,
      });
    }
  }

  // Per-vertex edit (path-shape only). Fired by the Konva stage when
  // the user drags a waypoint handle of a selected area path. Area
  // points carry no per-point identity (unlike eye_path), so the
  // target vertex is addressed by array INDEX. The stage already
  // patched its own closure copy before calling back, so the next
  // sync compares equal and skips a redundant re-render.
  @action
  moveAttentionPullPoint(id, index, xPct, yPct) {
    if (!id || index == null) {
      return;
    }
    this.attentionPulls = this.attentionPulls.map((p) =>
      p.id === id && p.shape === "path"
        ? {
            ...p,
            points: (p.points ?? []).map((pt, i) =>
              i === index ? { ...pt, xPct, yPct } : pt
            ),
          }
        : p
    );
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] move-attention-pull-point", {
        topicId: this.topic?.id,
        id,
        index,
        xPct,
        yPct,
      });
    }
  }

  @action
  moveStrongAreaPoint(id, index, xPct, yPct) {
    if (!id || index == null) {
      return;
    }
    this.strongAreas = this.strongAreas.map((p) =>
      p.id === id && p.shape === "path"
        ? {
            ...p,
            points: (p.points ?? []).map((pt, i) =>
              i === index ? { ...pt, xPct, yPct } : pt
            ),
          }
        : p
    );
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] move-strong-area-point", {
        topicId: this.topic?.id,
        id,
        index,
        xPct,
        yPct,
      });
    }
  }

  // Twin of addAttentionPull — same shape, different kind/label
  // prefix/starter copy.
  @action
  addStrongArea(xPct, yPct, widthPct, heightPct) {
    if (this.visualMode !== "strong_area") {
      return;
    }
    if (this.strongAreasAtMax) {
      return;
    }
    if (this.pendingStrongAreaPopover) {
      this.pendingStrongAreaPopover = null;
      this.pendingStrongAreaPopoverText = "";
    }
    this._strongAreaIdCounter += 1;
    const id = `strong_area_${this._strongAreaIdCounter}`;
    const label = nextStrongAreaLabel(
      this._allLabelsAcrossImages("strongAreas")
    );
    const newArea = { id, label, xPct, yPct, widthPct, heightPct };
    this.strongAreas = [...this.strongAreas, newArea];
    this.selectedStrongAreaId = id;
    this.selectedPinNumber = null;
    this.cropSelected = false;
    this.selectedEyePathId = null;
    this.selectedAttentionPullId = null;

    // No textarea write on marker creation — twin of attention pull.
    // The popover writes "[S_N] <user text>" on Add note; Skip leaves
    // the textarea alone.
    this.pendingStrongAreaPopover = {
      id,
      anchorXPct: xPct + widthPct / 2,
      anchorYPct: yPct + heightPct / 2,
    };
    this.pendingStrongAreaPopoverText = "";
  }

  @action
  selectStrongArea(id) {
    if (!id) {
      return;
    }
    const exists = this.strongAreas.some((p) => p.id === id);
    if (!exists) {
      return;
    }
    // Clicking a shape activates the corresponding tool mode (see
    // selectPin for rationale).
    this._setVisualMode("strong_area");
    this.selectedPinNumber = null;
    this.cropSelected = false;
    this.selectedEyePathId = null;
    this.selectedAttentionPullId = null;
    if (this.selectedStrongAreaId === id) {
      this.selectedStrongAreaId = null;
      this.selectedDirectionArrowId = null;
      this.selectedRelationshipArrowId = null;
    this.selectedDirectionArrowId = null;
    this.selectedRelationshipArrowId = null;
    } else {
      this.selectedStrongAreaId = id;
    }
    this.retracingAttentionPullId = null;
    this.retracingStrongAreaId = null;
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] select-strong-area", {
        topicId: this.topic?.id,
        id,
        selected: this.selectedStrongAreaId,
      });
    }
  }

  @action
  removeSelectedStrongArea() {
    if (!this.selectedStrongAreaId) {
      return;
    }
    this.removeStrongAreaById(this.selectedStrongAreaId);
  }

  @action
  removeStrongAreaById(id) {
    if (!id) {
      return;
    }
    this.strongAreas = this.strongAreas.filter((p) => p.id !== id);
    if (this.selectedStrongAreaId === id) {
      this.selectedStrongAreaId = null;
      this.selectedDirectionArrowId = null;
      this.selectedRelationshipArrowId = null;
    this.selectedDirectionArrowId = null;
    this.selectedRelationshipArrowId = null;
    }
    if (this.retracingStrongAreaId === id) {
      this.retracingStrongAreaId = null;
    }
    if (this.pendingStrongAreaPopover?.id === id) {
      this.pendingStrongAreaPopover = null;
      this.pendingStrongAreaPopoverText = "";
    }
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] remove-strong-area", {
        topicId: this.topic?.id,
        id,
        remaining: this.strongAreas.length,
      });
    }
  }

  @action
  clearStrongAreas() {
    if (this.strongAreas.length === 0) {
      return;
    }
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] clear-strong-areas", {
        topicId: this.topic?.id,
        clearedCount: this.strongAreas.length,
      });
    }
    this.strongAreas = [];
    this.selectedStrongAreaId = null;
    this.retracingStrongAreaId = null;
    this.selectedDirectionArrowId = null;
    this.selectedRelationshipArrowId = null;
    this.pendingStrongAreaPopover = null;
    this.pendingStrongAreaPopoverText = "";
  }

  @action
  updateStrongArea(id, xPct, yPct, widthPct, heightPct) {
    if (!id) {
      return;
    }
    this.strongAreas = this.strongAreas.map((p) =>
      p.id === id ? { ...p, xPct, yPct, widthPct, heightPct } : p
    );
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] update-strong-area", {
        topicId: this.topic?.id,
        id,
        xPct,
        yPct,
        widthPct,
        heightPct,
      });
    }
  }

  // ---- Strong-area popover ------------------------------------------

  @action
  updatePendingStrongAreaPopoverText(event) {
    this.pendingStrongAreaPopoverText = event?.target?.value ?? "";
  }

  @action
  confirmPendingStrongAreaPopover() {
    if (!this.pendingStrongAreaPopover) {
      return;
    }
    const text = this.pendingStrongAreaPopoverText.trim();
    const { id } = this.pendingStrongAreaPopover;
    const area = this.strongAreas.find((p) => p.id === id);
    if (text && area) {
      // Append only the user's text, prefixed with the [label]
      // reference. No filler scaffolding.
      const line = i18n(
        "npn_critique_reply.visual_notes.strong_area_line_template",
        { label: area.label, text }
      );
      this._appendToImageNotes(line);
      this.strongAreas = this.strongAreas.map((p) =>
        p.id === id ? { ...p, noteText: text } : p
      );
    }
    this.pendingStrongAreaPopover = null;
    this.pendingStrongAreaPopoverText = "";
  }

  @action
  cancelPendingStrongAreaPopover() {
    if (!this.pendingStrongAreaPopover) {
      return;
    }
    const { id } = this.pendingStrongAreaPopover;
    this.strongAreas = this.strongAreas.filter((p) => p.id !== id);
    if (this.selectedStrongAreaId === id) {
      this.selectedStrongAreaId = null;
    }
    this.pendingStrongAreaPopover = null;
    this.pendingStrongAreaPopoverText = "";
  }

  @action
  redrawPendingStrongAreaPopover() {
    this.cancelPendingStrongAreaPopover();
  }

  // ---- Direction Arrow ----------------------------------------------
  //
  // Drag-to-create like attention pull, but the stored shape is two
  // endpoints (tail → head) instead of a bounding rect. Cap is
  // MAX_DIRECTION_ARROW_COUNT (per-kind cap mirroring the other
  // labeled tools). Below-threshold drags are dropped silently — the
  // Konva stage filters those before calling `addDirectionArrow`.
  @action
  addDirectionArrow(x1Pct, y1Pct, x2Pct, y2Pct) {
    if (this.visualMode !== "direction_arrow") {
      return;
    }
    if (this.directionArrowsAtMax) {
      return;
    }
    if (this.pendingDirectionArrowPopover) {
      // A previous arrow's popover is still open — starting a new arrow
      // is an implicit Skip on it: keep the arrow but unlabelled (no
      // [D#]), exactly like the Skip button. Done BEFORE computing the
      // new label so the abandoned one frees its number.
      const prevId = this.pendingDirectionArrowPopover.id;
      this.directionArrows = this.directionArrows.map((a) =>
        a.id === prevId ? { ...a, label: "" } : a
      );
      this.pendingDirectionArrowPopover = null;
      this.pendingDirectionArrowPopoverText = "";
    }
    this._directionArrowIdCounter += 1;
    const id = `direction_arrow_${this._directionArrowIdCounter}`;
    const label = nextDirectionArrowLabel(
      this._allLabelsAcrossImages("directionArrows")
    );
    const newArrow = { id, label, x1Pct, y1Pct, x2Pct, y2Pct };
    this.directionArrows = [...this.directionArrows, newArrow];
    // Mutex: selecting a new arrow clears every other selection
    // (the cross-kind exclusivity rule).
    this.selectedPinNumber = null;
    this.cropSelected = false;
    this.selectedEyePathId = null;
    this.selectedAttentionPullId = null;
    this.selectedStrongAreaId = null;
    this.selectedRelationshipArrowId = null;
    this.selectedDirectionArrowId = id;
    // Popover anchors at the arrowhead (x2/y2) — that's where the
    // user just released, so the cursor is already nearby.
    this.pendingDirectionArrowPopover = {
      id,
      label,
      anchorXPct: x2Pct,
      anchorYPct: y2Pct,
    };
    this.pendingDirectionArrowPopoverText = "";
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] add-direction-arrow", {
        topicId: this.topic?.id,
        id,
        label,
      });
    }
  }

  @action
  selectDirectionArrow(id) {
    if (!id) {
      return;
    }
    if (!this.directionArrows.some((a) => a.id === id)) {
      return;
    }
    this._setVisualMode("direction_arrow");
    // Cross-kind mutex.
    this.selectedPinNumber = null;
    this.cropSelected = false;
    this.selectedEyePathId = null;
    this.selectedAttentionPullId = null;
    this.selectedStrongAreaId = null;
    this.selectedRelationshipArrowId = null;
    // Toggle: clicking the already-selected arrow deselects.
    this.selectedDirectionArrowId =
      this.selectedDirectionArrowId === id ? null : id;
  }

  // Fired by the Konva stage on endpoint dragend. The stage updates
  // its own closure-cached arrow BEFORE invoking this callback (same
  // pattern as moveEyePathPoint), so the next sync sees identical
  // values and skips a redundant re-render.
  @action
  updateDirectionArrow(id, x1Pct, y1Pct, x2Pct, y2Pct) {
    if (!id) {
      return;
    }
    this.directionArrows = this.directionArrows.map((a) =>
      a.id === id ? { ...a, x1Pct, y1Pct, x2Pct, y2Pct } : a
    );
  }

  @action
  removeSelectedDirectionArrow() {
    if (!this.selectedDirectionArrowId) {
      return;
    }
    this.removeDirectionArrowById(this.selectedDirectionArrowId);
  }

  @action
  removeDirectionArrowById(id) {
    if (!id) {
      return;
    }
    if (!this.directionArrows.some((a) => a.id === id)) {
      return;
    }
    this.directionArrows = this.directionArrows.filter((a) => a.id !== id);
    if (this.selectedDirectionArrowId === id) {
      this.selectedDirectionArrowId = null;
    }
    if (this.pendingDirectionArrowPopover?.id === id) {
      this.pendingDirectionArrowPopover = null;
      this.pendingDirectionArrowPopoverText = "";
    }
  }

  @action
  clearDirectionArrows() {
    if (this.directionArrows.length === 0) {
      return;
    }
    this.directionArrows = [];
    this.selectedDirectionArrowId = null;
    this.pendingDirectionArrowPopover = null;
    this.pendingDirectionArrowPopoverText = "";
  }

  @action
  updatePendingDirectionArrowPopoverText(event) {
    this.pendingDirectionArrowPopoverText = event?.target?.value ?? "";
  }

  @action
  confirmPendingDirectionArrowPopover() {
    if (!this.pendingDirectionArrowPopover) {
      return;
    }
    const text = this.pendingDirectionArrowPopoverText.trim();
    const label = this.pendingDirectionArrowPopover.label;
    if (text) {
      const line = i18n(
        "npn_critique_reply.visual_notes.direction_arrow_line_template",
        { label, text }
      );
      this._appendToImageNotes(line);
      const id = this.pendingDirectionArrowPopover.id;
      this.directionArrows = this.directionArrows.map((a) =>
        a.id === id ? { ...a, noteText: text } : a
      );
    }
    this.pendingDirectionArrowPopover = null;
    this.pendingDirectionArrowPopoverText = "";
  }

  @action
  cancelPendingDirectionArrowPopover() {
    if (!this.pendingDirectionArrowPopover) {
      return;
    }
    const { id } = this.pendingDirectionArrowPopover;
    this.directionArrows = this.directionArrows.filter((a) => a.id !== id);
    if (this.selectedDirectionArrowId === id) {
      this.selectedDirectionArrowId = null;
    }
    this.pendingDirectionArrowPopover = null;
    this.pendingDirectionArrowPopoverText = "";
  }

  // Skip: keep the arrow but drop its label, so NO [D#] badge or text
  // reference is added. Lets the critic place purely-visual arrows and
  // create several in a row without labelling each. Distinct from
  // Cancel (which deletes the arrow) and Save (which keeps the label).
  @action
  skipPendingDirectionArrowPopover() {
    if (!this.pendingDirectionArrowPopover) {
      return;
    }
    const { id } = this.pendingDirectionArrowPopover;
    // Empty-string label is the "intentionally unlabeled" sentinel —
    // preserved through serialize/restore so no [D#] is ever assigned.
    this.directionArrows = this.directionArrows.map((a) =>
      a.id === id ? { ...a, label: "" } : a
    );
    this.pendingDirectionArrowPopover = null;
    this.pendingDirectionArrowPopoverText = "";
  }

  // ---- Relationship Arrow -------------------------------------------
  //
  // Twin of Direction Arrow but with arrowheads on both ends and
  // "R<N>" labels. Same drag-to-create + popover-on-place flow.
  @action
  addRelationshipArrow(x1Pct, y1Pct, x2Pct, y2Pct) {
    if (this.visualMode !== "relationship_arrow") {
      return;
    }
    if (this.relationshipArrowsAtMax) {
      return;
    }
    if (this.pendingRelationshipArrowPopover) {
      // Implicit Skip on the previous arrow — keep it but unlabelled
      // (no [R#]). See addDirectionArrow.
      const prevId = this.pendingRelationshipArrowPopover.id;
      this.relationshipArrows = this.relationshipArrows.map((a) =>
        a.id === prevId ? { ...a, label: "" } : a
      );
      this.pendingRelationshipArrowPopover = null;
      this.pendingRelationshipArrowPopoverText = "";
    }
    this._relationshipArrowIdCounter += 1;
    const id = `relationship_arrow_${this._relationshipArrowIdCounter}`;
    const label = nextRelationshipArrowLabel(
      this._allLabelsAcrossImages("relationshipArrows")
    );
    const newArrow = { id, label, x1Pct, y1Pct, x2Pct, y2Pct };
    this.relationshipArrows = [...this.relationshipArrows, newArrow];
    this.selectedPinNumber = null;
    this.cropSelected = false;
    this.selectedEyePathId = null;
    this.selectedAttentionPullId = null;
    this.selectedStrongAreaId = null;
    this.selectedDirectionArrowId = null;
    this.selectedRelationshipArrowId = id;
    this.pendingRelationshipArrowPopover = {
      id,
      label,
      // Anchor mid-line so the popover doesn't favour either end —
      // relationship arrows are non-directional.
      anchorXPct: (x1Pct + x2Pct) / 2,
      anchorYPct: (y1Pct + y2Pct) / 2,
    };
    this.pendingRelationshipArrowPopoverText = "";
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] add-relationship-arrow", {
        topicId: this.topic?.id,
        id,
        label,
      });
    }
  }

  @action
  selectRelationshipArrow(id) {
    if (!id) {
      return;
    }
    if (!this.relationshipArrows.some((a) => a.id === id)) {
      return;
    }
    this._setVisualMode("relationship_arrow");
    this.selectedPinNumber = null;
    this.cropSelected = false;
    this.selectedEyePathId = null;
    this.selectedAttentionPullId = null;
    this.selectedStrongAreaId = null;
    this.selectedDirectionArrowId = null;
    this.selectedRelationshipArrowId =
      this.selectedRelationshipArrowId === id ? null : id;
  }

  @action
  updateRelationshipArrow(id, x1Pct, y1Pct, x2Pct, y2Pct) {
    if (!id) {
      return;
    }
    this.relationshipArrows = this.relationshipArrows.map((a) =>
      a.id === id ? { ...a, x1Pct, y1Pct, x2Pct, y2Pct } : a
    );
  }

  @action
  removeSelectedRelationshipArrow() {
    if (!this.selectedRelationshipArrowId) {
      return;
    }
    this.removeRelationshipArrowById(this.selectedRelationshipArrowId);
  }

  @action
  removeRelationshipArrowById(id) {
    if (!id) {
      return;
    }
    if (!this.relationshipArrows.some((a) => a.id === id)) {
      return;
    }
    this.relationshipArrows = this.relationshipArrows.filter(
      (a) => a.id !== id
    );
    if (this.selectedRelationshipArrowId === id) {
      this.selectedRelationshipArrowId = null;
    }
    if (this.pendingRelationshipArrowPopover?.id === id) {
      this.pendingRelationshipArrowPopover = null;
      this.pendingRelationshipArrowPopoverText = "";
    }
  }

  @action
  clearRelationshipArrows() {
    if (this.relationshipArrows.length === 0) {
      return;
    }
    this.relationshipArrows = [];
    this.selectedRelationshipArrowId = null;
    this.pendingRelationshipArrowPopover = null;
    this.pendingRelationshipArrowPopoverText = "";
  }

  @action
  updatePendingRelationshipArrowPopoverText(event) {
    this.pendingRelationshipArrowPopoverText = event?.target?.value ?? "";
  }

  @action
  confirmPendingRelationshipArrowPopover() {
    if (!this.pendingRelationshipArrowPopover) {
      return;
    }
    const text = this.pendingRelationshipArrowPopoverText.trim();
    const label = this.pendingRelationshipArrowPopover.label;
    if (text) {
      const line = i18n(
        "npn_critique_reply.visual_notes.relationship_arrow_line_template",
        { label, text }
      );
      this._appendToImageNotes(line);
      const id = this.pendingRelationshipArrowPopover.id;
      this.relationshipArrows = this.relationshipArrows.map((a) =>
        a.id === id ? { ...a, noteText: text } : a
      );
    }
    this.pendingRelationshipArrowPopover = null;
    this.pendingRelationshipArrowPopoverText = "";
  }

  @action
  cancelPendingRelationshipArrowPopover() {
    if (!this.pendingRelationshipArrowPopover) {
      return;
    }
    const { id } = this.pendingRelationshipArrowPopover;
    this.relationshipArrows = this.relationshipArrows.filter(
      (a) => a.id !== id
    );
    if (this.selectedRelationshipArrowId === id) {
      this.selectedRelationshipArrowId = null;
    }
    this.pendingRelationshipArrowPopover = null;
    this.pendingRelationshipArrowPopoverText = "";
  }

  // Skip: keep the relationship arrow but drop its label (no [R#]
  // badge / reference). Twin of skipPendingDirectionArrowPopover.
  @action
  skipPendingRelationshipArrowPopover() {
    if (!this.pendingRelationshipArrowPopover) {
      return;
    }
    const { id } = this.pendingRelationshipArrowPopover;
    this.relationshipArrows = this.relationshipArrows.map((a) =>
      a.id === id ? { ...a, label: "" } : a
    );
    this.pendingRelationshipArrowPopover = null;
    this.pendingRelationshipArrowPopoverText = "";
  }

  // ---- Eye-path popover ----------------------------------------------

  @action
  updatePendingEyePathPopoverText(event) {
    this.pendingEyePathPopoverText = event?.target?.value ?? "";
  }

  @action
  confirmPendingEyePathPopover() {
    if (!this.pendingEyePathPopover) {
      return;
    }
    const text = this.pendingEyePathPopoverText.trim();
    // Popover always anchors to the actively-constructed path —
    // that's the one whose second point triggered it. Fall back to
    // the selected path if for some reason there's no active session
    // (e.g. the user dismissed and re-opened via a future action).
    const path = this.activeEyePath ?? this.selectedEyePath;
    const label = path?.label ?? "E1";
    if (text) {
      // Append only the user's text, prefixed with the [label]
      // reference. No filler scaffolding.
      const line = i18n(
        "npn_critique_reply.visual_notes.eye_path_line_template",
        { label, text }
      );
      this._appendToImageNotes(line);
      // Stash on the path so a future a11y list snippet can show a
      // description summary. With multiple paths each carries its
      // own noteText.
      if (path) {
        this.eyePaths = this.eyePaths.map((p) =>
          p.id === path.id ? { ...p, noteText: text } : p
        );
      }
    }
    this.pendingEyePathPopover = null;
    this.pendingEyePathPopoverText = "";
    // Treat popover dismissal as "I'm done with this path." Clearing
    // the session pointers means the next click / drag in eye_path
    // mode starts a fresh path with its own description popover,
    // matching the user's mental model that finishing one path moves
    // on to the next.
    this._activeEyePathId = null;
    this._eyePathStarterInserted = false;
    // The path is finished — leave the create sub-state so its
    // waypoints become editable and no further path is auto-started.
    // (Stroke already set this on commit; this also covers Points
    // mode, where the path is only finalised on popover confirm.)
    this.eyePathCreating = false;
  }

  @action
  cancelPendingEyePathPopover() {
    // Drop the path the popover was anchored to. activeEyePath is
    // the one just created — the popover triggers immediately after
    // Stroke commit OR after the 2nd Points-mode click.
    const active = this.activeEyePath ?? this.selectedEyePath;
    if (active?.id) {
      this.eyePaths = this.eyePaths.filter((p) => p.id !== active.id);
      if (this.selectedEyePathId === active.id) {
        this.selectedEyePathId = null;
      }
    }
    this.pendingEyePathPopover = null;
    this.pendingEyePathPopoverText = "";
    this._activeEyePathId = null;
    this._eyePathStarterInserted = false;
    // The just-drawn path was discarded — re-arm the create sub-state
    // so the next gesture (or the Redraw button) draws a fresh path.
    this.eyePathCreating = true;
  }

  @action
  redrawPendingEyePathPopover() {
    this.cancelPendingEyePathPopover();
  }

  // Skip: keep the path but drop its label, so NO [E#] badge or text
  // reference is added — a purely-visual flow line. Distinct from
  // Cancel (which deletes the path) and Save (which keeps the label).
  // Mirrors confirm's "path is finished" bookkeeping so the waypoints
  // become editable and no new path auto-starts.
  @action
  skipPendingEyePathPopover() {
    const path = this.activeEyePath ?? this.selectedEyePath;
    if (path?.id) {
      // "" = intentionally unlabeled (no [E#]); preserved on save/restore.
      this.eyePaths = this.eyePaths.map((p) =>
        p.id === path.id ? { ...p, label: "" } : p
      );
    }
    this.pendingEyePathPopover = null;
    this.pendingEyePathPopoverText = "";
    this._activeEyePathId = null;
    this._eyePathStarterInserted = false;
    this.eyePathCreating = false;
  }

  // ---- Crop popover -------------------------------------------------
  //
  // Fires once each time the user creates a crop. Confirms append
  // `[CROP] {text}` to the textarea; Skip closes without appending.
  // No-text Confirm appends bare `[CROP]` so the styled pill still
  // anchors the prose. Mirrors the other tools' popover pattern so
  // the workflow stays consistent across all annotation kinds.
  @action
  updatePendingCropPopoverText(event) {
    this.pendingCropPopoverText = event?.target?.value ?? "";
  }

  @action
  confirmPendingCropPopover() {
    if (!this.pendingCropPopover) {
      return;
    }
    const text = this.pendingCropPopoverText.trim();
    // Token shape depends on whether this crop got a number ("Crop
    // 2") or stayed unnumbered (single-crop case → "[Crop]"). The
    // crop's label was assigned at addCrop time.
    const token = this._activeCropToken();
    if (text) {
      this._appendToImageNotes(`${token} ${text}`);
    } else {
      // No description typed → still drop the bare token so the
      // cooked post gets the styled crop pill. The user can fill
      // in the surrounding prose later.
      this._appendToImageNotes(token);
    }
    this.pendingCropPopover = null;
    this.pendingCropPopoverText = "";
  }

  @action
  cancelPendingCropPopover() {
    // Drop the crop entirely. If this was the 2nd crop in a multi-
    // image critique (it triggered the retroactive "Crop 1" rename
    // of the first crop on creation), we DON'T un-rename the first
    // crop — that label is part of its current state and only
    // becomes "Crop" again if BOTH crops are removed. Practically:
    // cancel here doesn't bring "[Crop 1]" back to "[Crop]".
    this.crop = null;
    this.cropSelected = false;
    this.pendingCropPopover = null;
    this.pendingCropPopoverText = "";
  }

  @action
  redrawPendingCropPopover() {
    this.cancelPendingCropPopover();
  }

  // ---- Popover-confirm gates -----------------------------------------
  //
  // The description popovers (notes, area, strong area, eye path,
  // direction arrow, relationship arrow, crop) require the critic to
  // type a description before the Save button activates. Empty
  // (whitespace-only) text holds the button disabled; the only paths
  // forward at that point are Cancel (drop the marker) or Redraw.
  // Mirrored in handleNoteKeydown / handleXPopoverKeydown so Enter
  // is a no-op when the input is empty.

  get pendingPinNoteCanConfirm() {
    return !!this.pendingPinNoteText?.trim();
  }

  get pendingAttentionPullPopoverCanConfirm() {
    return !!this.pendingAttentionPullPopoverText?.trim();
  }

  get pendingStrongAreaPopoverCanConfirm() {
    return !!this.pendingStrongAreaPopoverText?.trim();
  }

  get pendingDirectionArrowPopoverCanConfirm() {
    return !!this.pendingDirectionArrowPopoverText?.trim();
  }

  get pendingRelationshipArrowPopoverCanConfirm() {
    return !!this.pendingRelationshipArrowPopoverText?.trim();
  }

  get pendingEyePathPopoverCanConfirm() {
    return !!this.pendingEyePathPopoverText?.trim();
  }

  get pendingCropPopoverCanConfirm() {
    return !!this.pendingCropPopoverText?.trim();
  }

  get selectedPin() {
    if (this.selectedPinNumber == null) {
      return null;
    }
    return (
      this.notes.find((p) => p.number === this.selectedPinNumber) ?? null
    );
  }

  @action
  removeSelectedPin() {
    const number = this.selectedPinNumber;
    if (number == null) {
      return;
    }
    this.notes = this.notes.filter((p) => p.number !== number);
    this.selectedPinNumber = null;
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] remove-pin", {
        topicId: this.topic?.id,
        removedNumber: number,
        remainingNumbers: this.notes.map((p) => p.number),
      });
    }
    // Deliberately do NOT touch the textarea. The critic may have written
    // prose explaining "[2]" that's still meaningful even with the pin
    // gone (e.g. they'll re-pin and re-use the number, or they'll edit
    // the line manually). Auto-rewriting is too lossy here.
  }

  @action
  addPin(xPct, yPct) {
    if (!this.noteMode) {
      return;
    }
    // If a popover is still open for a previous pin, treat the new
    // click as an implicit "Skip" on it — append the bare marker so
    // the visual/written link is preserved, then move on to the new
    // pin. This keeps the rapid-place workflow viable.
    if (this.pendingPin) {
      this._appendPinMarker(this.pendingPin.number, "");
      this.pendingPin = null;
      this.pendingPinNoteText = "";
    }
    // Pin numbers are global across all submission images so the
    // cooked post can refer to "[1]", "[2]", ... unambiguously even
    // when the user has marked up multiple images. Highest existing
    // number anywhere wins; the new pin is max+1.
    const nextNumber = this._maxPinNumberAcrossImages() + 1;
    const newPin = {
      number: nextNumber,
      xPct,
      yPct,
      imageVersionKey: this.selectedVersionKey,
    };
    this.notes = [...this.notes, newPin];
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] add-pin", {
        topicId: this.topic?.id,
        number: nextNumber,
        xPct,
        yPct,
        imageVersionKey: this.selectedVersionKey,
      });
    }
    // Open the note popover. The textarea append is deferred until
    // the user confirms ("Add note") or skips. The pin itself is
    // already in `this.notes` so it renders immediately — only the
    // textarea marker waits.
    this.pendingPin = { number: nextNumber, xPct, yPct };
    this.pendingPinNoteText = "";
    // Mirror selection so the pin reads as the active annotation in
    // the toolbar and a11y list while the popover is open.
    this.selectedPinNumber = nextNumber;
    this.cropSelected = false;
  }

  // ---- Pending pin / note popover actions -----------------------------

  @action
  updatePendingPinNoteText(event) {
    this.pendingPinNoteText = event?.target?.value ?? "";
  }

  @action
  confirmPendingPinNote() {
    if (!this.pendingPin) {
      return;
    }
    const text = this.pendingPinNoteText.trim();
    const number = this.pendingPin.number;
    this._appendPinMarker(number, text);
    if (text) {
      // Stash on the pin model so the a11y annotation list can show a
      // snippet. The textarea remains the canonical store; this is a
      // UI mirror that doesn't flow into the export or schema.
      this.notes = this.notes.map((p) =>
        p.number === number ? { ...p, noteText: text } : p
      );
    }
    this.pendingPin = null;
    this.pendingPinNoteText = "";
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] confirm-pin-note", {
        topicId: this.topic?.id,
        number,
        hasText: text.length > 0,
      });
    }
  }

  // Cancel = back out completely: remove the just-placed pin AND
  // close the popover. The tool stays armed so the critic can click
  // again to drop a fresh pin if they want. The pin marker that was
  // never appended to the textarea (we defer that until Save)
  // doesn't need cleanup beyond removing from `this.notes`.
  @action
  cancelPendingPinNote() {
    if (!this.pendingPin) {
      return;
    }
    const number = this.pendingPin.number;
    this.notes = this.notes.filter((p) => p.number !== number);
    if (this.selectedPinNumber === number) {
      this.selectedPinNumber = null;
    }
    this.pendingPin = null;
    this.pendingPinNoteText = "";
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] cancel-pin-note", {
        topicId: this.topic?.id,
        number,
      });
    }
  }

  // Redraw = cancel + the tool naturally stays armed so the next
  // click drops a fresh pin. Today the visualMode persists across
  // popover interactions, so Redraw is functionally identical to
  // Cancel; kept as its own action so the button label can promise
  // the "try again" intent and future logic can hook here if the
  // tool ever auto-deactivates.
  @action
  redrawPendingPinNote() {
    this.cancelPendingPinNote();
  }

  // Single source of truth for the textarea marker format. Trailing
  // space when there's no note gives the cursor a natural landing
  // spot if the critic decides to type after the fact.
  _appendPinMarker(number, text) {
    const marker = text ? `[${number}] ${text}` : `[${number}] `;
    this._appendToImageNotes(marker);
  }

  // Generic append into whichever context the editor is writing. Used by
  // the quote-insert fallback and Copy-to-Critique. Always a single
  // `\n\n` between existing content and the addition; never a run of
  // blank lines. See `_appendToActiveSurface` for the rich vs textarea
  // mechanics.
  _appendToActiveText(addition) {
    this._appendToActiveSurface(addition);
  }

  // Append an annotation reference into the SELECTED image's notes.
  // Annotation markers ([1] / [A1] / [Crop 2] / ...) are image-specific
  // and must never land in the overall critique, so this first flips
  // the writing context to Image Notes (the marker's image is the
  // active one — the annotation was just created on it), then appends.
  // Switching context makes the inserted marker visible immediately.
  _appendToImageNotes(addition) {
    // First annotation reference for this session reveals the Image/Visual
    // Notes context (sticky — see `_imageNotesRevealed`).
    this._imageNotesRevealed = true;
    const switchingContext =
      this.activeWritingContext !== WRITING_CONTEXT_IMAGE;
    if (switchingContext) {
      this.activeWritingContext = WRITING_CONTEXT_IMAGE;
      // The first time this auto-switch hides a written Overall Critique,
      // surface a one-time reassurance that it's safe under the other tab
      // (only when there's Overall text to "lose", and only once per user).
      if (
        this.hasOverallContent &&
        !readBool(this._contextSwitchHintSeenKey, false)
      ) {
        this._contextSwitchHintVisible = true;
      }
    }
    // Switching context rebuilds the rich editor (it's keyed on
    // `writingContextKey`), so an in-place insert on the OUTGOING editor's
    // text manipulation would race its teardown. Append via the bound
    // value in that case — the freshly-built image-notes editor seeds from
    // it. When we're already in the image context the editor stays put, so
    // keep the in-place insert (preserves cursor + undo history).
    const insertedInPlace =
      !switchingContext && this.#usingDEditor && this.#textManipulation;
    this._appendToActiveSurface(addition, switchingContext);
    // Textarea path: pull focus into the field so the critic can keep
    // typing right after the reference (the rich path focuses itself as
    // part of the insert, so we skip the extra hop there).
    if (!insertedInPlace) {
      setTimeout(() => {
        if (this._destroyed) {
          return;
        }
        this._focusWritingSurface();
      }, 0);
    }
  }

  // Shared append. Rich editor inserts in place at the END of the active
  // document — no value re-seed, so the editor keeps its cursor and undo
  // history. `putCursorAtEnd` defers its selection by one runloop tick, so
  // the block insert is scheduled with a matching `next` (FIFO → runs
  // after the cursor lands, and after any context-switch re-seed). Falls
  // back to a value mutation if the in-place insert throws. Textarea path
  // mutates the bound value directly.
  _appendToActiveSurface(addition, forceValue = false) {
    if (!forceValue && this.#usingDEditor && this.#textManipulation) {
      const tm = this.#textManipulation;
      try {
        tm.putCursorAtEnd();
        next(() => {
          if (this._destroyed) {
            return;
          }
          try {
            tm.insertBlock(addition);
          } catch (e) {
            this._recordError("append_insert", e, null, "warn");
            this._appendViaValue(addition);
          }
        });
      } catch (e) {
        this._recordError("append_insert", e, null, "warn");
        this._appendViaValue(addition);
      }
    } else {
      this._appendViaValue(addition);
    }
    this.validationMessage = null;
    this.errorMessage = null;
  }

  // Append to the active context's markdown via the bound value. Always a
  // single `\n\n` separator. Used by the textarea path and as the
  // rich-path fallback. The `activeWritingText` setter targets whichever
  // context is active (overall critique or the selected image's notes).
  _appendViaValue(addition) {
    const trimmed = (this.activeWritingText ?? "").trimEnd();
    this.activeWritingText =
      trimmed.length > 0 ? `${trimmed}\n\n${addition}` : addition;
  }

  // Questions-to-consider expand/collapse. The compact view shows
  // the 3 default questions; this toggles the "More ideas" group
  // bank below. No prompt content is ever inserted into the
  // textarea — the panel is reference material only.
  @action
  toggleMoreIdeas() {
    this.moreIdeasExpanded = !this.moreIdeasExpanded;
    writeBool(STORAGE_KEY_MORE_IDEAS, this.moreIdeasExpanded);
  }

  // ---- Preview Critique ------------------------------------------------
  //
  // Edit-mode primary action. Builds a local snapshot of the composed
  // critique so the critic can review what they're about to send before
  // committing. Visual notes are flattened into a Blob and surfaced via
  // an object URL — there's no server upload yet, so going Back to Edit
  // doesn't waste a Discourse upload slot. The eventual Post Critique
  // action re-runs the export+upload pipeline as a single transaction
  // (preview snapshot is intentionally throwaway).
  @action
  async enterPreview() {
    if (this.isPosting || this.previewMode) {
      return;
    }
    if (this._uploads.isUploading) {
      this.previewBuilding = true;
      const arrived = await this._uploads.finish();
      if (this._destroyed) {
        return;
      }
      this.previewBuilding = false;
      if (!arrived || this.isPosting) {
        return;
      }
    }
    if (!this.canPreview) {
      this.validationMessage = i18n(
        "npn_critique_reply.modal.validation_empty"
      );
      this._focusWritingSurface();
      return;
    }
    this.validationMessage = null;
    this.errorMessage = null;
    this.visualNotesFailureContext = null;

    this.previewBuilding = true;
    // Snapshot the active image so the preview iterates a consistent
    // per-image picture (the active edits aren't yet in cold storage) —
    // both annotations and notes text.
    this._annotationsByImageIndex.set(
      this._selectedImageIndex,
      this._snapshotCurrentAnnotations()
    );
    this._snapshotActiveImageNotes();

    // Flatten ALL annotated images locally — same per-image walk the
    // post pipeline uses, but we stop at Blob/object-URL and don't
    // upload (preview is throwaway; Post Critique re-runs the export
    // for real). Keyed by image index so the section builder below can
    // pair each render with that image's notes.
    const annotatedImages = this._gatherAnnotatedImagesInSubmissionOrder();
    const objectUrlByIndex = new Map();
    let visualNotesError = null;
    for (const entry of annotatedImages) {
      const sourceUrl = this._sourceUrlForImageIndex(entry.index);
      if (!sourceUrl) {
        continue;
      }
      try {
        let image = await loadImageForExport(sourceUrl);
        // Rebake with any rotate/flip applied so the preview shows
        // exactly what the cooked post will render. Same handling as
        // the post-time flatten in `_flattenAndUploadImage`.
        const transform = this._imageTransformForIndex(entry.index);
        if (transform) {
          image = await applyTransformToImage(image, transform);
        }
        const canvas = buildVisualNotesCanvas({
          image,
          pins: entry.snapshot.notes,
          crop: entry.snapshot.crop,
          eyePaths: entry.snapshot.eyePaths,
          attentionPulls: entry.snapshot.attentionPulls,
          strongAreas: entry.snapshot.strongAreas,
          directionArrows: entry.snapshot.directionArrows,
          relationshipArrows: entry.snapshot.relationshipArrows,
        });
        const blob = await exportCanvasToBlob(canvas);
        objectUrlByIndex.set(entry.index, URL.createObjectURL(blob));
      } catch (e) {
        // Preview is best-effort: if a flatten fails we still want
        // the critic to see text + processing example + any images
        // that DID work. The Post Critique step will re-run all
        // exports and surface a real error if it's truly broken.
        visualNotesError = e;
        this._recordError(
          "preview_visual_notes_export",
          e,
          { imageIndex: entry.index },
          "warn"
        );
      }
    }

    if (this._destroyed) {
      for (const url of objectUrlByIndex.values()) {
        URL.revokeObjectURL(url);
      }
      return;
    }

    // Build preview image sections — fully explicit, same order and
    // rule as the cooked post (`_composeImageSections`): an image
    // appears when it has an annotated render OR notes text, in
    // submission order. Notes render as pre-styled badge HTML so the
    // preview matches the cooked body; the image renders when present
    // (notes-only sections show heading + notes, no image).
    const visualNotesImages = [];
    const indices = new Set(objectUrlByIndex.keys());
    const imageCount = Math.max(this.submissionImages.length, 1);
    for (let i = 0; i < imageCount; i++) {
      if (this._imageNotesForIndex(i).trim().length > 0) {
        indices.add(i);
      }
    }
    const previewMultiImage = indices.size > 1;
    for (const idx of [...indices].sort((a, b) => a - b)) {
      const notes = this._imageNotesForIndex(idx).trim();
      visualNotesImages.push({
        index: idx,
        // Same wording as the posted body's section heading (minus the
        // markdown), so Preview and the final post agree.
        label: this._visualNotesHeadingText(
          idx,
          this._sourceLabelForImageIndex(idx),
          previewMultiImage
        ),
        objectUrl: objectUrlByIndex.get(idx) ?? null,
        // Cooked HTML (real markdown — quotes, links, mentions, lists)
        // with annotation tokens re-badged, or null when no notes. Cooked
        // here (not in a getter) because the cooker is async.
        paragraphsHtml: await this._cookPreviewHtml(notes),
      });
    }

    const textBody = this.overallCritiqueText.trim();
    const textBodyHtml = await this._cookPreviewHtml(textBody);
    if (this._destroyed) {
      for (const e of visualNotesImages) {
        if (e.objectUrl) {
          URL.revokeObjectURL(e.objectUrl);
        }
      }
      return;
    }

    this._previewSnapshot = {
      visualNotesImages,
      visualNotesError,
      processingExampleUrl: this.processingExample?.url ?? null,
      processingExampleFilename:
        this.processingExample?.filename ?? null,
      // textBody is the OVERALL critique (raw, drives the empty-state
      // gate); textBodyHtml is its cooked + re-badged HTML for display.
      textBody,
      textBodyHtml,
      hasVisualNotes: visualNotesImages.length > 0,
      hasProcessingExample: !!this.processingExample,
    };
    // Flip previewMode FIRST so the template re-renders with the
    // preview overlay in one pass. Setting previewBuilding=false
    // first triggered a brief intermediate render where the
    // edit-mode footer Preview button left isLoading state, which
    // — paired with the helper expression in its @title arg —
    // appears to trip Glimmer's helper-resolution path on some
    // Ember versions. Going `previewMode = true` first means the
    // intermediate render is already on the preview footer (no
    // helpered title), and previewBuilding clears on the same
    // microtask before any user interaction can fire.
    this.previewMode = true;
    this.previewBuilding = false;

    // Move focus into the preview region so screen readers and
    // keyboard users land on the new view. Falls back gracefully if
    // the element isn't mounted yet.
    setTimeout(() => {
      if (this._destroyed) {
        return;
      }
      const heading = document.getElementById(
        "npn-critique-reply-preview-heading"
      );
      heading?.focus?.();
    }, 0);
  }

  @action
  exitPreview() {
    this._teardownPreviewSnapshot();
    this.previewMode = false;
    setTimeout(() => {
      if (this._destroyed) {
        return;
      }
      this._focusWritingSurface();
    }, 0);
  }

  _teardownPreviewSnapshot() {
    const images = this._previewSnapshot?.visualNotesImages;
    if (Array.isArray(images)) {
      for (const imgEntry of images) {
        if (!imgEntry.objectUrl) {
          // Notes-only section — no blob was created for it.
          continue;
        }
        try {
          URL.revokeObjectURL(imgEntry.objectUrl);
        } catch (_e) {
          // Already revoked / never created — fine.
        }
      }
    }
    this._previewSnapshot = null;
  }

  // Preview body HTML for the critique text section. Built directly
  // Cooked + re-badged HTML for the overall critique, computed in
  // enterPreview (the cooker is async) and stored on the snapshot.
  get previewTextHtml() {
    return this._previewSnapshot?.textBodyHtml ?? null;
  }

  // Cook draft text through Discourse's real markdown cooker so the
  // preview renders quotes, links, @mentions, lists, etc. exactly like
  // the posted critique, then re-badge annotation references ([A1] /
  // [Crop 2] / …) using the post decorator's walk + the modal's
  // label→variant map. Returns a SafeString, or null for empty text.
  async _cookPreviewHtml(text) {
    const trimmed = (text ?? "").trim();
    if (!trimmed) {
      return null;
    }
    let cooked;
    try {
      cooked = await cook(trimmed);
    } catch (e) {
      this._recordError("preview_cook", e, null, "warn");
      return null;
    }
    const div = document.createElement("div");
    div.innerHTML = cooked?.toString?.() ?? String(cooked ?? "");
    // Turn `upload://` image links (e.g. a Suggested-sequence contact sheet)
    // into real URLs BEFORE serializing — the cooker leaves a transparent
    // placeholder that Discourse normally swaps in on render.
    try {
      await resolveAllShortUrls(ajax, this.siteSettings, div);
    } catch (e) {
      this._recordError("preview_short_urls", e, null, "warn");
    }
    decorateAnnotationTokens(div, annotationLabelToBadgeSuffix);
    return htmlSafe(div.innerHTML);
  }

  get previewHasText() {
    return !!this._previewSnapshot?.textBody;
  }

  // Empty-state gate: only show "No written critique yet." when
  // there's NO general prose AND no visual notes. Annotation-only
  // critiques (every paragraph belongs to a specific image) skip
  // the placeholder — image sections carry the content.
  get previewShowEmptyPlaceholder() {
    return (
      !!this._previewSnapshot &&
      !this.previewHasText &&
      !this._previewSnapshot.hasVisualNotes
    );
  }

  @action
  async postCritique() {
    return this._doPostCritique({ skipVisualNotes: false });
  }

  @action
  async retryPostWithoutVisualNotes() {
    // In an edit, going without them takes them off the posted critique.
    if (
      (this.editingPost?.npn_visual_notes || this._posted?.visual_notes) &&
      !(await this._ask({
        message: i18n("npn_critique_reply.modal.remove_visual_notes_confirm"),
        confirmButtonLabel: "npn_critique_reply.modal.remove_visual_notes_yes",
      }))
    ) {
      return;
    }
    return this._doPostCritique({ skipVisualNotes: true });
  }

  async _doPostCritique({ skipVisualNotes }) {
    // The button is off only after the next render, and a double click is
    // faster. And nothing may go out in place of work that isn't here yet.
    if (this.isPosting || this.workPending) {
      return;
    }
    this.isPosting = true;
    // The words on their way out can't be posted.
    await this._discarding;
    const finishedTake = await this._finishVoiceNote();
    const finishedExample = finishedTake && (await this._finishExample());
    const finished = finishedExample && (await this._finishPhotographs());
    if (this._destroyed || this._leaving) {
      return;
    }
    this.isPosting = false;
    if (!finished) {
      this._bringMessageIntoView();
      return;
    }

    if (!this.hasUnsavedText) {
      this.validationMessage = i18n(
        "npn_critique_reply.modal.validation_empty"
      );
      this.errorMessage = null;
      this.visualNotesFailureContext = null;
      this._focusWritingSurface();
      return;
    }

    const topicId = this.topic?.id;
    if (!topicId) {
      this.errorMessage = i18n("npn_critique_reply.modal.post_failed");
      return;
    }

    this.validationMessage = null;
    this.errorMessage = null;
    this.visualNotesFailureContext = null;
    this._lastFailureReport = null;
    this._lastExportDiagnostic = null;
    this._lastUploadDiagnostic = null;
    this.isPosting = true;
    this.statusMessage = null;
    this._settling++;
    this._withoutVisualNotes = skipVisualNotes;

    const selectedKey = this.selectedVersionKey;
    const includedPins = skipVisualNotes ? 0 : this.notes.length;

    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] post-critique submit", {
        topicId,
        selectedKey,
        pinCount: this.notes.length,
        skipVisualNotes,
      });
    }

    // The post to change: one that was opened for editing, or this critique's
    // own, when it turned out to be posted without the latest changes.
    const target = this.isEditing
      ? { id: this.editingPost.id, text_digest: this._editedTextDigest }
      : this._posted;
    let sent = false;

    try {
      if (this._voiceNoteUnknown) {
        // The update would take a recording we don't know about off the post.
        await this._findVoiceNoteInPost(this.editingPost);
      }
      const work = this._pressedWork;
      const { raw, visualBlocks } = await this._prepareReplyText({
        skipVisualNotes,
      });
      if (this._destroyed) {
        return;
      }

      this.statusMessage = i18n("npn_critique_reply.modal.posting_critique");

      // Structured visual-annotation metadata is sent ONLY when the
      // visual export + upload pipeline produced at least one image.
      // The primary entry (image_index 0) — if present — flows through
      // the legacy single-image args so old `source` + `visual_output`
      // readers still get the same shape; secondary images ride along
      // in `additionalImages`, and per-annotation `image_index` lets
      // readers route annotations to their source. Text-only critiques,
      // Post-without-visual-notes fallback, and Edit-in-Composer all
      // skip this entirely.
      const visualNotes = this._buildVisualNotesPayload(visualBlocks);

      // Processing-example metadata. Distinct from visual notes —
      // independent eligibility, independent lifecycle, independent
      // clear semantics. The block is already in `raw` (composed by
      // `_prepareReplyText`); this payload is what the server stores
      // as the `npn_processing_example` post custom field.
      const processingExamplePayload = this.processingExample
        ? buildProcessingExamplePayload({
            topic: this.topic,
            selectedVersion: this.selectedVersion,
            exampleUpload: {
              upload_id: this.processingExample.uploadId,
              url: this.processingExample.url,
              short_url: this.processingExample.shortUrl,
              filename: this.processingExample.filename,
            },
          })
        : null;

      // Voice-note metadata (experimental): the recording's upload
      // plus the pointer timeline captured while the critic talked.
      const voiceNotePayload = this._buildVoiceNotePayload(visualBlocks);

      // Edit mode → PUT /posts/:id/critique (PostRevisor + custom
      // field replace). New-critique mode → POST /topics/:id/replies.
      // Same payload shape; the server endpoint difference is the
      // entire branch here.
      sent = true;
      if (target) {
        this._postKeys.replacePressed();
      }
      const response = target
        ? await updateCritiqueRequest(
            target.id,
            raw,
            selectedKey,
            visualNotes,
            processingExamplePayload,
            voiceNotePayload,
            target.text_digest,
            this._postKeys.all
          )
        : await postCritiqueRequest(
            topicId,
            raw,
            selectedKey,
            visualNotes,
            processingExamplePayload,
            voiceNotePayload,
            this._postKeys.press(work)
          );
      if (this._destroyed) {
        // Post was created server-side; modal is gone. MessageBus will
        // deliver the new reply to any open topic page.
        return;
      }
      if (!response?.post) {
        throw new Error("The answer has no post");
      }

      if (this.siteSettings.npn_critique_reply_debug_enabled) {
        // eslint-disable-next-line no-console
        console.info("[npn-critique-reply] post-critique success", response);
      }

      await this._finishPosted(
        response.post,
        target
          ? "critique_updated"
          : includedPins > 0
            ? "critique_posted_with_notes"
            : "critique_posted"
      );
    } catch (error) {
      if (this._destroyed) {
        return;
      }
      if (error?.stage) {
        this.errorMessage = this._visualNotesErrorMessage(
          error.stage,
          error.cause
        );
        this.visualNotesFailureContext = "post";
        this._settleEarlierPress();
      } else if (error?.jqXHR?.responseJSON?.post) {
        // The answer to an earlier press got lost, and it was posted.
        await this._foundPosted(error.jqXHR.responseJSON.post);
        return;
      } else if (sent && !wasRefused(error)) {
        this._recordError("post_critique", error, { topicId });
        if (target) {
          // Sending it again does no harm.
          this.errorMessage = i18n("npn_critique_reply.modal.update_unknown");
          this._bringMessageIntoView();
        } else {
          await this._settle();
        }
        return;
      } else {
        if (target === this._posted && error?.jqXHR?.status === 404) {
          // It was deleted. The next press posts the critique again.
          this._posted = null;
        }
        // Server validation, rate limit, etc. — no fallback button.
        this.errorMessage = this._extractErrorMessage(error);
        this.visualNotesFailureContext = null;
        this._settleEarlierPress();
      }

      this._bringMessageIntoView();

      // Route through the central recorder: builds the report,
      // promotes it to _lastFailureReport (so the "Copy diagnostic"
      // button picks it up), pushes onto _errorHistory, and logs to
      // console.warn unconditionally.
      this._recordError("post_critique", error, { topicId });
    } finally {
      if (!this._destroyed) {
        this.isPosting = false;
        this.statusMessage = null;
      }
    }
  }

  // No answer came back, so the critique may be posted or not. Asks the forum
  // until it knows, and lets the critic write again after a while.
  async _settle() {
    this._unsettled = true;
    // If it's posted, its draft went with it.
    this._autosaver?.forget();
    const search = ++this._settling;
    this.statusMessage = i18n("npn_critique_reply.modal.checking_posted");
    const settled = this._untilSettled(search);
    await Promise.race([settled, wait(SETTLE_LOCK_MS)]);

    if (!this._destroyed && search === this._settling) {
      this.errorMessage = i18n("npn_critique_reply.modal.post_unknown");
      this._bringMessageIntoView();
    } else {
      await settled;
    }
  }

  // The latest press failed, but one before it still has no answer.
  _settleEarlierPress() {
    if (this._unsettled) {
      const refusal = this.errorMessage;
      this.errorMessage = `${refusal} ${i18n("npn_critique_reply.modal.post_unknown")}`;
      this._untilSettled(++this._settling, refusal);
    }
  }

  async _untilSettled(search, refusal) {
    const isCurrent = () => !this._destroyed && search === this._settling;
    let post;
    while (post === undefined && isCurrent()) {
      try {
        post = await settlePost(this.topic.id, this._postKeys.pressed);
      } catch {
        await wait(SETTLE_AGAIN_MS);
      }
    }
    if (isCurrent()) {
      this._settling++;
      await (post ? this._foundPosted(post) : this._foundNothing(refusal));
    }
  }

  // Goes there, unless that would throw away what the critic did since.
  async _foundPosted(post) {
    this._unsettled = false;
    if (
      this._postKeys.isUnchangedSince(post.key, this._pressedWork) &&
      !this._isMidway
    ) {
      await this._finishPosted(post, "critique_posted");
      return;
    }
    this._posted = post;
    this._announcePosted();
    this.errorMessage = i18n("npn_critique_reply.modal.already_posted");
    this._bringMessageIntoView();
  }

  // What a press sends.
  get _pressedWork() {
    const work = this._workSnapshot();
    return this._withoutVisualNotes ? `${work} without visual notes` : work;
  }

  // The server refuses the lost request from now on, so this stays true.
  _foundNothing(refusal) {
    this._unsettled = false;
    this.errorMessage =
      refusal ?? i18n("npn_critique_reply.modal.not_posted");
    this._bringMessageIntoView();
  }

  // Something is begun that isn't part of the critique yet: a take, an upload
  // or the note of a mark.
  get _isMidway() {
    return (
      this._voiceBusy ||
      this._uploads.isUploading ||
      this.processingExampleUploading ||
      !!this.keptExample ||
      [
        this.pendingPinNoteText,
        this.pendingCropPopoverText,
        this.pendingEyePathPopoverText,
        this.pendingAttentionPullPopoverText,
        this.pendingStrongAreaPopoverText,
        this.pendingDirectionArrowPopoverText,
        this.pendingRelationshipArrowPopoverText,
      ].some((text) => text?.trim())
    );
  }

  // The topic page says that the critic has replied.
  _announcePosted() {
    if (!this.isEditing) {
      this.appEvents?.trigger(CRITIQUE_POSTED_EVENT, {
        topicId: this.topic?.id,
      });
    }
  }

  // Closes the workspace and goes to the critique.
  async _finishPosted(post, toast) {
    this._leaving = true;
    this.isPosting = true;

    this._announcePosted();
    // Fire-and-forget: leaving doesn't depend on it.
    this._clearDraftAfterSuccess();

    const topic = getOwner(this).lookup("controller:topic")?.model;
    try {
      // On a connection that drops now, this would never settle.
      await Promise.race([
        topic?.postStream?.refresh?.({ refreshInPlace: true }),
        wait(REFRESH_MS),
      ]);
    } catch (_e) {
      // MessageBus will catch up.
    }
    if (this._destroyed) {
      return;
    }

    this.toasts.success({
      duration: "short",
      data: { message: i18n(`npn_critique_reply.modal.${toast}`) },
    });

    // Jump to the critique we just posted so the user lands ON their new
    // reply (Discourse scrolls to + highlights it) instead of being left
    // at the bottom of the topic by the stream refresh. Prefer the url the
    // server returns; fall back to building it from the topic + post
    // number. Captured before closeModal so it survives teardown.
    const postedUrl =
      post.url ??
      (topic?.url && post.post_number
        ? `${topic.url}/${post.post_number}`
        : null);

    this.args.closeModal();

    if (postedUrl) {
      DiscourseURL.routeTo(postedUrl);
    }
  }

  // Messages, and the ways on from them, sit beside the editor. Preview
  // covers that, and on a phone it is often scrolled out of view.
  _bringMessageIntoView() {
    if (this.previewMode) {
      this.exitPreview();
    }
    setTimeout(() => {
      document
        .querySelector(
          ".npn-critique-reply-modal__inline-message[role=alert], .npn-critique-reply-modal .npn-critique-voice-recorder__error"
        )
        ?.scrollIntoView({ block: "nearest" });
    }, 0);
  }

  _extractErrorMessage(error) {
    const json = error?.jqXHR?.responseJSON;
    if (Array.isArray(json?.errors) && json.errors.length > 0) {
      return json.errors.join(". ");
    }
    if (typeof json?.error === "string") {
      return json.error;
    }
    return i18n("npn_critique_reply.modal.post_failed");
  }

  // ---- Self-service diagnostic report --------------------------------

  // Builds a structured snapshot of the failed pipeline. Called from
  // the post-critique / edit-in-composer catch blocks; the result is
  // stashed on `_lastFailureReport` so the error banner's "Copy
  // diagnostic" button can format and copy it. Synchronous — all the
  // inputs are already known to the modal.
  // Central error recorder. Any catch site in the modal (or any
  // collaborator that has a handle to the modal) can call this to:
  //   • snapshot a structured failure report
  //   • promote it to `_lastFailureReport` so the "Copy diagnostic"
  //     button picks it up
  //   • append to `_errorHistory` (capped) so chained failures stay
  //     visible
  //   • always log to console.warn (no debug-setting gate)
  //
  // `extra` is merged into the report verbatim — call sites use it
  // to attach extra context (e.g. {postId: 42} on post-fetch
  // failures, {url} on photographer's-notes fetch failures, etc.)
  // so a single report carries everything we'd want to ask about.
  //
  // Severity is a string: "error" | "warn" | "info". "warn" and
  // "info" don't override `_lastFailureReport` (we want the COPY
  // button to surface the actual failure, not a transient noisy
  // warning), but they DO end up in `_errorHistory`.
  _recordError(context, error, extra = null, severity = "error") {
    let report;
    try {
      report = this._buildFailureReport(context, error, extra);
    } catch (buildErr) {
      // Belt-and-suspenders: a broken builder shouldn't swallow the
      // original failure. Fall back to a minimal report.
      report = {
        timestamp: new Date().toISOString(),
        context,
        severity,
        builderError: {
          name: buildErr?.name ?? null,
          message: buildErr?.message ?? String(buildErr ?? ""),
        },
        error: {
          name: error?.name ?? null,
          message: error?.message ?? String(error ?? ""),
        },
        extra: extra ?? null,
      };
    }
    report.severity = severity;

    // Bound history so a long-lived session doesn't pile up forever.
    this._errorHistory.push(report);
    if (this._errorHistory.length > 20) {
      this._errorHistory.shift();
    }

    if (severity === "error") {
      this._lastFailureReport = report;
    }

    // eslint-disable-next-line no-console
    const method = severity === "info" ? "info" : "warn";
    // eslint-disable-next-line no-console
    console[method](`[npn-critique-reply] ${context} failed`, report);
    return report;
  }

  _buildFailureReport(context, error, extra = null) {
    const cause = error?.cause ?? null;
    const jqXHR = cause?.jqXHR ?? error?.jqXHR ?? null;
    const responseJSON = jqXHR?.responseJSON ?? null;
    return {
      timestamp: new Date().toISOString(),
      context,
      mode: this.isEditing ? "edit" : "new",
      topicId: this.topic?.id ?? null,
      editingPostId: this.editingPost?.id ?? null,
      stage: error?.stage ?? null,
      error: {
        name: error?.name ?? null,
        message: error?.message ?? String(error ?? ""),
        stack: error?.stack ?? null,
      },
      cause: cause
        ? {
            name: cause?.name ?? null,
            message: cause?.message ?? String(cause),
            stack: cause?.stack ?? null,
          }
        : null,
      server: jqXHR
        ? {
            status: jqXHR.status ?? null,
            statusText: jqXHR.statusText ?? null,
            errors: Array.isArray(responseJSON?.errors)
              ? responseJSON.errors
              : null,
            errorString:
              typeof responseJSON?.error === "string"
                ? responseJSON.error
                : null,
          }
        : null,
      visualNotes: this.hasVisualAnnotations
        ? {
            pinCount: this.notes?.length ?? 0,
            cropPresent: !!this.crop,
            eyePathCount: this.eyePaths?.length ?? 0,
            attentionPullCount: this.attentionPulls?.length ?? 0,
            strongAreaCount: this.strongAreas?.length ?? 0,
            directionArrowCount: this.directionArrows?.length ?? 0,
            relationshipArrowCount: this.relationshipArrows?.length ?? 0,
          }
        : null,
      selectedVersionKey: this.selectedVersionKey ?? null,
      hasProcessingExample: !!this.processingExample,
      lastExport: this._lastExportDiagnostic ?? null,
      lastUpload: this._lastUploadDiagnostic ?? null,
      // Slimmed-down history of the last few recorded errors so
      // chained failures appear together (e.g. a draft autosave that
      // started failing before the post submit).
      recentErrors: this._errorHistory.slice(-5).map((entry) => ({
        context: entry.context,
        severity: entry.severity,
        timestamp: entry.timestamp,
        errorMessage: entry.error?.message ?? null,
      })),
      extra: extra ?? null,
      browser: this._collectBrowserInfo(),
      pluginCommit:
        (this.siteSettings?.npn_critique_reply_plugin_version ?? null) ||
        null,
    };
  }

  _collectBrowserInfo() {
    if (typeof navigator === "undefined") {
      return null;
    }
    return {
      userAgent: navigator.userAgent ?? null,
      language: navigator.language ?? null,
      platform: navigator.platform ?? null,
      viewportWidth: window.innerWidth ?? null,
      viewportHeight: window.innerHeight ?? null,
      devicePixelRatio: window.devicePixelRatio ?? null,
    };
  }

  // Action wired to the error banner's "Copy diagnostic" button.
  // Serializes `_lastFailureReport` into a markdown code block and
  // copies it to the clipboard. Surfaces a toast for confirmation.
  @action
  async copyFailureDiagnostic() {
    if (!this._lastFailureReport) {
      return;
    }
    const body =
      "```json\n" +
      JSON.stringify(this._lastFailureReport, null, 2) +
      "\n```";
    let copied = false;
    if (navigator.clipboard?.writeText) {
      try {
        await navigator.clipboard.writeText(body);
        copied = true;
      } catch {
        copied = false;
      }
    }
    if (!copied) {
      // Fallback for older browsers / non-secure contexts.
      try {
        const textarea = document.createElement("textarea");
        textarea.value = body;
        textarea.setAttribute("readonly", "");
        textarea.style.position = "absolute";
        textarea.style.left = "-9999px";
        document.body.appendChild(textarea);
        textarea.select();
        document.execCommand("copy");
        document.body.removeChild(textarea);
        copied = true;
      } catch {
        copied = false;
      }
    }
    if (copied) {
      this.toasts.success({
        duration: "short",
        data: {
          message: i18n(
            "npn_critique_reply.modal.diagnostic_copied"
          ),
        },
      });
    } else {
      // Final fallback: log to console so the user can copy from there.
      // eslint-disable-next-line no-console
      console.warn(
        "[npn-critique-reply] diagnostic — clipboard unavailable, " +
          "copy from this object:",
        this._lastFailureReport
      );
      this.toasts.error?.({
        duration: "short",
        data: {
          message: i18n(
            "npn_critique_reply.modal.diagnostic_copy_failed"
          ),
        },
      });
    }
  }

  // ---- Edit in Composer ------------------------------------------------
  //
  // Opens the standard Discourse composer with the critique workspace text
  // pre-loaded so the user gets one more pass through the normal editing
  // surface before posting. Uses the same revision-prefixed `preparedRaw`
  // that Post Critique would have posted directly.
  //
  // If the composer already has text — either in-memory (open or
  // minimized) or saved as a server-side draft — we ask append / replace
  // / cancel rather than silently overwrite the user's earlier work.

  // The standard-composer escape hatch. Beta feedback: jumping into the
  // composer without warning made it unclear that visual workspace
  // tools / preview don't follow along, and that visual notes already
  // marked up may not be re-editable there. Confirm before the hand-off
  // — strongly when visual annotations or a processing example exist,
  // calmly when the workspace only has written text. Empty workspaces
  // skip the confirmation (the action is just "open the composer").
  @action
  async editInComposer() {
    const hasContent =
      this.hasUnsavedText ||
      this.hasAnyImageAnnotations ||
      this.hasProcessingExample;
    if (!hasContent) {
      return this._doEditInComposer({ skipVisualNotes: false });
    }
    const hasVisuals =
      this.hasAnyImageAnnotations || this.hasProcessingExample;
    const messageKey = hasVisuals
      ? "npn_critique_reply.modal.edit_in_composer_confirm_message_with_visuals"
      : "npn_critique_reply.modal.edit_in_composer_confirm_message_text_only";
    this.dialog.confirm({
      title: i18n("npn_critique_reply.modal.edit_in_composer_confirm_title"),
      message: i18n(messageKey),
      confirmButtonLabel:
        "npn_critique_reply.modal.edit_in_composer_confirm_continue",
      didConfirm: () => this._doEditInComposer({ skipVisualNotes: false }),
    });
  }

  @action
  async retryEditWithoutVisualNotes() {
    return this._doEditInComposer({ skipVisualNotes: true });
  }

  async _doEditInComposer({ skipVisualNotes }) {
    const hasVisual = !skipVisualNotes && this.hasAnyImageAnnotations;
    if (!this.hasUnsavedText && !hasVisual && !this._uploads.isUploading) {
      this._launchComposer({ replyText: null });
      return;
    }

    this.errorMessage = null;
    this.validationMessage = null;
    this.visualNotesFailureContext = null;
    this._lastFailureReport = null;
    this._lastExportDiagnostic = null;
    this._lastUploadDiagnostic = null;
    this.isPosting = true;
    this.statusMessage = null;

    try {
      if (!(await this._finishPhotographs()) || this._destroyed) {
        return;
      }
      // Edit-in-Composer only needs the raw markdown — the structured
      // visual-notes metadata isn't persisted for this flow because
      // the plugin does not create the final reply post (the native
      // composer does). See plugin docs / next-step roadmap.
      const { raw: ourText } = await this._prepareReplyText({
        skipVisualNotes,
      });
      if (this._destroyed) {
        return;
      }
      const existing = await this._existingComposerText();
      if (this._destroyed) {
        return;
      }
      if (existing && existing.trim().length > 0) {
        this._askMergeChoice(ourText, existing);
      } else {
        this._launchComposer({ replyText: ourText });
      }
    } catch (error) {
      if (this._destroyed) {
        return;
      }
      if (error?.stage) {
        this.errorMessage = this._visualNotesErrorMessage(
          error.stage,
          error.cause
        );
        this.visualNotesFailureContext = "edit";
      } else {
        this.errorMessage = this._extractErrorMessage(error);
        this.visualNotesFailureContext = null;
      }

      this._recordError("edit_in_composer", error, {
        topicId: this.topic?.id,
      });
    } finally {
      if (!this._destroyed) {
        this.isPosting = false;
        this.statusMessage = null;
      }
    }
  }

  // Returns the current composer text (in-memory or saved draft) or null
  // if nothing is sitting in the way. Swallows Draft.get errors —
  // failing-closed (treat as no existing text) would be worse than
  // failing-open (warn user about something that wasn't actually there).
  async _existingComposerText() {
    const composerService = getOwner(this).lookup("service:composer");
    const inMemory = composerService?.model?.reply;
    if (inMemory && inMemory.trim().length > 0) {
      return inMemory;
    }
    const draftKey = this.topic?.draft_key;
    if (!draftKey) {
      return null;
    }
    try {
      const draftData = await Draft.get(draftKey);
      if (draftData?.draft) {
        const parsed = JSON.parse(draftData.draft);
        return parsed?.reply ?? null;
      }
    } catch (_e) {
      // Network or parse failure — treat as no existing draft.
    }
    return null;
  }

  _askMergeChoice(ourText, existing) {
    this.dialog.alert({
      title: i18n("npn_critique_reply.modal.edit_in_composer"),
      message: i18n("npn_critique_reply.modal.edit_existing_message"),
      buttons: [
        {
          label: i18n("npn_critique_reply.modal.edit_append"),
          class: "btn-primary",
          action: () =>
            this._launchComposer({
              replyText: `${existing.trimEnd()}\n\n${ourText}`,
            }),
        },
        {
          label: i18n("npn_critique_reply.modal.edit_replace"),
          class: "btn-default",
          action: () => this._launchComposer({ replyText: ourText }),
        },
        {
          label: i18n("npn_critique_reply.modal.cancel"),
          class: "btn-flat",
          // No-op; leave the workspace modal open with text intact.
          action: () => {},
        },
      ],
    });
  }

  // Single entry-point for both Edit in Composer (with text) and Reply
  // Normally (no text). When `replyText` is set, composer.open carries it
  // into the model's `reply` property. When null, we go through the
  // topic controller so the behavior matches the native footer Reply
  // button exactly.
  _launchComposer({ replyText }) {
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] launch-composer", {
        topicId: this.topic?.id,
        withText: !!replyText,
        rawLength: replyText?.length ?? 0,
      });
    }

    // Switching to the standard composer is reversible — the user may
    // come back to the workspace to finish editing visual notes or
    // restart from where they left off. Preserve the workspace draft
    // (including its visual annotations) rather than silently deleting
    // it; the user can discard explicitly via the workspace's Discard
    // Draft button. Cancel any pending autosave so the just-rendered
    // post hand-off isn't immediately overwritten by a final flush.
    //
    // Trade-off: if the user posts via the standard composer, the
    // workspace will show "Resume Critique" on its entry button next
    // time. That's better than silently destroying their visual-notes
    // work in the workspace draft.
    this._autosaver?.cancel?.();
    this._leaving = true;

    this.args.closeModal();

    if (replyText) {
      const composerService = getOwner(this).lookup("service:composer");
      const topic = this.topic;
      composerService.open({
        action: Composer.REPLY,
        topic,
        draftKey: topic.draft_key,
        draftSequence: topic.draft_sequence,
        reply: replyText,
      });
    } else {
      const topicController = getOwner(this).lookup("controller:topic");
      topicController?.replyToPost();
    }
  }

  // Clear validation as soon as the user types — it's stale once they
  // start editing. Server errors stay visible so the user can read what
  // went wrong while fixing.
  @action
  clearValidationOnInput() {
    if (this.validationMessage) {
      this.validationMessage = null;
    }
  }

  // ---- Server-side critique workspace draft ---------------------------

  get draftsEnabled() {
    // Drafts apply to in-progress critiques only. When the modal is
    // reopened for editing an existing post, the post itself is the
    // canonical state and the drafts pipeline is bypassed entirely
    // (no autosave, no resume, no discard).
    if (this.isEditing) {
      return false;
    }
    return (
      this.siteSettings.npn_critique_reply_server_drafts_enabled !== false
    );
  }

  // Stable identity that changes whenever any field worth saving
  // changes. The `{{didUpdate}}` modifier on a hidden anchor watches
  // this and calls `scheduleDraftAutosave` whenever it flips, so we
  // don't have to thread an autosave call through every mutator
  // (~20+ actions). Keep it cheap to compute — it runs on every
  // render. Annotations are length-tagged to avoid stringifying a
  // potentially large array; the autosave PUT will pick up exact
  // contents.
  get draftSignature() {
    if (!this.draftsEnabled) {
      return "";
    }
    return [
      // Both writing contexts. The active image's notes live in
      // `_activeImageNotes`; other images' notes only change on an
      // image switch, which flips `_selectedImageIndex` below.
      this.overallCritiqueText.length,
      this.overallCritiqueText,
      this._activeImageNotes.length,
      this._activeImageNotes,
      this.activeWritingContext,
      this.selectedVersionKey ?? "",
      // Multi-image picker — include the index so an autosave fires
      // when the critic just switches images without other edits.
      this._selectedImageIndex,
      // Active image's rotate/flip. Without this, rotating/flipping an
      // image that has no annotations changes nothing the signature
      // watches, so no autosave fires and the orientation is lost on
      // reopen. (Per-image transforms for OTHER images only change via
      // the active one, and switching images already bumps the index
      // above.)
      `${this._imageTransform?.rotation ?? 0}:${
        this._imageTransform?.flipH ? 1 : 0
      }:${this._imageTransform?.flipV ? 1 : 0}`,
      this.notes.length,
      this.notes.map((n) => `${n.number}:${n.xPct}:${n.yPct}`).join(","),
      this.crop
        ? `${this.crop.xPct}:${this.crop.yPct}:${this.crop.widthPct}:${this.crop.heightPct}:${this.crop.aspectRatio}`
        : "",
      this.eyePaths.length,
      // Inner separators: `,` for points within a path, `;` between
      // paths. Avoids the outer `|` separator used by this signature.
      this.eyePaths
        .map(
          (path) =>
            `${path.id}:${(path.points ?? [])
              .map((p) => `${p.number}:${p.xPct}:${p.yPct}`)
              .join(",")}`
        )
        .join(";"),
      this.attentionPulls.length,
      this.attentionPulls
        .map((a) => `${a.id}:${a.xPct}:${a.yPct}:${a.widthPct}:${a.heightPct}`)
        .join(","),
      this.strongAreas.length,
      this.strongAreas
        .map((s) => `${s.id}:${s.xPct}:${s.yPct}:${s.widthPct}:${s.heightPct}`)
        .join(","),
      this.directionArrows.length,
      this.directionArrows
        .map((a) => `${a.id}:${a.x1Pct}:${a.y1Pct}:${a.x2Pct}:${a.y2Pct}`)
        .join(","),
      this.relationshipArrows.length,
      this.relationshipArrows
        .map((a) => `${a.id}:${a.x1Pct}:${a.y1Pct}:${a.x2Pct}:${a.y2Pct}`)
        .join(","),
      this.moreIdeasExpanded ? 1 : 0,
    ].join("|");
  }

  get draftStatusLabel() {
    switch (this.draftStatus) {
      case DRAFT_STATUS.SAVING:
        return i18n("npn_critique_reply.modal.drafts.status_saving");
      case DRAFT_STATUS.SAVED:
        return i18n("npn_critique_reply.modal.drafts.status_saved");
      case DRAFT_STATUS.ERROR:
        return i18n("npn_critique_reply.modal.drafts.status_error");
      default:
        return null;
    }
  }

  get showDraftDiscard() {
    // Only meaningful once we know there's a server-side draft to
    // remove — either restored on open or saved during this session.
    return this.draftsEnabled && this.draftHasSaved;
  }

  get draftImageVersionOutdatedMessage() {
    const notice = this.draftRestoreNotice;
    if (notice && typeof notice === "object" && notice.kind === "image_version_outdated") {
      return i18n("npn_critique_reply.modal.drafts.image_version_outdated", {
        label: notice.label,
      });
    }
    return null;
  }

  get draftImageVersionMissingMessage() {
    return this.draftRestoreNotice === "image_version_missing"
      ? i18n("npn_critique_reply.modal.drafts.image_version_missing")
      : null;
  }

  // Loads the saved work and restores it. If that fails or takes too long,
  // the critic can try again, or start a new critique without its draft. An
  // answer that comes late still counts until they do.
  @action
  async _loadWork() {
    const attempt = ++this._workAttempt;
    const isCurrent = () => !this._destroyed && attempt === this._workAttempt;
    let settle;
    this._workSettled = new Promise((resolve) => (settle = resolve));
    const giveUp = () => {
      if (isCurrent()) {
        this.workLoading = false;
        this.workLoadFailed = true;
      }
      settle();
    };

    if (this.workLoadFailed) {
      this._reloadPhotograph();
    }
    this.workPending = true;
    this.workLoading = true;
    const slowTimer = setTimeout(
      () => isCurrent() && (this.workLoadSlow = true),
      LOAD_SLOW_MS
    );
    const timer = setTimeout(giveUp, LOAD_MS);
    try {
      const work = this.isEditing
        ? await loadPostText(this.editingPost.id)
        : await loadServerDraft(this.topic.id);
      if (!isCurrent()) {
        return;
      }
      if (this.isEditing) {
        this._restoreSavedWork(() => this._restorePostRaw(work));
      } else if (work) {
        this._restoreSavedWork(() => this._restoreDraft(work));
        this._postKeys.openedWith(work);
        this.draftHasSaved = true;
      }
      if (!this.isEditing) {
        // Another tab or device may have changed it since the page loaded.
        this._broadcastDraftChanged(!!work);
      }
      this._startWriting(work?.version ?? null);
    } catch (e) {
      giveUp();
      this._recordError(
        this.isEditing ? "edit_load_post_raw" : "draft_restore",
        e,
        { topicId: this.topic?.id, postId: this.editingPost?.id },
        "warn"
      );
    } finally {
      clearTimeout(slowTimer);
      clearTimeout(timer);
      settle();
    }
  }

  get workLoadMessage() {
    return this.isEditing
      ? i18n("npn_critique_reply.modal.loading.critique")
      : i18n("npn_critique_reply.modal.loading.draft");
  }

  get workLoadFailedMessage() {
    return this.isEditing
      ? i18n("npn_critique_reply.modal.loading.critique_failed")
      : i18n("npn_critique_reply.modal.loading.draft_failed");
  }

  // The old draft stays on the server until the first save replaces it.
  @action
  startFresh() {
    this._workAttempt++;
    this._reloadPhotograph();
    this._startWriting();
  }

  // Without a connection the photograph and its tools don't load either, and
  // they don't try again by themselves.
  _reloadPhotograph() {
    this.reloadingImage = true;
    next(() => {
      if (!this._destroyed) {
        this.reloadingImage = false;
      }
    });
  }

  // `version` is that of the draft that was loaded, or null when there is none.
  _startWriting(version) {
    // A press on a button took the focus, or the editor was locked for long
    // enough that a press on it went nowhere.
    const takeFocus =
      this.workLoadFailed || (this.isEditing && this.workLoadSlow);
    this.workPending = false;
    this.workLoading = false;
    this.workLoadSlow = false;
    this.workLoadFailed = false;

    if (this.draftsEnabled) {
      this._autosaver = new DraftAutosaver({
        topicId: this.topic.id,
        onStatus: (status, _error, payload, saved) =>
          this._onDraftSaveStatus(status, payload, saved),
        buildPayload: () => (this._givenUp ? null : this._buildDraftPayload()),
        stamp: (payload) => this._postKeys.save(this._workSnapshot(payload)),
        version,
      });
      if (!this._changedSinceSave) {
        this._autosaver.loaded(this._buildDraftPayload(), version);
      }
      if (this.wouldLoseWork) {
        this._autosaver.schedule();
      }
    }

    if (takeFocus) {
      // Once the editor takes focus again.
      next(() => !this._destroyed && this._focusWritingSurface());
    }
  }

  // For a critic who has the workspace read aloud. They hear of the first save,
  // of the first that fails, and of the one after that. Every save would break in
  // after each pause in their writing.
  _sayDraftStatus() {
    const status = this.draftStatus;
    if (status === DRAFT_STATUS.SAVING) {
      if (this._awaitingSave) {
        this.a11y.announce(this.draftStatusLabel);
      }
    } else if (status !== this._saidDraftStatus) {
      this.a11y.announce(this.draftStatusLabel);
      this._saidDraftStatus = status;
    }
  }

  _onDraftSaveStatus(status, payload, saved) {
    if (this._destroyed) {
      return;
    }
    this.draftStatus = status;
    if (!saved?.posted) {
      this._sayDraftStatus();
    }
    if (saved?.posted && !this.isPosting && !this._leaving) {
      // Nothing is stored: the words are in the post.
      this._savedWork = this._workSnapshot(payload);
      this._settling++;
      this._foundPosted(saved.posted);
    } else if (status === DRAFT_STATUS.SAVED) {
      this._savedWork = this._workSnapshot(payload);
      if (
        this.errorMessage ===
        i18n("npn_critique_reply.modal.minimize.save_failed")
      ) {
        this.errorMessage = null;
      }
      this.draftHasSaved = true;
      // With every save: core may have loaded the topic again since the last
      // one, from before there was a draft.
      if (!saved?.posted) {
        this._broadcastDraftChanged(true);
      }
    }
    // Record save failures in the diagnostic history so a chain of
    // repeated autosave errors shows up in the next "Copy diagnostic"
    // even when the user hasn't hit Post yet.
    if (status === DRAFT_STATUS.ERROR) {
      this._recordError(
        "draft_autosave",
        new Error("Draft autosave returned ERROR status"),
        { topicId: this.topic?.id },
        "warn"
      );
    }
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] draft-status", { status });
    }
  }

  _broadcastDraftChanged(hasDraft) {
    const topicId = this.topic?.id;
    if (!topicId) {
      return;
    }
    // The page can have its own copy of the topic, after a visit to another one.
    const shown = getOwner(this).lookup("controller:topic")?.model;
    for (const topic of new Set([this.topic, shown])) {
      if (topic?.id === topicId) {
        rememberSavedDraft(topic, hasDraft);
      }
    }
    this.appEvents?.trigger(DRAFT_CHANGED_EVENT, { topicId, hasDraft });
  }

  // Compose the current workspace state into the v2 draft shape that
  // the server expects. Annotation conversion reuses the existing
  // schema-aware helpers, so any geometry caps / id normalization
  // applied client-side mirrors the server's normalizer.
  _buildDraftPayload() {
    // Emptiness guard: never persist a draft for a workspace with no
    // text, annotations, or processing example. Returning null makes
    // DraftAutosaver._flush skip the PUT (and skip the SAVED status /
    // DRAFT_CHANGED broadcast), so opening-and-closing an untouched
    // workspace — or closing right after a Discard — leaves no server
    // record and the entry-point button stays on "Start a Critique".
    if (!this.hasMeaningfulDraftContent) {
      return null;
    }

    // Snapshot the active image's edits into the per-image maps so the
    // serialized payload picks them up alongside every other image's
    // stored annotations + notes.
    this._annotationsByImageIndex.set(
      this._selectedImageIndex,
      this._snapshotCurrentAnnotations()
    );
    this._snapshotActiveImageNotes();

    // Build a flat `annotations` array (back-compat: pre-multi-image
    // readers see one array of all kinds) PLUS a per-image map
    // keyed by image_index so restore can route each annotation
    // back to its image. Each annotation in the flat array carries
    // `image_index` (default 0) so a single-array reader still has
    // enough info to attribute marks correctly.
    const annotationsByImage = {};
    const annotations = [];
    const indices = new Set([this._selectedImageIndex]);
    for (const i of this._annotationsByImageIndex.keys()) {
      indices.add(i);
    }
    const orderedIndices = [...indices].sort((a, b) => a - b);
    for (const idx of orderedIndices) {
      const snap = this._annotationsByImageIndex.get(idx);
      if (!snap) {
        continue;
      }
      const per = [];
      per.push(...pinsToAnnotations(snap.notes ?? []));
      if (snap.crop) {
        const c = cropToAnnotation(snap.crop);
        if (c) {
          per.push(c);
        }
      }
      for (const e of eyePathsToAnnotations(snap.eyePaths ?? [])) {
        per.push(e);
      }
      for (const a of attentionPullsToAnnotations(snap.attentionPulls ?? [])) {
        per.push(a);
      }
      for (const a of strongAreasToAnnotations(snap.strongAreas ?? [])) {
        per.push(a);
      }
      for (const a of directionArrowsToAnnotations(
        snap.directionArrows ?? []
      )) {
        per.push(a);
      }
      for (const a of relationshipArrowsToAnnotations(
        snap.relationshipArrows ?? []
      )) {
        per.push(a);
      }
      if (per.length > 0) {
        annotationsByImage[idx] = per;
        for (const a of per) {
          annotations.push({ ...a, image_index: idx });
        }
      }
    }

    const overallText = this._uploads.withoutPlaceholders(
      this.overallCritiqueText ?? ""
    );
    const payload = {
      schema_version: 2,
      selected_image_version_key: this.selectedVersionKey ?? null,
      // Submission multi-image index (0 = primary). Persisted so
      // reopening the draft lands the critic on the same image they
      // were last viewing. Always sent; the server tolerates 0 (the
      // legacy single-image case) as the default.
      selected_image_index: this._selectedImageIndex,
      // v2 separated writing contexts. `critique_text` is still sent
      // (mirrors overall) so a stale v1 client reading this draft isn't
      // left with an empty textarea; the server also maps it into
      // overall on restore when overall is absent.
      critique_text: overallText,
      overall_critique_text: overallText,
      // Per-image notes map: { "0": "...", "1": "..." }. Mirrors
      // annotations_by_image. Active image's notes were just snapshotted
      // into the map above; blank entries are dropped server-side.
      image_notes_by_image: this._collectImageNotesByImage(),
      // Which context the textarea was last editing, so reopening lands
      // the critic back where they left off.
      active_writing_context: this.activeWritingContext,
      annotations,
      // New multi-image map: { "0": [...], "1": [...], ... }. Used
      // by _restoreDraft to re-populate the per-image snapshot map.
      // Readers that only know about the flat `annotations` array
      // still work — each entry there carries image_index.
      annotations_by_image: annotationsByImage,
      // Optional rotate/flip transform applied to the primary image.
      // Edit-reopen reads this and rebakes the original upload through
      // the same transform so annotation coords land on the right
      // pixels. Null when identity.
      image_transform: this._imageTransformForIndex(0),
      // Per-image transform map for multi-image drafts. Keys are
      // stringified image indices; identity entries are omitted.
      image_transforms_by_image: this._collectImageTransformsByImage(
        orderedIndices
      ),
      // Processing example draft entry — flat shape matching
      // ProcessingExampleNormalizer.normalize_for_draft on the
      // server. Null when no example is attached; restored on
      // modal reopen via `_restoreDraft`.
      processing_example: this.processingExample
        ? {
            source_image_version_key:
              this.processingExample.sourceImageVersionKey ?? null,
            source_image_version_label:
              this.processingExample.sourceImageVersionLabel ?? null,
            upload_id: this.processingExample.uploadId ?? null,
            url: this.processingExample.url ?? null,
            short_url: this.processingExample.shortUrl ?? null,
            filename: this.processingExample.filename ?? null,
          }
        : null,
      // Voice note (experimental): recording + pointer timeline.
      voice_note: buildVoiceNoteDraft(this.voiceNote),
      // Persisted large-image view selection. "reference" or
      // "processing_example". Sent regardless of whether an example
      // exists — the server whitelists the value and the restore
      // path falls back to the auto-switch default if the view
      // doesn't match the current state.
      large_image_view: this.largeImageView,
      // Project critiques: left-pane view and the Suggest-a-hang work in
      // progress (legacy keep/cut tags are carried until the tool is used).
      project_view: this.projectView,
      project_edit_tags: this.legacyEditTags ?? {},
      project_suggestion: this.projectSuggestion,
      // `prompts_expanded` is reused on the wire as the "More ideas
      // expanded" boolean — same field name (so the Ruby DraftNormalizer
      // UI_ALLOWED_KEYS whitelist doesn't need to change) but the new
      // UI binding. `prompts_hidden` is hard-coded false: the panel no
      // longer collapses entirely, and old in-flight drafts that have
      // `prompts_hidden: true` simply ignore that field on restore.
      ui: {
        prompts_hidden: false,
        prompts_expanded: !!this.moreIdeasExpanded,
      },
    };
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] draft-build-payload", {
        textLength: payload.critique_text.length,
        annotationCount: payload.annotations.length,
        imagesWithAnnotations: Object.keys(annotationsByImage).map(Number),
      });
    }
    return payload;
  }

  // Apply a server-loaded draft to in-memory state. Set
  // Edit-mode bootstrap. Mirrors the structure of `_restoreDraft` so
  // the same low-level annotation restore (`_restoreAnnotations`)
  // handles both flows. Read state from the post's serializer
  // attribute + parsed raw rather than from the drafts endpoint.
  //
  // Mostly synchronous: the post's `npn_visual_notes` serializer
  // attribute and id are already present on the model that the
  // post-menu button hands us. The text of a legacy post is not:
  // `post.raw` is missing after a page refresh, and may be older than
  // the post once someone corrected it. So `_loadWork` always fetches
  // it, and the workspace stays locked until `this.overallCritiqueText`
  // has it. v2 posts restore their text structurally from the payload.
  _initializeFromPost() {
    const post = this.editingPost;
    if (!post) {
      return;
    }
    const payload = post.npn_visual_notes;
    this._editedTextDigest = post.npn_critique_text_digest;
    this.hasUnplacedChanges = !!payload?.unplaced_changes;
    // Posts written under the v2 schema store overall critique + per-
    // image notes structurally in the payload, so we restore them
    // directly and never re-parse the prose body. When the post was
    // changed without the workspace, the server has put its words in
    // there. Older posts (v1 / no payload) fall back to parsing the raw
    // body into the OVERALL context — legacy critiques never had
    // separate image notes.
    const usesStructuredText =
      payload && Number(payload.schema_version) >= 2;

    if (usesStructuredText) {
      this.overallCritiqueText =
        typeof payload.overall_critique_text === "string"
          ? payload.overall_critique_text
          : "";
      this._restoreVoiceNoteFromPost(post);
    } else {
      this._loadWork();
    }

    if (payload) {
      // Versions belong to image 0, which need not be the head image.
      const versionSource =
        payload.sources?.find?.((entry) => entry?.image_index === 0)?.source ??
        payload.source;
      const versionKey = versionSource?.image_version_key ?? null;
      if (versionKey && this.versions.some((v) => v.key === versionKey)) {
        this._selectedVersionKey = versionKey;
      }
      // Multi-image edit restore. Annotations on a post written
      // after the multi-image rollout carry `image_index` per
      // entry (default 0); older single-image posts don't, and
      // _restoreAnnotationsByImage's flatAnnotations branch
      // buckets them all into image 0 so the legacy behaviour is
      // preserved. Active index defaults to 0 (primary image) on
      // edit-open so the canvas mounts against the same image the
      // post is anchored to.
      this._selectedImageIndex = 0;
      this._restoreAnnotationsByImage({
        flatAnnotations: payload.annotations,
        activeIndex: 0,
        versionKey,
      });
      // v2 per-image notes restore — read each image's commentary from
      // the payload's `sources` entries back into the cold-storage map
      // (and the active field for image 0). Legacy v1 payloads have no
      // `notes`, so the map stays empty and image notes start blank.
      this._restoreImageNotesFromPayload(payload);
      // Image-transform restore. Annotations were stored in post-
      // transform coordinate space, so we need to rebake the original
      // upload through the same transform before the canvas mounts.
      // Walk `sources` for per-image transforms when present; fall
      // back to the top-level `image_transform` for single-image
      // posts written before the multi-image transform rollout.
      this._restoreImageTransformsFromPayload(payload);
    }

    // Processing-example restore for the edit flow. Lives on the
    // post serializer as `npn_processing_example` independently of
    // visual notes; either, both, or neither may be present. Gated
    // by current eligibility — if the topic has since opted out or
    // the site setting flipped off, the existing field is dropped
    // here client-side; a subsequent edit will then clear the
    // server-side field via the explicit-null contract in the
    // update endpoint.
    const examplePayload = post.npn_processing_example;
    if (examplePayload && this.processingExampleAvailable) {
      const restored = normalizeProcessingExampleFromServer(examplePayload);
      if (restored) {
        this.processingExample = restored;
        // Open the modal on the example view by default when editing a
        // post that carries one — same rationale as the post-upload
        // auto-switch: surface the artifact the critic is about to
        // edit at full size. They can toggle back at any time.
        this.largeImageView = LARGE_IMAGE_VIEW_PROCESSING_EXAMPLE;
        // Auto-expand mobile Processing Example disclosure so the
        // edit-mode user immediately sees the artifact controls.
        this.mobileProcessingExampleOpen = true;
      }
    }

    // Same rationale for the Visual tools disclosure on edit-mode
    // restore: if the post had annotations, surface the toolbar so
    // the user can edit them without an extra tap.
    if (this.hasVisualAnnotations) {
      this.mobileVisualToolsOpen = true;
    }

    // Reveal Image Notes when editing a critique that already carries
    // image-specific content or resumed in the image context — the tab
    // must be present immediately and never hide existing text.
    if (
      this.activeWritingContext === WRITING_CONTEXT_IMAGE ||
      this.hasAnyImageAnnotations ||
      this.hasAnyImageNotes
    ) {
      this._imageNotesRevealed = true;
    }
  }

  // The post model gets the text too, for its voice note.
  _restorePostRaw({ raw, npn_critique_text_digest, npn_voice_note }) {
    const post = this.editingPost;
    post.raw = raw;
    this._editedTextDigest = npn_critique_text_digest;
    if (!post.npn_visual_notes && !post.npn_processing_example) {
      const { text, voiceNote, versionKey } = readVoiceCritique({
        raw,
        payload: npn_voice_note,
        versions: this.versions,
      });
      this.overallCritiqueText = text;
      this.voiceNote = voiceNote;
      this._selectedVersionKey = versionKey;
      return;
    }
    this.overallCritiqueText = this._parseCritiqueTextFromRaw(raw);
    this._restoreVoiceNoteFromPost(this.editingPost);
  }

  // Helper for `_initializeFromPost`. Strips the heading + image
  // blocks from the post body so the textarea reopens with just the
  // critic's prose. A reply may carry up to TWO image blocks in the
  // standard order — visual notes, then processing example — and we
  // iteratively strip whichever ones are present. If the format has
  // drifted (hand-edited post, text-only critique), returns the raw
  // unchanged so the user can hand-fix it.
  _parseCritiqueTextFromRaw(raw) {
    if (!raw) {
      return "";
    }
    // Three body shapes live in the database:
    //
    //   PER-IMAGE (current): each image block is heading +
    //   per-image prose paragraphs + image markdown. General prose
    //   sits at the top, then each image's section follows. Edit
    //   needs to recover ALL the prose — general + per-image —
    //   into one textarea while dropping synthetic lines.
    //
    //   TEXT-FIRST (intermediate): text at the top, then sequential
    //   "heading + image" blocks with no per-image prose. The same
    //   strip-headings-and-images logic recovers it correctly.
    //
    //   LEGACY VISUAL-FIRST (pre-multi-image): heading + image at
    //   the start, then the critique text. Same logic — strip the
    //   leading heading + image, prose at the tail survives.
    //
    // Approach: strip the lines of the workspace's own images, known
    // by their description, and of the voice note, which is restored
    // on its own. Strip heading lines (English "Visual notes" /
    // "Processing example" prefixes ending with ":"), then collapse
    // blank-line runs. What remains is the critic's prose in original
    // order, with the photographs they put into it.
    const lines = raw.split("\n");
    const out = [];
    const ownImages = [
      i18n("npn_critique_reply.modal.visual_notes_alt"),
      i18n("npn_critique_reply.modal.processing_example.image_alt"),
    ];
    const stored = voiceNoteFromPayload(this.editingPost.npn_voice_note);
    const voiceNote = raw.includes(stored?.shortUrl)
      ? stored
      : parseVoiceNoteFromRaw(raw);
    const uploadLineRe = /^!\[([^\]|]*)[^\]]*\]\((upload:\/\/[^\s)]+)\)\s*$/;
    const headingPrefixRe =
      /^(Visual notes\b|Processing Example\b|Processing example based on\b).*:\s*$/;
    for (const line of lines) {
      const [, description, address] = line.match(uploadLineRe) ?? [];
      if (
        ownImages.includes(description) ||
        (address && address === voiceNote?.shortUrl)
      ) {
        continue;
      }
      if (headingPrefixRe.test(line.trim())) {
        continue;
      }
      out.push(line);
    }
    return out.join("\n").replace(/\n{3,}/g, "\n\n").trim();
  }

  // `_restoringDraft` first so the didUpdate autosave hook ignores
  // the burst of setter calls — we don't want to immediately PUT
  // back the same payload we just GET'd.
  _restoreDraft(draft) {
    this._restoringDraft = true;

    try {
      // v2 overall critique text, falling back to the legacy
      // `critique_text` so a v1 draft restores its body into the
      // overall context rather than losing it. Image notes are
      // restored alongside annotations below.
      const wroteMeanwhile = !!this.overallCritiqueText.trim();
      this._restoreOverallText(
        draft.overall_critique_text ?? draft.critique_text ?? ""
      );
      // Restore the last-active writing context (defaults to overall),
      // but leave a critic who is writing where they are.
      this.activeWritingContext =
        draft.active_writing_context === WRITING_CONTEXT_IMAGE &&
        !wroteMeanwhile
          ? WRITING_CONTEXT_IMAGE
          : WRITING_CONTEXT_OVERALL;

      // Restore the multi-image picker selection BEFORE we apply the
      // version key, because secondary images (index >= 1) ignore the
      // version chain — applying the version first would briefly point
      // at a revision URL on the wrong image. Clamp to the available
      // submission images so an out-of-bounds saved index (e.g. an
      // image got removed from the submission) falls back to 0.
      const rawIndex = draft.selected_image_index;
      if (Number.isInteger(rawIndex) && rawIndex >= 0) {
        const count = this.submissionImages.length;
        if (count === 0 || rawIndex < count) {
          this._selectedImageIndex = rawIndex;
        }
      }

      const versionKey = draft.selected_image_version_key ?? null;
      const versionIsGone =
        !!versionKey && !this.versions.some((v) => v.key === versionKey);

      // Apply the saved version selection (or leave the current one
      // alone for a "no version specified" draft).
      if (versionKey && !versionIsGone) {
        this._selectedVersionKey = versionKey;
      }
      // Only the first photograph has versions. When the one that was
      // marked is gone, its marks and rotation have nothing to sit on, but
      // everything else in the draft still applies.
      const visual = versionIsGone
        ? this._withoutFirstPhotographsMarks(draft)
        : draft;
      // Multi-image restore: prefer the explicit map when present
      // (drafts saved after the multi-image rollout), fall back to
      // the flat array (legacy drafts) where each entry's
      // image_index — defaulting to 0 — drives the bucketing.
      this._restoreAnnotationsByImage({
        annotationsByImage: visual.annotations_by_image,
        flatAnnotations: visual.annotations,
        activeIndex: this._selectedImageIndex,
        versionKey: versionIsGone ? this.selectedVersionKey : versionKey,
      });
      // Per-image notes restore from the draft's image_notes_by_image
      // map. Runs after the active index is set so the active field
      // reflects the right image.
      this._restoreImageNotesFromDraft(draft);
      // Image-transform restore. Drafts written after the
      // rotate/flip rollout carry per-image transforms in
      // `image_transforms_by_image` and a top-level
      // `image_transform` mirror for image 0. Earlier drafts have
      // neither; in that case the rebake step is a no-op.
      this._restoreImageTransformsFromDraft(visual);

      // Notice when a newer revision exists than the one the draft
      // was started on — informational, not blocking.
      const defaultKey = this.imageVersions?.default_key;
      if (versionIsGone) {
        this.draftRestoreNotice = "image_version_missing";
      } else if (versionKey && defaultKey && versionKey !== defaultKey) {
        const savedVersion = this.versions.find((v) => v.key === versionKey);
        this.draftRestoreNotice = {
          kind: "image_version_outdated",
          label: savedVersion?.label ?? versionKey,
        };
      } else {
        this.draftRestoreNotice = "restored";
      }

      if (draft.ui && typeof draft.ui === "object") {
        // `prompts_expanded` carries the More-ideas-expanded boolean
        // on the wire (see `_buildDraftPayload`). `prompts_hidden`
        // is legacy and intentionally ignored — the section no
        // longer collapses entirely.
        if (typeof draft.ui.prompts_expanded === "boolean") {
          this.moreIdeasExpanded = draft.ui.prompts_expanded;
        }
      }

      // Processing-example restore. Gated by current eligibility so
      // a draft saved when the feature was enabled doesn't surface
      // an upload after the photographer opts out or the admin
      // turns the setting off. The example is silently dropped
      // rather than retained-but-hidden so it can't bleed into the
      // next save.
      // Voice note. Restored even when the experiment has since been
      // turned off — the recording exists and would otherwise be lost
      // silently; the critic can still post or (via edit) remove it.
      const draftVoiceNote = voiceNoteFromPayload(draft.voice_note);
      if (draftVoiceNote) {
        this.voiceNote = draftVoiceNote;
      }

      if (draft.processing_example && this.processingExampleAvailable) {
        this.processingExample = normalizeProcessingExampleFromServer(
          draft.processing_example
        );
        if (this.processingExample) {
          // Auto-expand the mobile Processing Example disclosure when
          // a draft restores with an existing upload — otherwise the
          // user would have to tap twice (open + Replace/Remove) to
          // act on the example they previously uploaded.
          this.mobileProcessingExampleOpen = true;
        }
      }

      // Auto-expand the mobile Visual tools disclosure when restoring
      // annotations so the toolbar isn't hidden behind a closed
      // summary above the (just-restored) markers on the image.
      if (this.hasVisualAnnotations) {
        this.mobileVisualToolsOpen = true;
      }

      // Large-image view restore. The draft may carry a persisted
      // selection ("reference" or "processing_example"); fall back to
      // the auto-switch default — show the example when one exists,
      // otherwise the reference. Guard against an upload that was
      // dropped above (eligibility-gated): can't view an example
      // we don't have.
      // Project critiques: restore the wall/open-image view and the
      // keep/cut tags (the server already whitelisted both).
      this.projectView =
        draft.project_view === PROJECT_VIEW_FOCUS
          ? PROJECT_VIEW_FOCUS
          : PROJECT_VIEW_WALL;
      this.projectSuggestion = draft.project_suggestion ?? null;
      const legacyTags = draft.project_edit_tags ?? {};
      this.legacyEditTags =
        !this.projectSuggestion && Object.keys(legacyTags).length
          ? { ...legacyTags }
          : null;

      const savedView = draft.large_image_view;
      if (savedView && LARGE_IMAGE_VIEWS.includes(savedView)) {
        this.largeImageView =
          savedView === LARGE_IMAGE_VIEW_PROCESSING_EXAMPLE &&
          !this.hasProcessingExample
            ? LARGE_IMAGE_VIEW_REFERENCE
            : savedView;
      } else if (this.hasProcessingExample) {
        this.largeImageView = LARGE_IMAGE_VIEW_PROCESSING_EXAMPLE;
      } else {
        this.largeImageView = LARGE_IMAGE_VIEW_REFERENCE;
      }

      // Reveal Image Notes immediately when resuming a draft that already
      // has image-specific content (annotations or notes text) or was last
      // editing image notes — so the tab is present on resume and existing
      // text is never hidden.
      if (
        this.activeWritingContext === WRITING_CONTEXT_IMAGE ||
        this.hasAnyImageAnnotations ||
        this.hasAnyImageNotes
      ) {
        this._imageNotesRevealed = true;
      }
    } finally {
      // Defer clearing the restoring flag until the next microtask so
      // the didUpdate hook sees one stable signature this render.
      queueMicrotask(() => {
        this._restoringDraft = false;
      });
    }
  }

  // Puts the draft's text in front of what the critic wrote while it was on
  // its way, and leaves their caret where it is.
  _restoreOverallText(text) {
    const written = this.overallCritiqueText;
    if (!written.trim()) {
      this.overallCritiqueText = text;
      return;
    }
    if (!text.trim()) {
      return;
    }

    // In place, if the rich editor already shows what was written. Undo must
    // not take the draft away again. With `addToHistory` on the insert itself
    // the editor wouldn't tell us about the change, so it goes in as something
    // that follows from a transaction with it.
    const tm = this.#textManipulation;
    const doc =
      tm?.view &&
      tm.value.trim() === written.trim() &&
      tm.tryConvertFromMarkdown(text);
    if (doc) {
      const { tr } = tm.view.state;
      tm.view.dispatch(
        tr
          .insert(0, doc.content)
          .setMeta(
            "appendedTransaction",
            tm.view.state.tr.setMeta("addToHistory", false)
          )
      );
      if (this.overallCritiqueText !== written) {
        return;
      }
    }

    const textarea = document.activeElement?.matches?.(
      ".npn-critique-reply-modal textarea"
    )
      ? document.activeElement
      : null;
    const [fromStart, fromEnd] = textarea
      ? [textarea.selectionStart, textarea.selectionEnd].map(
          (caret) => textarea.value.length - caret
        )
      : [];
    this.overallCritiqueText = `${text.trimEnd()}\n\n${written}`;
    if (textarea) {
      schedule("afterRender", () => {
        const { length } = textarea.value;
        textarea.setSelectionRange(length - fromStart, length - fromEnd);
      });
    }
  }

  _withoutFirstPhotographsMarks(draft) {
    const others = (byImage) =>
      Object.fromEntries(
        Object.entries(byImage ?? {}).filter(([index]) => index !== "0")
      );
    return {
      annotations_by_image:
        draft.annotations_by_image && others(draft.annotations_by_image),
      annotations: draft.annotations?.filter((a) => a?.image_index > 0),
      image_transforms_by_image: others(draft.image_transforms_by_image),
    };
  }

  _restoreAnnotations(annotations, versionKey) {
    const snapshot = this._buildSnapshotFromAnnotations(annotations, versionKey);
    this._restoreAnnotationsFromSnapshot(snapshot);
    this._bumpIdCountersFromSnapshot(snapshot);
    if (snapshot.crop?.aspectRatio) {
      this.cropAspectRatio = snapshot.crop.aspectRatio;
    }
    this.cropSelected = !!snapshot.crop;
  }

  // Multi-image draft restore. Accepts either:
  //   - `annotationsByImage`: { 0: [...], 1: [...], ... }  (preferred,
  //      set by the multi-image draft payload), OR
  //   - `flatAnnotations`: a single array whose entries carry
  //     `image_index` (back-compat for drafts written before the map
  //     existed).
  // Builds a snapshot for each image and stashes them in
  // `_annotationsByImageIndex`. Then restores the active image's
  // tracked fields from its snapshot.
  _restoreAnnotationsByImage({
    annotationsByImage,
    flatAnnotations,
    activeIndex,
    versionKey,
  }) {
    const grouped = {};
    if (annotationsByImage && typeof annotationsByImage === "object") {
      for (const [key, list] of Object.entries(annotationsByImage)) {
        const idx = Number.parseInt(key, 10);
        if (Number.isInteger(idx) && idx >= 0 && Array.isArray(list)) {
          grouped[idx] = list;
        }
      }
    } else if (Array.isArray(flatAnnotations)) {
      for (const entry of flatAnnotations) {
        const idx = Number.isInteger(entry?.image_index)
          ? entry.image_index
          : 0;
        if (!grouped[idx]) {
          grouped[idx] = [];
        }
        grouped[idx].push(entry);
      }
    }

    // Build snapshots for each image and stash them. Active image is
    // populated last so the tracked-field restore reflects the right
    // snapshot.
    this._annotationsByImageIndex.clear();
    const activeIdx = Number.isInteger(activeIndex)
      ? activeIndex
      : this._selectedImageIndex;
    let activeSnapshot = null;
    for (const [idxKey, list] of Object.entries(grouped)) {
      const idx = Number.parseInt(idxKey, 10);
      const snapshot = this._buildSnapshotFromAnnotations(list, versionKey);
      this._annotationsByImageIndex.set(idx, snapshot);
      if (idx === activeIdx) {
        activeSnapshot = snapshot;
      }
    }
    this._restoreAnnotationsFromSnapshot(activeSnapshot);
    if (activeSnapshot) {
      this._bumpIdCountersFromSnapshot(activeSnapshot);
      if (activeSnapshot.crop?.aspectRatio) {
        this.cropAspectRatio = activeSnapshot.crop.aspectRatio;
      }
      this.cropSelected = !!activeSnapshot.crop;
    }
  }

  // Restore per-image notes text from a posted v2 payload's `sources`
  // entries into the cold-storage map, and the active field for the
  // currently-selected image. v1 payloads carry no `notes`, so the map
  // stays empty (image notes start blank). Call after _selectedImageIndex
  // is set so the active field reflects the right image.
  _restoreImageNotesFromPayload(payload) {
    this._imageNotesByImageIndex.clear();
    const sources = Array.isArray(payload?.sources) ? payload.sources : [];
    for (const entry of sources) {
      const idx = Number.isInteger(entry?.image_index) ? entry.image_index : 0;
      const notes = typeof entry?.notes === "string" ? entry.notes : "";
      if (notes.trim().length > 0) {
        this._imageNotesByImageIndex.set(idx, notes);
      }
    }
    this._activeImageNotes =
      this._imageNotesByImageIndex.get(this._selectedImageIndex) ?? "";
  }

  // Restore per-image notes text from a saved draft's
  // `image_notes_by_image` map ({ "0": "...", ... }). Mirrors the
  // payload restore above but reads the draft shape. Call after
  // _selectedImageIndex is restored.
  _restoreImageNotesFromDraft(draft) {
    this._imageNotesByImageIndex.clear();
    const map = draft?.image_notes_by_image;
    if (map && typeof map === "object") {
      for (const [key, value] of Object.entries(map)) {
        const idx = Number.parseInt(key, 10);
        if (!Number.isInteger(idx) || idx < 0) {
          continue;
        }
        const notes = typeof value === "string" ? value : "";
        if (notes.trim().length > 0) {
          this._imageNotesByImageIndex.set(idx, notes);
        }
      }
    }
    this._activeImageNotes =
      this._imageNotesByImageIndex.get(this._selectedImageIndex) ?? "";
  }

  // Restore rotate/flip state from a post payload's `sources` array
  // (per-image) or top-level `image_transform` field (legacy single-
  // image). Walks each transform, rebakes the original upload, and
  // caches the data URL so the Konva stage mounts against the
  // already-transformed bitmap.
  _restoreImageTransformsFromPayload(payload) {
    if (!payload || typeof payload !== "object") {
      return;
    }
    const entries = new Map();
    // Prefer per-image sources when present — that's the canonical
    // place transforms live in multi-image posts. The top-level
    // `image_transform` field is a legacy mirror of the head entry,
    // so re-reading it would risk double-applying or routing to the
    // wrong image (the head may be a non-primary submission image).
    if (Array.isArray(payload.sources) && payload.sources.length > 0) {
      for (const entry of payload.sources) {
        if (!entry || typeof entry !== "object") {
          continue;
        }
        const idx = Number.isInteger(entry.image_index) ? entry.image_index : 0;
        const t = normalizeTransform(entry.image_transform);
        if (!isIdentityTransform(t)) {
          entries.set(idx, t);
        }
      }
    } else {
      // Pure legacy fallback: no `sources` array means the post was
      // written before the multi-image rollout, so the top-level
      // `image_transform` (if present) describes image 0.
      const t = normalizeTransform(payload.image_transform);
      if (!isIdentityTransform(t)) {
        entries.set(0, t);
      }
    }
    this._applyRestoredImageTransforms(entries);
  }

  // Same idea for draft payloads, which use the flat
  // `image_transform` field for image 0 plus an
  // `image_transforms_by_image` map for image 1+.
  _restoreImageTransformsFromDraft(draft) {
    if (!draft || typeof draft !== "object") {
      return;
    }
    const entries = new Map();
    if (draft.image_transforms_by_image && typeof draft.image_transforms_by_image === "object") {
      for (const [key, value] of Object.entries(draft.image_transforms_by_image)) {
        const idx = Number.parseInt(key, 10);
        if (!Number.isInteger(idx) || idx < 0) {
          continue;
        }
        const t = normalizeTransform(value);
        if (!isIdentityTransform(t)) {
          entries.set(idx, t);
        }
      }
    }
    if (!entries.has(0)) {
      const t = normalizeTransform(draft.image_transform);
      if (!isIdentityTransform(t)) {
        entries.set(0, t);
      }
    }
    this._applyRestoredImageTransforms(entries);
  }

  // Shared restore. For each non-identity transform, rebake the
  // original source through the canvas pipeline so `effectiveImageUrl`
  // serves the post-transform bitmap. Annotations have already been
  // restored in transformed coordinate space (they were stored that
  // way at post/save time), so no coordinate mapping is needed here.
  // Errors during rebake fall back silently — the canvas still
  // mounts on the original orientation, and the annotation positions
  // will look wrong but the post text and edit flow stay usable.
  async _applyRestoredImageTransforms(entries) {
    if (!entries || entries.size === 0) {
      return;
    }
    // All of them at once: one that came later would look like a change made
    // by the critic.
    for (const [imageIndex, transform] of entries) {
      // Record the transform so the per-image snapshot map and the
      // active-image getter both reflect it. _switchImage reads from
      // this map when the picker moves to a non-active image.
      if (imageIndex === this._selectedImageIndex) {
        this._imageTransform = { ...transform };
      } else {
        this._imageTransformsByImageIndex.set(imageIndex, { ...transform });
      }
    }
    for (const [imageIndex, transform] of entries) {
      // Rebake the original source. Fire-and-forget per image — the
      // tracked-Map update at the end is what triggers a re-render.
      try {
        const original = await this._loadOriginalImageElement(imageIndex);
        const rebaked = await applyTransformToImage(original, transform);
        const nextMap = new Map(this._transformedImageUrls);
        nextMap.set(imageIndex, rebaked.src);
        this._transformedImageUrls = nextMap;
      } catch (e) {
        if (this.siteSettings.npn_critique_reply_debug_enabled) {
          // eslint-disable-next-line no-console
          console.warn(
            "[npn-critique-reply] restore-image-transform failed",
            { imageIndex, transform, error: e }
          );
        }
      }
    }
  }

  // Convert a list of annotation objects (whatever their image_index)
  // into a single-image snapshot. Reuses the existing per-kind
  // converters so the restore logic stays identical to the legacy
  // path. image_index is intentionally ignored here — callers are
  // expected to have grouped by index already.
  _buildSnapshotFromAnnotations(annotations, versionKey) {
    const list = Array.isArray(annotations) ? annotations : [];
    const synthPayload = {
      source: { image_version_key: versionKey ?? null },
      annotations: list,
    };
    const pins = annotationsToPins(synthPayload);
    const notes = pins.map((p) => ({
      number: p.number,
      xPct: p.xPct,
      yPct: p.yPct,
      note: p.note ?? null,
    }));
    const cropEntry = list.find((a) => a?.kind === "crop");
    const crop = cropEntry ? annotationToCrop(cropEntry) : null;
    const eyePaths = list
      .filter((a) => a?.kind === "eye_path")
      .map((entry) => annotationToEyePath(entry))
      .filter((p) => p && (p.points?.length ?? 0) > 0);
    return {
      notes,
      crop,
      eyePaths,
      attentionPulls: annotationsToAttentionPulls(synthPayload),
      strongAreas: annotationsToStrongAreas(synthPayload),
      directionArrows: annotationsToDirectionArrows(synthPayload),
      relationshipArrows: annotationsToRelationshipArrows(synthPayload),
    };
  }

  // Bump the per-kind id counters past any ids in the restored
  // snapshot so newly-created markers don't collide with restored
  // ones. Pulled out of the legacy _restoreAnnotations so both the
  // single-image and multi-image restore paths can share it.
  _bumpIdCountersFromSnapshot(snapshot) {
    if (!snapshot) {
      return;
    }
    this._attentionPullIdCounter = (snapshot.attentionPulls ?? []).reduce(
      (max, p) => Math.max(max, extractIdSuffix(p.id) ?? 0),
      this._attentionPullIdCounter ?? 0
    );
    this._strongAreaIdCounter = (snapshot.strongAreas ?? []).reduce(
      (max, s) => Math.max(max, extractIdSuffix(s.id) ?? 0),
      this._strongAreaIdCounter ?? 0
    );
    this._directionArrowIdCounter = (snapshot.directionArrows ?? []).reduce(
      (max, a) => Math.max(max, extractIdSuffix(a.id) ?? 0),
      this._directionArrowIdCounter ?? 0
    );
    this._relationshipArrowIdCounter = (
      snapshot.relationshipArrows ?? []
    ).reduce(
      (max, a) => Math.max(max, extractIdSuffix(a.id) ?? 0),
      this._relationshipArrowIdCounter ?? 0
    );
  }

  // Called by the didUpdate modifier whenever `draftSignature`
  // changes. Skips the no-op restore burst at the start of the
  // session and forwards to the per-topic debounce timer.
  @action
  scheduleDraftAutosave() {
    if (!this.draftsEnabled || this._restoringDraft) {
      return;
    }
    this._autosaver?.schedule();
  }

  @action
  discardDraft() {
    this.dialog.confirm({
      message: i18n("npn_critique_reply.modal.drafts.discard_confirm_message"),
      confirmButtonLabel: "npn_critique_reply.modal.drafts.discard_confirm_yes",
      cancelButtonLabel: "npn_critique_reply.modal.drafts.discard_confirm_no",
      didConfirm: () => {
        this._discarding = this._performDiscardDraft();
      },
    });
  }

  async _performDiscardDraft() {
    const topicId = this.topic?.id;
    this._autosaver?.cancel?.();
    this._settling++;
    this._unsettled = false;
    this.errorMessage = null;
    // Nothing may save the work while the delete is on its way, and closing
    // the workspace doesn't ask about it.
    this._givenUp = true;
    this._savedWork = null;
    // Broadcast immediately so sibling entry-points flip back to
    // "Start" copy without waiting for the DELETE round-trip.
    if (this.draftHasSaved) {
      this._broadcastDraftChanged(false);
    }
    try {
      if (topicId) {
        // The words go also when the connection hangs.
        await Promise.race([deleteServerDraft(topicId), wait(DISCARD_MS)]);
      }
    } catch (_e) {
      // Network failure — still clear local state so the user isn't
      // stuck staring at a draft they asked to throw away.
    }
    if (this._destroyed) {
      return;
    }
    this._givenUp = false;
    this._restoringDraft = true;
    // What comes next is another critique.
    this._posted = null;
    this._postKeys = new PostKeys();
    this._uploads.cancelAll();
    // Both writing contexts reset to a clean start.
    this.overallCritiqueText = "";
    this._activeImageNotes = "";
    this._imageNotesByImageIndex.clear();
    this.activeWritingContext = WRITING_CONTEXT_OVERALL;
    this.notes = [];
    this.crop = null;
    this.eyePaths = [];
    this._activeEyePathId = null;
    this._eyePathStarterInserted = false;
    this.attentionPulls = [];
    this.strongAreas = [];
    this.directionArrows = [];
    this.relationshipArrows = [];
    // The live arrays above are only the ACTIVE image's marks. In a
    // multi-image critique every other image's annotations live in the
    // per-image snapshot map; clear it too, or Discard would wipe just
    // the current image and leave the other images' marks intact (they
    // reappear the moment the critic flips back to those images).
    this._annotationsByImageIndex.clear();
    this.cropSelected = false;
    this.selectedEyePathId = null;
    this.selectedPinNumber = null;
    this.selectedAttentionPullId = null;
    this.selectedStrongAreaId = null;
    this.selectedDirectionArrowId = null;
    this.selectedRelationshipArrowId = null;
    // Dismiss any open describe-popover (the small text input for
    // labelling a pin / area / arrow / eye path). Without this, the
    // popover stays floating over a now-empty workspace after Discard.
    this.pendingPin = null;
    this.pendingPinNoteText = "";
    this.pendingAttentionPullPopover = null;
    this.pendingAttentionPullPopoverText = "";
    this.pendingStrongAreaPopover = null;
    this.pendingStrongAreaPopoverText = "";
    this.pendingEyePathPopover = null;
    this.pendingEyePathPopoverText = "";
    this.pendingDirectionArrowPopover = null;
    this.pendingDirectionArrowPopoverText = "";
    this.pendingRelationshipArrowPopover = null;
    this.pendingRelationshipArrowPopoverText = "";
    this.pendingCropPopover = null;
    this.pendingCropPopoverText = "";
    // Rotate/flip is workspace state too — clear every image's
    // transform and drop the rebaked bitmaps so the displayed image
    // (effectiveImageUrl) falls back to the original orientation.
    this._imageTransform = { ...IDENTITY_TRANSFORM };
    this._imageTransformsByImageIndex.clear();
    this._transformedImageUrls = new Map();
    // Processing example is part of the workspace state too — wipe it
    // here so Discard draft returns the modal to a true clean-start,
    // not "everything except the uploaded example".
    this.processingExample = null;
    this.processingExampleError = null;
    this.keptExample = null;
    this._uploadingExample = null;
    // …and so is the voice note, also one that isn't uploaded yet.
    this.voiceNote = null;
    if (this._voiceBusy) {
      this._take.discard();
    }
    this.largeImageView = LARGE_IMAGE_VIEW_REFERENCE;
    this.projectView = PROJECT_VIEW_WALL;
    this.projectSuggestion = null;
    this.legacyEditTags = null;
    // Reset the mobile disclosures to their fresh-modal defaults: the
    // Visual tools panel stays expanded (its default), the Processing
    // Example collapses since there's nothing left to surface.
    this.mobileVisualToolsOpen = true;
    this.mobileProcessingExampleOpen = false;
    this.draftRestoreNotice = null;
    this.draftStatus = DRAFT_STATUS.IDLE;
    this.draftHasSaved = false;
    this._saidDraftStatus = null;
    this._rememberSavedWork();
    queueMicrotask(() => {
      this._restoringDraft = false;
    });
  }

  // Called from success paths in Post Critique and Edit in Composer.
  // Stops the autosaver and removes the server-side draft, after any save
  // that is still on its way. A draft with other words stays: another tab may
  // have written more. Failures here are silent — the
  // worst case is a stale draft that gets garbage-collected by the
  // TTL cleanup down the line.
  async _clearDraftAfterSuccess() {
    if (!this.draftsEnabled) {
      return;
    }
    const topicId = this.topic?.id;
    if (!topicId) {
      return;
    }
    this._autosaver?.destroy();
    // Tell sibling entry-points the draft is gone even if the DELETE
    // request itself fails — the modal is closing on success either
    // way, and the next page render will reconcile with the server.
    this._broadcastDraftChanged(false);
    try {
      if (await deleteServerDraft(topicId, this._postKeys.posted)) {
        this._broadcastDraftChanged(true);
      }
    } catch (_e) {
      // Silent — the toast already says "critique posted".
    }
  }

  <template>
    <DModal
      @title={{i18n "npn_critique_reply.modal.title"}}
      @closeModal={{@closeModal}}
      @beforeClose={{this.beforeClose}}
      {{! Enter / Shift+Enter must stay newlines in the writing surface.
          DModal otherwise clicks the primary footer button on Enter
          unless focus is in a <form>/<textarea>/select-kit — and the
          rich DEditor (ProseMirror) is a contenteditable <div>, so it
          slips past that exclusion and Enter fires "Preview Critique".
          We have an explicit primary button, so submit-on-Enter is
          never wanted here. }}
      @submitOnEnter={{false}}
      class={{this.modalClassNames}}
      style={{this.dockedStyle}}
      {{didInsert this.registerOpenInstance}}
    >
      <:aboveHeader>
        {{! Composer-style top-edge grippie. Drag to grow/shrink the
            docked panel; arrow keys nudge it for keyboard users. Only
            rendered in the docked experiment. The named block itself
            must stay unconditional because Glimmer forbids conditionally
            rendering a named block, so the guard lives inside. Keep this
            comment free of template-token characters. }}
        {{#if this.dockedExperimentEnabled}}
          <div
            class="npn-critique-reply-modal__resizer"
            role="separator"
            aria-orientation="horizontal"
            aria-label={{i18n "npn_critique_reply.modal.docked.resize"}}
            tabindex="0"
            {{on "pointerdown" this.startDockedResize}}
            {{on "keydown" this.nudgeDockedResize}}
          >
            <span class="npn-critique-reply-modal__resizer-grip"></span>
          </div>
        {{/if}}
      </:aboveHeader>

      <:headerBelowTitle>
        {{! Maximize / restore the workspace, mirroring the standard
            composer's fullscreen toggle (expand / compress). Desktop only
            — on mobile the modal is already full-screen, so the control is
            hidden via CSS. Layout-only; never touches the draft. }}
        <DButton
          class="btn-transparent toggle-fullscreen npn-critique-reply-modal__fullscreen-toggle"
          {{! NOT prefixed with iconPrefix: `fullscreenIcon` is a Discourse
              CUSTOM icon (discourse-expand / discourse-compress), not a
              FontAwesome one, so there's no `fal-` weight variant — a
              prefix would point at a nonexistent symbol and render blank. }}
          @icon={{this.fullscreenIcon}}
          @action={{this.toggleFullscreen}}
          @translatedAriaLabel={{this.fullscreenLabel}}
          @translatedTitle={{this.fullscreenLabel}}
          aria-pressed={{if this.isFullscreen "true" "false"}}
        />
        {{! Minimize sits in the header next to the X, styled like the
            composer's collapse control (transparent, angles-down). It
            force-saves the draft and drops a "Critique in progress" dock
            on the topic so the critic can step away and come back without
            fear of losing work. Only when drafts are enabled (the dock
            resumes from the server draft) and not in preview. }}
        {{#if this.canMinimize}}
          <DButton
            class="btn-transparent toggle-minimize npn-critique-reply-modal__minimize"
            @icon="angles-down"
            @action={{this.minimize}}
            @ariaLabel="npn_critique_reply.modal.minimize.label"
            @title="npn_critique_reply.modal.minimize.title"
            @disabled={{this.isPosting}}
            @isLoading={{this._minimizing}}
          />
        {{/if}}
        {{! In Larger Image (Visual Focus) mode the close X is hidden
            (it would otherwise read as "close the whole critique" when
            it actually just exits the large view). Surface an explicit
            "Return to Critique" here instead, beside Minimize. }}
        {{#if this.visualFocusMode}}
          <DButton
            class="btn-flat npn-critique-reply-modal__return-to-critique"
            @action={{this.toggleVisualFocusMode}}
            @icon="arrow-left"
            @label="npn_critique_reply.modal.visual_focus.exit"
            @title="npn_critique_reply.modal.visual_focus.exit_title"
            @disabled={{this.isPosting}}
          />
        {{/if}}
      </:headerBelowTitle>

      {{! Outside the scrolling body, so that it is always in view and never
          covers the line someone is writing. }}
      <:belowHeader>
        {{#if this.workLoadFailed}}
          <div
            class="npn-critique-reply-modal__draft-notice
              npn-critique-reply-modal__draft-notice--load-failed"
            role="alert"
          >
            <p>{{this.workLoadFailedMessage}}</p>
            <DButton
              class="btn-primary npn-critique-reply-modal__load-work"
              @action={{this._loadWork}}
              @isLoading={{this.workLoading}}
              @label="npn_critique_reply.modal.loading.try_again"
            />
            {{#unless this.isEditing}}
              <DButton
                class="btn-default npn-critique-reply-modal__start-fresh"
                @action={{this.startFresh}}
                @label="npn_critique_reply.modal.loading.start_fresh"
              />
            {{/unless}}
          </div>
        {{else if this.workLoadSlow}}
          <div class="npn-critique-reply-modal__loading" role="status">
            <span>
              <span class="spinner small"></span>
              {{this.workLoadMessage}}
            </span>
          </div>
        {{/if}}
      </:belowHeader>

      <:body>
        {{! Hidden autosave anchor. didUpdate fires whenever any
            draft-relevant tracked state changes (via draftSignature),
            and the scheduler debounces the actual PUT. Keeps every
            mutator path autosave-aware without threading an explicit
            schedule() call through 20+ action methods. }}
        <span
          hidden="true"
          aria-hidden="true"
          {{didUpdate this.scheduleDraftAutosave this.draftSignature}}
        ></span>

        {{! Floating Quote button — appears when the user selects
            text inside Photographer's Notes. position: fixed +
            inline top/left from _quoteButtonPosition (viewport
            pixels). Rendered at body root so it isn't clipped by
            panel overflow. }}
        {{#if this._quoteButtonPosition}}
          <button
            type="button"
            class="btn btn-default btn-icon-text
              npn-critique-reply-modal__quote-button"
            style="position: fixed; top: {{this._quoteButtonPosition.top}}px;
              left: {{this._quoteButtonPosition.left}}px;"
            aria-label={{i18n
              "npn_critique_reply.modal.photographers_notes.quote_aria"
            }}
            {{on "mousedown" this.insertQuoteFromPhotographersNotes}}
          >
            {{dIcon "quote-left"}}
            <span class="d-button-label">
              {{i18n "npn_critique_reply.modal.photographers_notes.quote"}}
            </span>
          </button>
        {{/if}}

        {{! The Photographer's Notes overlay panel is rendered inside the
            two-pane layout (as a grid sibling of the write column) so it
            covers ONLY the right writing pane — the reference image and
            visual tools on the left stay visible. See below. }}

        {{#if this.draftImageVersionMissingMessage}}
          <div
            class="npn-critique-reply-modal__draft-notice
              npn-critique-reply-modal__draft-notice--image-missing"
            role="status"
          >
            {{this.draftImageVersionMissingMessage}}
          </div>
        {{/if}}
        {{#if this.hasUnplacedChanges}}
          <div
            class="npn-critique-reply-modal__draft-notice
              npn-critique-reply-modal__draft-notice--unplaced-changes"
            role="status"
          >
            {{i18n "npn_critique_reply.modal.unplaced_changes"}}
          </div>
        {{/if}}
        {{#if this.draftImageVersionOutdatedMessage}}
          <div
            class="npn-critique-reply-modal__draft-notice
              npn-critique-reply-modal__draft-notice--image-outdated"
            role="status"
          >
            {{this.draftImageVersionOutdatedMessage}}
          </div>
        {{/if}}

        <div
          class="npn-critique-reply-modal__layout
            {{if (or this.workLoadSlow this.workLoadFailed) '--waiting'}}"
          inert={{and this.workPending this.isEditing}}
        >
          {{! Left pane wraps the image column AND the Processing
              Example row so they share a single scroll context,
              independent from the writing pane on the right.
              Without this wrapper, the modal-body scroll would tie
              the two columns together: scrolling long write-col
              content would shift the Processing Example up under
              the (sticky) image. With the wrapper, the left and
              right panes each get overflow:auto and scroll
              independently. }}
          {{#if (or this.hasImage this.isProjectCritique)}}
            <div
              class="npn-critique-reply-modal__left-pane"
              inert={{this.workPending}}
              {{didInsert this.setupLeftPane}}
            >
              {{#if this.sequenceBuilderOpen}}
                {{! Suggest a hang works on the project, so it takes the
                project's place in the left pane while it's open; the
                critique text stays in view on the right. }}
                <div class="npn-critique-reply-modal__suggest-pane">
                  <this.SequenceBuilder
                    @images={{this.sequenceImages}}
                    @initial={{this.sequenceBuilderInitial}}
                    @state={{this.projectSuggestionState}}
                    @onStateChange={{this.setProjectSuggestion}}
                    @onInsert={{this.insertSequence}}
                    @onCancel={{this.closeSequenceBuilder}}
                  />
                </div>
              {{else if this.showProjectWall}}
                <NpnProjectWall
                  @images={{this.sequenceImages}}
                  @disabled={{this.isPosting}}
                  @suggestLabel={{this.suggestLabel}}
                  @hasOldTags={{this.hasLegacyEditTags}}
                  @onOpenImage={{this.openProjectImage}}
                  @onView={{this.viewProject}}
                  @onViewAlternate={{this.viewProjectAlternate}}
                  @onSuggestSequence={{this.openSequenceBuilder}}
                  @openImagesLarge={{this.projectImagesFromPost}}
                />
              {{else}}
              {{#if this.showBackToProject}}
                <div class="npn-critique-reply-modal__back-to-project">
                  <DButton
                    @action={{this.backToProject}}
                    @icon="arrow-left"
                    @label="npn_critique_reply.project_wall.back"
                    class="btn-flat btn-small"
                  />
                </div>
              {{/if}}
              <aside
                class="npn-critique-reply-modal__image-col"
                aria-labelledby="npn-critique-reply-image-heading"
              >
              {{! Header row: section heading on the left, Larger
                  Image / Return to Writing toggle on the right.
                  The toggle is the entry point for Visual Focus
                  Mode (see `visualFocusMode` tracked state). When
                  active, the modal modifier class hides the write
                  pane and lets the image-col fill the modal. }}
              <div class="npn-critique-reply-modal__image-col-header">
                <h3
                  id="npn-critique-reply-image-heading"
                  class="npn-critique-reply-modal__image-heading"
                >
                  {{i18n "npn_critique_reply.modal.reference_image"}}
                </h3>

                <div
                  class="npn-critique-reply-modal__image-col-header-actions"
                >
                  {{! Processing Example used to live here as a
                      quick-access popover. Moved out of the header
                      so the only action exposed up here is "Larger
                      Image" — Processing Example is reached via
                      the inline link near "Showing X" status and
                      via the Optional Processing Example section
                      lower in the pane. }}
                  {{! "Larger Image" entry only. Exiting Larger Image
                      is handled by the "Return to Critique" button in
                      the modal header (next to Minimize), so we don't
                      duplicate a return control down here in focus
                      mode. }}
                  {{#unless this.visualFocusMode}}
                    <DButton
                      class="btn-flat btn-small npn-critique-reply-modal__visual-focus-toggle"
                      @action={{this.toggleVisualFocusMode}}
                      @icon="table-columns"
                      @label="npn_critique_reply.modal.visual_focus.enter"
                      @title="npn_critique_reply.modal.visual_focus.enter_title"
                      aria-pressed="false"
                    />
                  {{/unless}}
                </div>
              </div>

              {{! Multi-image picker sits ABOVE the image so the
                  Image 1 / Image 2 / … pills stay put as the critic
                  flips through images. Image heights vary by aspect
                  ratio, so a picker below the image would shift on
                  every switch. Hidden for 0/1-image (legacy)
                  submissions; switching uses the same
                  confirm-clear-annotations flow as version switching. }}
              {{#if this.hasMultipleSubmissionImages}}
                <div
                  class="npn-critique-reply-modal__image-picker"
                  role="group"
                  aria-label={{i18n
                    "npn_critique_reply.modal.image_picker.label"
                  }}
                >
                  <button
                    type="button"
                    class="npn-critique-reply-modal__image-picker-nav"
                    aria-label={{i18n
                      "npn_critique_reply.modal.image_picker.previous"
                    }}
                    disabled={{this.isOnFirstSubmissionImage}}
                    {{on "click" this.selectPreviousImage}}
                  >{{dIcon "chevron-left"}}</button>
                  {{#each this.submissionImageNav as |img|}}
                    <button
                      type="button"
                      class="npn-critique-reply-modal__image-picker-pill
                        {{if
                          (eq img.index this.selectedImageIndex)
                          'is-selected'
                        }}
                        {{if img.hasActivity 'has-activity'}}"
                      aria-pressed={{if
                        (eq img.index this.selectedImageIndex)
                        "true"
                        "false"
                      }}
                      aria-label={{img.ariaLabel}}
                      {{on "click" (fn this.selectImage img.index)}}
                    >{{img.label}}{{#if img.hasActivity}}
                        <span
                          class="npn-critique-reply-modal__image-picker-pill-dot"
                          aria-hidden="true"
                        ></span>
                      {{/if}}</button>
                  {{/each}}
                  <button
                    type="button"
                    class="npn-critique-reply-modal__image-picker-nav"
                    aria-label={{i18n
                      "npn_critique_reply.modal.image_picker.next"
                    }}
                    disabled={{this.isOnLastSubmissionImage}}
                    {{on "click" this.selectNextImage}}
                  >{{dIcon "chevron-right"}}</button>
                </div>
              {{/if}}

              {{! Image sits under the picker — the primary visual
                  element. Version selector + large-image-view toggle
                  (the "Showing X" status) sit below the image; the
                  visual tools come further down under the Optional
                  Visual Notes section header. }}
              {{#if this.viewingProcessingExample}}
                {{! The alt text on the <img> already carries the
                    accessible name; no separate figcaption needed. }}
                <NpnCritiqueProcessingExampleImage
                  @imageUrl={{this.processingExample.url}}
                  @alt={{this.largeImageAlt}}
                  @pointerRecording={{this._voicePointerCapture}}
                />
              {{else if (not this.reloadingImage)}}
              <NpnCritiqueImageReference
                @imageUrl={{this.effectiveImageUrl}}
                @artisticFocus={{this.isArtisticFocus}}
                @onZoomStateChange={{this.onImageZoomStateChange}}
                @alt={{this.imageAlt}}
                @pins={{this.notes}}
                @crop={{this.crop}}
                @visualMode={{this.visualMode}}
                @pointerRecording={{this._voicePointerCapture}}
                @menuOpen={{or this._rotateMenuOpen this._flipMenuOpen}}
                @areaShapeMode={{this.areaShapeMode}}
                @eyePathInteractionMode={{this.eyePathInteractionMode}}
                @selectedNumber={{this.selectedPinNumber}}
                @cropSelected={{this.cropSelected}}
                @onImageClick={{this.addPin}}
                @onPinSelect={{this.selectPin}}
                @onMovePin={{this.movePin}}
                @pinMoveEnabled={{this.pinMoveEnabled}}
                @onAddCrop={{this.addCrop}}
                @onSelectCrop={{this.selectCrop}}
                @onUpdateCrop={{this.updateCrop}}
                @pendingCropPopover={{this.pendingCropPopover}}
                @pendingCropPopoverText={{this.pendingCropPopoverText}}
                @onPendingCropPopoverInput={{this.updatePendingCropPopoverText}}
                @onConfirmPendingCropPopover={{this.confirmPendingCropPopover}}
                @onCancelPendingCropPopover={{this.cancelPendingCropPopover}}
                @onRedrawPendingCropPopover={{this.redrawPendingCropPopover}}
                @pendingCropPopoverCanConfirm={{this.pendingCropPopoverCanConfirm}}
                @eyePaths={{this.eyePaths}}
                @selectedEyePathId={{this.selectedEyePathId}}
                @eyePathCreating={{this.eyePathCreating}}
                @onAddEyePathPoint={{this.addEyePathPoint}}
                @onCommitEyePath={{this.commitEyePath}}
                @onSelectEyePath={{this.selectEyePath}}
                @onMoveEyePathPoint={{this.moveEyePathPoint}}
                @attentionPulls={{this.attentionPulls}}
                @selectedAttentionPullId={{this.selectedAttentionPullId}}
                @attentionPullEditEnabled={{this.attentionPullEditEnabled}}
                @retracingAttentionPullId={{this.retracingAttentionPullId}}
                @onAddAttentionPull={{this.addAttentionPull}}
                @onAddAttentionPullPath={{this.addAttentionPullPath}}
                @onRetraceAttentionPullPath={{this.retraceAttentionPullPath}}
                @onMoveAttentionPullPoint={{this.moveAttentionPullPoint}}
                @onSelectAttentionPull={{this.selectAttentionPull}}
                @onUpdateAttentionPull={{this.updateAttentionPull}}
                @pendingAttentionPullPopover={{this.pendingAttentionPullPopover}}
                @pendingAttentionPullPopoverText={{this.pendingAttentionPullPopoverText}}
                @onPendingAttentionPullPopoverInput={{this.updatePendingAttentionPullPopoverText}}
                @onConfirmPendingAttentionPullPopover={{this.confirmPendingAttentionPullPopover}}
                @onCancelPendingAttentionPullPopover={{this.cancelPendingAttentionPullPopover}}
                @onRedrawPendingAttentionPullPopover={{this.redrawPendingAttentionPullPopover}}
                @pendingAttentionPullPopoverCanConfirm={{this.pendingAttentionPullPopoverCanConfirm}}
                @strongAreas={{this.strongAreas}}
                @selectedStrongAreaId={{this.selectedStrongAreaId}}
                @strongAreaEditEnabled={{this.strongAreaEditEnabled}}
                @retracingStrongAreaId={{this.retracingStrongAreaId}}
                @onAddStrongArea={{this.addStrongArea}}
                @onAddStrongAreaPath={{this.addStrongAreaPath}}
                @onRetraceStrongAreaPath={{this.retraceStrongAreaPath}}
                @onMoveStrongAreaPoint={{this.moveStrongAreaPoint}}
                @onSelectStrongArea={{this.selectStrongArea}}
                @onUpdateStrongArea={{this.updateStrongArea}}
                @pendingStrongAreaPopover={{this.pendingStrongAreaPopover}}
                @pendingStrongAreaPopoverText={{this.pendingStrongAreaPopoverText}}
                @onPendingStrongAreaPopoverInput={{this.updatePendingStrongAreaPopoverText}}
                @onConfirmPendingStrongAreaPopover={{this.confirmPendingStrongAreaPopover}}
                @onCancelPendingStrongAreaPopover={{this.cancelPendingStrongAreaPopover}}
                @onRedrawPendingStrongAreaPopover={{this.redrawPendingStrongAreaPopover}}
                @pendingStrongAreaPopoverCanConfirm={{this.pendingStrongAreaPopoverCanConfirm}}
                @pendingEyePathPopover={{this.pendingEyePathPopover}}
                @pendingEyePathPopoverText={{this.pendingEyePathPopoverText}}
                @onPendingEyePathPopoverInput={{this.updatePendingEyePathPopoverText}}
                @onConfirmPendingEyePathPopover={{this.confirmPendingEyePathPopover}}
                @onCancelPendingEyePathPopover={{this.cancelPendingEyePathPopover}}
                @onSkipPendingEyePathPopover={{this.skipPendingEyePathPopover}}
                @onRedrawPendingEyePathPopover={{this.redrawPendingEyePathPopover}}
                @pendingEyePathPopoverCanConfirm={{this.pendingEyePathPopoverCanConfirm}}
                @directionArrows={{this.directionArrows}}
                @selectedDirectionArrowId={{this.selectedDirectionArrowId}}
                @onAddDirectionArrow={{this.addDirectionArrow}}
                @onSelectDirectionArrow={{this.selectDirectionArrow}}
                @onUpdateDirectionArrow={{this.updateDirectionArrow}}
                @pendingDirectionArrowPopover={{this.pendingDirectionArrowPopover}}
                @pendingDirectionArrowPopoverText={{this.pendingDirectionArrowPopoverText}}
                @onPendingDirectionArrowPopoverInput={{this.updatePendingDirectionArrowPopoverText}}
                @onConfirmPendingDirectionArrowPopover={{this.confirmPendingDirectionArrowPopover}}
                @onCancelPendingDirectionArrowPopover={{this.cancelPendingDirectionArrowPopover}}
                @onSkipPendingDirectionArrowPopover={{this.skipPendingDirectionArrowPopover}}
                @pendingDirectionArrowPopoverCanConfirm={{this.pendingDirectionArrowPopoverCanConfirm}}
                @relationshipArrows={{this.relationshipArrows}}
                @selectedRelationshipArrowId={{this.selectedRelationshipArrowId}}
                @onAddRelationshipArrow={{this.addRelationshipArrow}}
                @onSelectRelationshipArrow={{this.selectRelationshipArrow}}
                @onUpdateRelationshipArrow={{this.updateRelationshipArrow}}
                @pendingRelationshipArrowPopover={{this.pendingRelationshipArrowPopover}}
                @pendingRelationshipArrowPopoverText={{this.pendingRelationshipArrowPopoverText}}
                @onPendingRelationshipArrowPopoverInput={{this.updatePendingRelationshipArrowPopoverText}}
                @onConfirmPendingRelationshipArrowPopover={{this.confirmPendingRelationshipArrowPopover}}
                @onCancelPendingRelationshipArrowPopover={{this.cancelPendingRelationshipArrowPopover}}
                @onSkipPendingRelationshipArrowPopover={{this.skipPendingRelationshipArrowPopover}}
                @pendingRelationshipArrowPopoverCanConfirm={{this.pendingRelationshipArrowPopoverCanConfirm}}
                @cropAspectRatio={{this.cropAspectRatio}}
                @pendingPin={{this.pendingPin}}
                @pendingPinNoteText={{this.pendingPinNoteText}}
                @onPendingNoteInput={{this.updatePendingPinNoteText}}
                @onConfirmPendingNote={{this.confirmPendingPinNote}}
                @onCancelPendingNote={{this.cancelPendingPinNote}}
                @onRedrawPendingNote={{this.redrawPendingPinNote}}
                @pendingPinNoteCanConfirm={{this.pendingPinNoteCanConfirm}}
              />
              {{/if}}

              {{! Version (revision) selector. Revisions only apply to
                  the primary submission image, so this hides once the
                  critic switches to a non-primary image. }}
              {{#if this.versionSelectorAvailable}}
                <div
                  class="npn-critique-reply-modal__version-selector"
                  role="group"
                  aria-label={{i18n
                    "npn_critique_reply.modal.version_selector_label"
                  }}
                >
                  {{#each this.versions as |v|}}
                    <button
                      type="button"
                      class="npn-critique-reply-modal__version-button
                        {{if (eq v.key this.selectedVersionKey) 'is-selected'}}"
                      aria-pressed={{if
                        (eq v.key this.selectedVersionKey)
                        "true"
                        "false"
                      }}
                      {{on "click" (fn this.selectVersion v.key)}}
                    >
                      {{#if (eq v.key this.selectedVersionKey)}}
                        <span
                          class="npn-critique-reply-modal__version-check"
                          aria-hidden="true"
                        >
                          {{dIcon "check"}}
                        </span>
                      {{/if}}
                      <span
                        class="npn-critique-reply-modal__version-label"
                      >{{v.label}}</span>
                    </button>
                  {{/each}}
                </div>
              {{/if}}

              {{! Large-image view toggle. Surfaces only once a
                  processing example exists — before upload there's
                  nothing to switch to. Implemented as a pill-button
                  group matching the version selector visually so the
                  two "what image am I looking at" affordances feel
                  related. Uses aria-pressed so screen readers
                  announce the active view. }}
              {{#if this.hasProcessingExample}}
                <div
                  class="npn-critique-reply-modal__large-image-view"
                  role="group"
                  aria-label={{i18n
                    "npn_critique_reply.modal.large_image_view.label"
                  }}
                >
                  <button
                    type="button"
                    class="npn-critique-reply-modal__large-image-view-button
                      {{if this.viewingReference 'is-selected'}}"
                    aria-pressed={{if this.viewingReference "true" "false"}}
                    {{on
                      "click"
                      (fn this.setLargeImageView "reference")
                    }}
                  >
                    {{#if this.viewingReference}}
                      <span
                        class="npn-critique-reply-modal__large-image-view-check"
                        aria-hidden="true"
                      >
                        {{dIcon "check"}}
                      </span>
                    {{/if}}
                    <span
                      class="npn-critique-reply-modal__large-image-view-label"
                    >
                      {{i18n
                        "npn_critique_reply.modal.large_image_view.reference"
                      }}
                    </span>
                  </button>
                  <button
                    type="button"
                    class="npn-critique-reply-modal__large-image-view-button
                      {{if this.viewingProcessingExample 'is-selected'}}"
                    aria-pressed={{if
                      this.viewingProcessingExample
                      "true"
                      "false"
                    }}
                    {{on
                      "click"
                      (fn this.setLargeImageView "processing_example")
                    }}
                  >
                    {{#if this.viewingProcessingExample}}
                      <span
                        class="npn-critique-reply-modal__large-image-view-check"
                        aria-hidden="true"
                      >
                        {{dIcon "check"}}
                      </span>
                    {{/if}}
                    <span
                      class="npn-critique-reply-modal__large-image-view-label"
                    >
                      {{i18n
                        "npn_critique_reply.modal.large_image_view.processing_example"
                      }}
                    </span>
                  </button>

                  {{! Replace / Remove anchored to the view-toggle row so
                      they're always visible without scrolling or
                      opening the popover. Acts on the same Processing
                      Example as the popover and the below-image
                      section. }}
                  <div
                    class="npn-critique-reply-modal__large-image-view-actions"
                  >
                    <DButton
                      class="btn-flat btn-small"
                      @action={{this.triggerProcessingExampleFilePicker}}
                      @icon="rotate"
                      @label="npn_critique_reply.modal.processing_example.replace"
                      @disabled={{this.processingExampleUploading}}
                    />
                    <DButton
                      class="btn-flat btn-small"
                      @action={{this.removeProcessingExample}}
                      @icon="trash-can"
                      @label="npn_critique_reply.modal.processing_example.remove"
                      @disabled={{this.processingExampleUploading}}
                    />
                  </div>
                </div>
              {{/if}}

              {{! Canonical image-status line — single line directly
                  under the image. Replaces the older `__version-
                  status` that used to live below the a11y list and
                  the inline "Add processing example" anchor link
                  that scrolled to the section below. Processing
                  Example is now reachable via the disclosure button
                  in the Optional Processing Example section. }}
              {{#if this.showingVersionLabel}}
                <p
                  class="npn-critique-reply-modal__image-status-row"
                  role="status"
                  aria-live="polite"
                >
                  <span
                    class="npn-critique-reply-modal__image-status"
                  >{{this.showingVersionLabel}}</span>
                  {{#if this.revisionNote}}
                    <span
                      class="npn-critique-reply-modal__image-status-sep"
                      aria-hidden="true"
                    >—</span>
                    <span
                      class="npn-critique-reply-modal__version-note"
                    >{{i18n
                        "npn_critique_reply.modal.revision_note"
                        note=this.revisionNote
                      }}</span>
                  {{/if}}
                </p>
              {{/if}}

              {{! Optional Visual Notes section. Toolbar now sits
                  BELOW the image with a section heading and helper
                  copy so visual marks read as optional support, not
                  as the workspace's primary purpose. Hidden entirely
                  when the user is looking at the processing example
                  — in v1 annotations apply only to the reference
                  image, so surfacing the tools here would imply
                  otherwise. A compact note replaces the toolbar so
                  the disabled state is legible. }}
              {{#if this.visualNotesAvailable}}
                <section
                  class="npn-critique-reply-modal__optional-visual-notes"
                  aria-labelledby="npn-critique-reply-optional-visual-notes-heading"
                >
                {{! "Inspect detail" zoom control. Positioned top-right of
                    this section so it sits inline with the heading in the
                    normal layout without adding a row, and stays put in
                    focus mode (where only the heading text is hidden). The
                    trigger is owned by the image-reference component and
                    reported up via @onZoomStateChange. }}
                {{#if this._imageZoomAvailable}}
                  <button
                    type="button"
                    class="npn-critique-reply-modal__zoom-button btn btn-default btn-small"
                    title={{i18n "npn_critique_reply.modal.image_zoom_title"}}
                    {{on "click" this.openImageZoom}}
                  >
                    {{dIcon "magnifying-glass-plus"}}
                    <span class="npn-critique-reply-modal__zoom-button-label">
                      {{i18n "npn_critique_reply.modal.image_zoom"}}
                    </span>
                  </button>
                {{/if}}
                <h3
                  id="npn-critique-reply-optional-visual-notes-heading"
                  class="npn-critique-reply-modal__optional-section-heading"
                >
                  {{i18n
                    "npn_critique_reply.modal.optional_visual_notes_heading"
                  }}
                </h3>
                {{! Contextual tool help sits directly under the heading
                    (the old "Add marks only…" line was removed and the
                    duplicate below the toolbar was removed too). Defaults
                    to "Select a tool, then click or drag…" and is replaced
                    by the active tool/sub-tool's instructions while a tool
                    is engaged. role=status + aria-live=polite so screen
                    readers hear the change. }}
                <p
                  class="npn-critique-reply-modal__optional-section-helper"
                  role="status"
                  aria-live="polite"
                >
                  {{this.activeToolHelpText}}
                </p>
                {{#if this.viewingProcessingExample}}
                  <p
                    class="npn-critique-reply-modal__visual-notes-disabled-note"
                    role="status"
                  >
                    {{i18n
                      "npn_critique_reply.modal.large_image_view.tools_apply_to_reference"
                    }}
                  </p>
                {{else}}
                {{! Mobile-only disclosure. The summary button is
                    rendered always but hidden on desktop via CSS;
                    the content underneath stays open on desktop and
                    is gated by `is-open` on mobile. JS state lives
                    in mobileVisualToolsOpen; auto-set to true when
                    a draft/edit restore brings in annotations. }}
                <div
                  class="npn-critique-reply-modal__visual-tools-disclosure
                    {{if this.mobileVisualToolsOpen 'is-open'}}"
                >
                  <button
                    type="button"
                    class="npn-critique-reply-modal__visual-tools-summary"
                    aria-expanded={{if this.mobileVisualToolsOpen "true" "false"}}
                    aria-controls="npn-critique-reply-visual-tools-content"
                    {{on "click" this.toggleMobileVisualTools}}
                  >
                    <span
                      class="npn-critique-reply-modal__visual-tools-summary-label"
                    >
                      {{i18n
                        "npn_critique_reply.modal.mobile.visual_tools_summary"
                      }}
                    </span>
                    <span
                      class="npn-critique-reply-modal__visual-tools-summary-chevron"
                      aria-hidden="true"
                    >
                      {{dIcon "chevron-down"}}
                    </span>
                  </button>
                  <div
                    id="npn-critique-reply-visual-tools-content"
                    class="npn-critique-reply-modal__visual-tools-content"
                  >
                <div
                  class="npn-critique-reply-modal__visual-notes-toolbar"
                  role="toolbar"
                  aria-label={{i18n "npn_critique_reply.visual_notes.toolbar_label"}}
                >
                  {{! Mode toggles — exactly one active at a time. Each
                      stays on its own label + icon while active (btn-primary
                      + aria-pressed announce the selected state); the
                      explicit "Finish <tool>" completion lives in the
                      sub-tool row below, matching Eye Path. }}
                  <DButton
                    class={{if this.noteMode "btn-primary" "btn-default"}}
                    @action={{this.toggleNoteMode}}
                    @icon={{concat this.iconPrefix "plus"}}
                    @label="npn_critique_reply.visual_notes.numbered_notes"
                    @title="npn_critique_reply.visual_notes.numbered_notes_title"
                    @ariaPressed={{this.noteMode}}
                    @disabled={{this.isPosting}}
                  />
                  <DButton
                    class={{if this.cropMode "btn-primary" "btn-default"}}
                    @action={{this.toggleCropMode}}
                    @icon={{concat this.iconPrefix "crop-simple"}}
                    @label="npn_critique_reply.visual_notes.crop_suggestion"
                    @title="npn_critique_reply.visual_notes.crop_suggestion_title"
                    @ariaPressed={{this.cropMode}}
                    @disabled={{this.isPosting}}
                  />
                  {{! Eye Path stays "selected" (the tool's own label +
                      icon) while active rather than turning into a
                      dominant "Done with eye path" CTA — completion now
                      lives as a smaller "Finish Eye Path" in the sub-tool
                      row below. aria-pressed announces the active state. }}
                  <DButton
                    class={{if this.eyePathMode "btn-primary" "btn-default"}}
                    @action={{this.toggleEyePathMode}}
                    @icon={{concat this.iconPrefix "route"}}
                    @label="npn_critique_reply.visual_notes.eye_path"
                    @title="npn_critique_reply.visual_notes.eye_path_title"
                    @ariaPressed={{this.eyePathMode}}
                    @disabled={{this.isPosting}}
                  />
                  {{! Unified Area tool. Internally still routes
                      through attentionPullMode / attention_pull —
                      schema and tracked state are unchanged so
                      existing annotations remain compatible. Only
                      the labels, tooltip, and helper hint change. }}
                  <DButton
                    class={{if
                      this.attentionPullMode
                      "btn-primary"
                      "btn-default"
                    }}
                    @action={{this.toggleAttentionPullMode}}
                    @icon={{concat this.iconPrefix "draw-polygon"}}
                    @label="npn_critique_reply.visual_notes.area_note"
                    @title="npn_critique_reply.visual_notes.area_note_title"
                    @ariaPressed={{this.attentionPullMode}}
                    @disabled={{this.isPosting}}
                  />
                  <DButton
                    class={{if
                      this.directionArrowMode
                      "btn-primary"
                      "btn-default"
                    }}
                    @action={{this.toggleDirectionArrowMode}}
                    @icon={{concat this.iconPrefix "arrow-right"}}
                    @label="npn_critique_reply.visual_notes.direction_arrow"
                    @title="npn_critique_reply.visual_notes.direction_arrow_title"
                    @ariaPressed={{this.directionArrowMode}}
                    @disabled={{this.isPosting}}
                  />
                  <DButton
                    class={{if
                      this.relationshipArrowMode
                      "btn-primary"
                      "btn-default"
                    }}
                    @action={{this.toggleRelationshipArrowMode}}
                    @icon={{concat this.iconPrefix "arrows-left-right"}}
                    @label="npn_critique_reply.visual_notes.relationship_arrow"
                    @title="npn_critique_reply.visual_notes.relationship_arrow_title"
                    @ariaPressed={{this.relationshipArrowMode}}
                    @disabled={{this.isPosting}}
                  />

                  {{! Divider between the two kinds of tool: everything to
                      the left ADDS an annotation to the image; Rotate /
                      Flip TRANSFORM the image to test an orientation. The
                      thin rule makes that distinction readable at a glance. }}
                  <span
                    class="npn-critique-reply-modal__toolbar-separator"
                    role="separator"
                    aria-orientation="vertical"
                  ></span>

                  {{! Rotate and Flip tools. Two labeled buttons that
                      visually match the other tool toggles (icon +
                      visible label, same height/padding). Unlike
                      drawing modes, these aren't persistent states —
                      clicking a menu item applies the transform
                      immediately and closes the menu. Both menus
                      share the unified `_imageTransform` state. }}
                  <div class="npn-critique-reply-modal__transform-menu-wrap">
                    <DButton
                      id="npn-critique-reply-rotate-trigger"
                      class="btn-default"
                      @action={{this.toggleRotateMenu}}
                      @icon={{concat this.iconPrefix "rotate-right"}}
                      @label="npn_critique_reply.visual_notes.transform.rotate.label"
                      @title="npn_critique_reply.visual_notes.transform.rotate.title"
                      @disabled={{or this.isPosting this._imageTransformApplying}}
                      aria-haspopup="menu"
                      aria-expanded={{if this._rotateMenuOpen "true" "false"}}
                    />
                    {{#if this._rotateMenuOpen}}
                      <div
                        id="npn-critique-reply-rotate-menu"
                        class="npn-critique-reply-modal__transform-menu"
                        role="menu"
                        {{on "keydown" this.onRotateMenuKeydown}}
                        {{didInsert (fn this.positionTransformMenu "rotate")}}
                      >
                        <p class="npn-critique-reply-modal__transform-menu-hint">
                          {{i18n
                            "npn_critique_reply.visual_notes.transform.rotate.hint"
                          }}
                        </p>
                        <DButton
                          class="btn-flat npn-critique-reply-modal__transform-menu-item"
                          role="menuitem"
                          @action={{this.rotateImageCw}}
                          @icon={{concat this.iconPrefix "rotate-right"}}
                          @label="npn_critique_reply.visual_notes.transform.rotate.rotate_right"
                          @title="npn_critique_reply.visual_notes.transform.rotate.rotate_right_title"
                          @disabled={{this._imageTransformApplying}}
                        />
                        <DButton
                          class="btn-flat npn-critique-reply-modal__transform-menu-item"
                          role="menuitem"
                          @action={{this.rotateImageCcw}}
                          @icon={{concat this.iconPrefix "rotate-left"}}
                          @label="npn_critique_reply.visual_notes.transform.rotate.rotate_left"
                          @title="npn_critique_reply.visual_notes.transform.rotate.rotate_left_title"
                          @disabled={{this._imageTransformApplying}}
                        />
                        <DButton
                          class="btn-flat npn-critique-reply-modal__transform-menu-item npn-critique-reply-modal__transform-menu-reset"
                          role="menuitem"
                          @action={{this.resetImageTransform}}
                          @icon={{concat this.iconPrefix "arrow-rotate-left"}}
                          @label="npn_critique_reply.visual_notes.transform.reset"
                          @title="npn_critique_reply.visual_notes.transform.reset_title"
                          @disabled={{or
                            this._imageTransformApplying
                            this._resetTransformDisabled
                          }}
                        />
                        <p class="npn-critique-reply-modal__transform-menu-note">
                          {{i18n
                            "npn_critique_reply.visual_notes.transform.original_unmodified"
                          }}
                        </p>
                      </div>
                    {{/if}}
                  </div>

                  <div class="npn-critique-reply-modal__transform-menu-wrap">
                    <DButton
                      id="npn-critique-reply-flip-trigger"
                      class="btn-default"
                      @action={{this.toggleFlipMenu}}
                      {{! `right-left` (swap arrows) reads as "mirror /
                          reverse orientation" and, unlike `arrows-left-right`,
                          doesn't collide with the Relationship-arrow tool. }}
                      @icon={{concat this.iconPrefix "right-left"}}
                      @label="npn_critique_reply.visual_notes.transform.flip.label"
                      @title="npn_critique_reply.visual_notes.transform.flip.title"
                      @disabled={{or this.isPosting this._imageTransformApplying}}
                      aria-haspopup="menu"
                      aria-expanded={{if this._flipMenuOpen "true" "false"}}
                    />
                    {{#if this._flipMenuOpen}}
                      <div
                        id="npn-critique-reply-flip-menu"
                        class="npn-critique-reply-modal__transform-menu"
                        role="menu"
                        {{on "keydown" this.onFlipMenuKeydown}}
                        {{didInsert (fn this.positionTransformMenu "flip")}}
                      >
                        <p class="npn-critique-reply-modal__transform-menu-hint">
                          {{i18n
                            "npn_critique_reply.visual_notes.transform.flip.hint"
                          }}
                        </p>
                        <DButton
                          class="btn-flat npn-critique-reply-modal__transform-menu-item"
                          role="menuitem"
                          @action={{this.flipImageHorizontal}}
                          @icon={{concat this.iconPrefix "arrows-left-right"}}
                          @label="npn_critique_reply.visual_notes.transform.flip.flip_horizontal"
                          @title="npn_critique_reply.visual_notes.transform.flip.flip_horizontal_title"
                          @disabled={{this._imageTransformApplying}}
                        />
                        <DButton
                          class="btn-flat npn-critique-reply-modal__transform-menu-item"
                          role="menuitem"
                          @action={{this.flipImageVertical}}
                          @icon={{concat this.iconPrefix "arrows-up-down"}}
                          @label="npn_critique_reply.visual_notes.transform.flip.flip_vertical"
                          @title="npn_critique_reply.visual_notes.transform.flip.flip_vertical_title"
                          @disabled={{this._imageTransformApplying}}
                        />
                        <DButton
                          class="btn-flat npn-critique-reply-modal__transform-menu-item npn-critique-reply-modal__transform-menu-reset"
                          role="menuitem"
                          @action={{this.resetImageTransform}}
                          @icon={{concat this.iconPrefix "arrow-rotate-left"}}
                          @label="npn_critique_reply.visual_notes.transform.reset"
                          @title="npn_critique_reply.visual_notes.transform.reset_title"
                          @disabled={{or
                            this._imageTransformApplying
                            this._resetTransformDisabled
                          }}
                        />
                        <p class="npn-critique-reply-modal__transform-menu-note">
                          {{i18n
                            "npn_critique_reply.visual_notes.transform.original_unmodified"
                          }}
                        </p>
                      </div>
                    {{/if}}
                  </div>

                </div>

                {{! Row 2 — per-mode contextual actions + crop's
                    aspect-ratio chooser. Always rendered so its
                    reserved height keeps the image position stable
                    when modes change. When the active mode has
                    nothing to surface (or no mode is active), the
                    strip is empty but maintains its min-height. }}
                <div
                  class="npn-critique-reply-modal__visual-notes-secondary"
                  role="toolbar"
                  aria-label={{i18n
                    "npn_critique_reply.visual_notes.toolbar_label"
                  }}
                >
                    {{! Pin mode. Empty state → "click to add..."
                        hint; once any pin exists → Remove (when
                        selected) + Clear. }}
                    {{#if this.noteMode}}
                      {{#if this.notes.length}}
                        {{#if this.selectedPin}}
                          <DButton
                            class="btn-default npn-critique-reply-modal__remove-pin"
                            @icon="trash-can"
                            @action={{this.removeSelectedPin}}
                            @translatedLabel={{i18n
                              "npn_critique_reply.visual_notes.remove_note"
                              number=this.selectedPin.number
                            }}
                            @disabled={{this.isPosting}}
                          />
                        {{/if}}
                        <DButton
                          class="btn-flat npn-critique-reply-modal__clear-notes"
                          @action={{this.clearNotes}}
                          @label="npn_critique_reply.visual_notes.clear"
                          @disabled={{this.isPosting}}
                        />
                      {{/if}}
                    {{/if}}

                    {{! Crop mode actions. The Remove (trash) and
                        Replace flat are kept; "Clear crop" used to be
                        a separate flat button that called the same
                        action as Remove crop — dropped that
                        duplicate. }}
                    {{#if this.cropMode}}
                      {{#if this.crop}}
                        <DButton
                          class="btn-default npn-critique-reply-modal__remove-pin"
                          @icon="trash-can"
                          @action={{this.clearCrop}}
                          @label="npn_critique_reply.visual_notes.crop_remove"
                          @disabled={{this.isPosting}}
                        />
                        <DButton
                          class="btn-flat npn-critique-reply-modal__clear-notes"
                          @action={{this.replaceCrop}}
                          @label="npn_critique_reply.visual_notes.crop_replace"
                          @disabled={{this.isPosting}}
                        />
                      {{/if}}

                      {{! Aspect-ratio chooser folds into the
                          secondary row instead of being its own
                          third strip. }}
                      <span
                        class="npn-critique-reply-modal__crop-ratio-label"
                      >{{i18n
                          "npn_critique_reply.visual_notes.crop_ratio_label"
                        }}</span>
                      {{#each this.cropRatioOptions as |option|}}
                        <button
                          type="button"
                          class="npn-critique-reply-modal__crop-ratio-button
                            {{if
                              (eq option this.cropAspectRatio)
                              'is-selected'
                            }}"
                          aria-pressed={{if
                            (eq option this.cropAspectRatio)
                            "true"
                            "false"
                          }}
                          disabled={{this.isPosting}}
                          {{on
                            "click"
                            (fn this.setCropAspectRatio option)
                          }}
                        >{{#if (eq option "free")}}{{i18n
                              "npn_critique_reply.visual_notes.crop_ratio_free"
                            }}{{else}}{{option}}{{/if}}</button>
                      {{/each}}
                    {{/if}}

                    {{! Eye-path mode actions. With multi-path support:
                        "New eye path" lets the user start another
                        path without toggling the tool off and on.
                        "Remove path" (trash) drops the currently
                        focused path (selected, or the one being
                        constructed in this session). "Remove last
                        point" trims a point from that same focused
                        path. "Clear all" wipes every eye path —
                        only shown when 2+ paths exist so it doesn't
                        duplicate the single-path remove. }}
                    {{#if this.eyePathMode}}
                      {{! Stroke / Points sub-toggle. Visible
                          whenever Eye Path is active so the user
                          can pick how the next path will be
                          captured. Existing paths keep their
                          stored mode regardless of the toggle. }}
                      <div
                        class="npn-critique-reply-modal__area-shape-toggle"
                        role="group"
                        aria-label={{i18n
                          "npn_critique_reply.visual_notes.eye_path_mode.label"
                        }}
                      >
                        <button
                          type="button"
                          class="npn-critique-reply-modal__area-shape-toggle-button
                            {{if
                              (eq this.eyePathInteractionMode 'stroke')
                              'is-selected'
                            }}"
                          aria-pressed={{if
                            (eq this.eyePathInteractionMode "stroke")
                            "true"
                            "false"
                          }}
                          title={{i18n
                            "npn_critique_reply.visual_notes.eye_path_mode.stroke_title"
                          }}
                          {{on
                            "click"
                            (fn this.setEyePathInteractionMode "stroke")
                          }}
                        >
                          {{i18n
                            "npn_critique_reply.visual_notes.eye_path_mode.stroke"
                          }}
                        </button>
                        <button
                          type="button"
                          class="npn-critique-reply-modal__area-shape-toggle-button
                            {{if
                              (eq this.eyePathInteractionMode 'points')
                              'is-selected'
                            }}"
                          aria-pressed={{if
                            (eq this.eyePathInteractionMode "points")
                            "true"
                            "false"
                          }}
                          title={{i18n
                            "npn_critique_reply.visual_notes.eye_path_mode.points_title"
                          }}
                          {{on
                            "click"
                            (fn this.setEyePathInteractionMode "points")
                          }}
                        >
                          {{i18n
                            "npn_critique_reply.visual_notes.eye_path_mode.points"
                          }}
                        </button>
                      </div>
                      {{#if this.eyePaths.length}}
                        {{#if this.focusedEyePath}}
                          {{#unless this.eyePathsAtMax}}
                            <DButton
                              class="btn-default npn-critique-reply-modal__new-eye-path"
                              @icon="plus"
                              @action={{this.startNewEyePath}}
                              @label="npn_critique_reply.visual_notes.eye_path_new"
                              @title="npn_critique_reply.visual_notes.eye_path_new_title"
                              @disabled={{this.isPosting}}
                            />
                          {{/unless}}
                          <DButton
                            class="btn-default npn-critique-reply-modal__remove-pin"
                            @icon="trash-can"
                            @action={{this.removeSelectedEyePath}}
                            @label="npn_critique_reply.visual_notes.eye_path_remove"
                            @disabled={{this.isPosting}}
                          />
                          <DButton
                            class="btn-flat npn-critique-reply-modal__clear-notes"
                            @action={{this.removeLastEyePathPoint}}
                            @label="npn_critique_reply.visual_notes.eye_path_remove_last"
                            @disabled={{this.isPosting}}
                          />
                        {{/if}}
                        {{#if this.hasMultipleEyePaths}}
                          <DButton
                            class="btn-flat npn-critique-reply-modal__clear-notes"
                            @action={{this.clearEyePath}}
                            @label="npn_critique_reply.visual_notes.eye_path_clear_all"
                            @disabled={{this.isPosting}}
                          />
                        {{/if}}
                      {{/if}}
                      {{! Completion action for Eye Path. Small, but the
                          check icon + primary tint keep it clearly
                          findable; exits the mode and preserves the
                          path (same action the main button used to be). }}
                      <DButton
                        class="btn-primary btn-small npn-critique-reply-modal__finish-eye-path"
                        @icon="check"
                        @action={{this.toggleEyePathMode}}
                        @label="npn_critique_reply.visual_notes.eye_path_finish"
                        @title="npn_critique_reply.visual_notes.eye_path_finish_title"
                        @disabled={{this.isPosting}}
                      />
                    {{/if}}

                    {{! Oval / Draw Area shape sub-toggle. Visible
                        whenever Attention or Strong Area is the
                        active tool. State is shared across both
                        tools (areaShapeMode). Default "oval"
                        matches the long-standing behaviour. }}
                    {{#if (or this.attentionPullMode this.strongAreaMode)}}
                      <div
                        class="npn-critique-reply-modal__area-shape-toggle"
                        role="group"
                        aria-label={{i18n
                          "npn_critique_reply.visual_notes.area_shape.label"
                        }}
                      >
                        <button
                          type="button"
                          class="npn-critique-reply-modal__area-shape-toggle-button
                            {{if (eq this.areaShapeMode 'path') 'is-selected'}}"
                          aria-pressed={{if
                            (eq this.areaShapeMode "path")
                            "true"
                            "false"
                          }}
                          title={{i18n
                            "npn_critique_reply.visual_notes.area_shape.draw_area_title"
                          }}
                          {{on "click" (fn this.setAreaShapeMode "path")}}
                        >
                          {{i18n
                            "npn_critique_reply.visual_notes.area_shape.draw_area"
                          }}
                        </button>
                        <button
                          type="button"
                          class="npn-critique-reply-modal__area-shape-toggle-button
                            {{if (eq this.areaShapeMode 'oval') 'is-selected'}}"
                          aria-pressed={{if
                            (eq this.areaShapeMode "oval")
                            "true"
                            "false"
                          }}
                          title={{i18n
                            "npn_critique_reply.visual_notes.area_shape.oval_title"
                          }}
                          {{on "click" (fn this.setAreaShapeMode "oval")}}
                        >
                          {{i18n
                            "npn_critique_reply.visual_notes.area_shape.oval"
                          }}
                        </button>
                        <button
                          type="button"
                          class="npn-critique-reply-modal__area-shape-toggle-button
                            {{if
                              (eq this.areaShapeMode 'rectangle')
                              'is-selected'
                            }}"
                          aria-pressed={{if
                            (eq this.areaShapeMode "rectangle")
                            "true"
                            "false"
                          }}
                          title={{i18n
                            "npn_critique_reply.visual_notes.area_shape.rectangle_title"
                          }}
                          {{on "click" (fn this.setAreaShapeMode "rectangle")}}
                        >
                          {{i18n
                            "npn_critique_reply.visual_notes.area_shape.rectangle"
                          }}
                        </button>
                      </div>
                    {{/if}}

                    {{! Attention-pull mode. }}
                    {{#if this.attentionPullMode}}
                      {{#if this.attentionPulls.length}}
                        {{#if this.selectedAttentionPull}}
                          {{#if
                            (eq this.selectedAttentionPull.shape "path")
                          }}
                            <DButton
                              class="btn-default npn-critique-reply-modal__retrace
                                {{if this.retracingAttentionPullId 'is-active'}}"
                              @icon="pencil"
                              @action={{this.toggleRetraceAttentionPull}}
                              @label={{if
                                this.retracingAttentionPullId
                                "npn_critique_reply.visual_notes.retrace.cancel"
                                "npn_critique_reply.visual_notes.retrace.button"
                              }}
                              @disabled={{this.isPosting}}
                            />
                          {{/if}}
                          <DButton
                            class="btn-default npn-critique-reply-modal__remove-pin"
                            @icon="trash-can"
                            @action={{this.removeSelectedAttentionPull}}
                            @label="npn_critique_reply.visual_notes.area_note_remove"
                            @disabled={{this.isPosting}}
                          />
                        {{/if}}
                        <DButton
                          class="btn-flat npn-critique-reply-modal__clear-notes"
                          @action={{this.clearAttentionPulls}}
                          @label="npn_critique_reply.visual_notes.area_note_clear"
                          @disabled={{this.isPosting}}
                        />
                      {{/if}}
                    {{/if}}

                    {{! Strong-area mode. }}
                    {{#if this.strongAreaMode}}
                      {{#if this.strongAreas.length}}
                        {{#if this.selectedStrongArea}}
                          {{#if (eq this.selectedStrongArea.shape "path")}}
                            <DButton
                              class="btn-default npn-critique-reply-modal__retrace
                                {{if this.retracingStrongAreaId 'is-active'}}"
                              @icon="pencil"
                              @action={{this.toggleRetraceStrongArea}}
                              @label={{if
                                this.retracingStrongAreaId
                                "npn_critique_reply.visual_notes.retrace.cancel"
                                "npn_critique_reply.visual_notes.retrace.button"
                              }}
                              @disabled={{this.isPosting}}
                            />
                          {{/if}}
                          <DButton
                            class="btn-default npn-critique-reply-modal__remove-pin"
                            @icon="trash-can"
                            @action={{this.removeSelectedStrongArea}}
                            @label="npn_critique_reply.visual_notes.strong_area_remove"
                            @disabled={{this.isPosting}}
                          />
                        {{/if}}
                        <DButton
                          class="btn-flat npn-critique-reply-modal__clear-notes"
                          @action={{this.clearStrongAreas}}
                          @label="npn_critique_reply.visual_notes.strong_area_clear"
                          @disabled={{this.isPosting}}
                        />
                      {{/if}}
                    {{/if}}

                    {{! Direction-arrow mode. }}
                    {{#if this.directionArrowMode}}
                      {{#if this.directionArrows.length}}
                        {{#if this.selectedDirectionArrow}}
                          <DButton
                            class="btn-default npn-critique-reply-modal__remove-pin"
                            @icon="trash-can"
                            @action={{this.removeSelectedDirectionArrow}}
                            @label="npn_critique_reply.visual_notes.direction_arrow_remove"
                            @disabled={{this.isPosting}}
                          />
                        {{/if}}
                        <DButton
                          class="btn-flat npn-critique-reply-modal__clear-notes"
                          @action={{this.clearDirectionArrows}}
                          @label="npn_critique_reply.visual_notes.direction_arrow_clear"
                          @disabled={{this.isPosting}}
                        />
                      {{/if}}
                    {{/if}}

                    {{! Relationship-arrow mode. }}
                    {{#if this.relationshipArrowMode}}
                      {{#if this.relationshipArrows.length}}
                        {{#if this.selectedRelationshipArrow}}
                          <DButton
                            class="btn-default npn-critique-reply-modal__remove-pin"
                            @icon="trash-can"
                            @action={{this.removeSelectedRelationshipArrow}}
                            @label="npn_critique_reply.visual_notes.relationship_arrow_remove"
                            @disabled={{this.isPosting}}
                          />
                        {{/if}}
                        <DButton
                          class="btn-flat npn-critique-reply-modal__clear-notes"
                          @action={{this.clearRelationshipArrows}}
                          @label="npn_critique_reply.visual_notes.relationship_arrow_clear"
                          @disabled={{this.isPosting}}
                        />
                      {{/if}}
                    {{/if}}

                    {{! Completion action for the active tool — mirrors Eye
                        Path's "Finish" treatment (Eye Path keeps its own
                        Finish inside its block above). The toolbar toggle
                        stays on the tool's own label/icon; this small primary
                        button is the explicit "I'm done" that exits the mode
                        and preserves the work, instead of folding "Done" into
                        the toggle. Exactly one tool is active at a time, so a
                        single dynamic button covers them all. }}
                    {{#if this.activeVisualToolFinishLabel}}
                      <DButton
                        class="btn-primary btn-small npn-critique-reply-modal__finish-tool"
                        @icon="check"
                        @action={{this.finishActiveVisualTool}}
                        @translatedLabel={{this.activeVisualToolFinishLabel}}
                        @disabled={{this.isPosting}}
                      />
                    {{/if}}
                </div>
                  </div>
                </div>
                {{! Closes the else branch above: toolbar + secondary
                    are the reference-view path. }}
                {{/if}}
                </section>
              {{/if}}

              {{! Visual annotation list stays available on either
                  view — annotations themselves persist while the
                  user looks at the processing example, so the
                  keyboard / screen-reader mirror keeps working. }}
              {{#if this.hasVisualAnnotations}}
                <details
                  class="npn-critique-reply-modal__a11y-list"
                  aria-label={{i18n
                    "npn_critique_reply.visual_notes.a11y_list_label"
                  }}
                >
                  <summary>{{i18n
                      "npn_critique_reply.visual_notes.a11y_list_summary"
                      count=this.annotationCount
                    }}</summary>
                  <ul class="npn-critique-reply-modal__a11y-list-items">
                    {{#each this.notes as |pin|}}
                      <li>
                        <span
                          class="npn-critique-reply-modal__a11y-list-label"
                        ><span
                            class="npn-annotation-badge npn-annotation-badge--note"
                            aria-hidden="true"
                          >{{pin.number}}</span>{{i18n
                            "npn_critique_reply.visual_notes.pin_label"
                            number=pin.number
                          }}{{#if pin.noteText}}
                            <span
                              class="npn-critique-reply-modal__a11y-list-note-snippet"
                            >{{i18n
                                "npn_critique_reply.visual_notes.a11y_note_snippet"
                                note=(this.snippetFor pin.noteText)
                              }}</span>
                          {{/if}}</span>
                        <button
                          type="button"
                          class="btn-small btn-default"
                          aria-pressed={{if
                            (eq pin.number this.selectedPinNumber)
                            "true"
                            "false"
                          }}
                          disabled={{this.isPosting}}
                          {{on "click" (fn this.selectPin pin)}}
                        >{{i18n
                            "npn_critique_reply.visual_notes.a11y_select"
                          }}</button>
                        <button
                          type="button"
                          class="btn-small btn-flat"
                          disabled={{this.isPosting}}
                          {{on "click" (fn this.removePinByNumber pin.number)}}
                        >{{i18n
                            "npn_critique_reply.visual_notes.a11y_remove"
                          }}</button>
                      </li>
                    {{/each}}
                    {{#if this.crop}}
                      <li>
                        <span
                          class="npn-critique-reply-modal__a11y-list-label"
                        ><span
                            class="npn-annotation-badge npn-annotation-badge--crop"
                            aria-hidden="true"
                          >{{or this.crop.label "Crop"}}</span>{{i18n
                            "npn_critique_reply.visual_notes.crop_a11y_label"
                          }}</span>
                        <button
                          type="button"
                          class="btn-small btn-default"
                          aria-pressed={{if this.cropSelected "true" "false"}}
                          disabled={{this.isPosting}}
                          {{on "click" this.selectCrop}}
                        >{{i18n
                            "npn_critique_reply.visual_notes.a11y_select"
                          }}</button>
                        <button
                          type="button"
                          class="btn-small btn-flat"
                          disabled={{this.isPosting}}
                          {{on "click" this.clearCrop}}
                        >{{i18n
                            "npn_critique_reply.visual_notes.a11y_remove"
                          }}</button>
                      </li>
                    {{/if}}
                    {{#each this.eyePaths as |eyePath|}}
                      <li>
                        <span
                          class="npn-critique-reply-modal__a11y-list-label"
                        ><span
                            class="npn-annotation-badge npn-annotation-badge--eye-path"
                            aria-hidden="true"
                          >{{eyePath.label}}</span>{{i18n
                            "npn_critique_reply.visual_notes.eye_path_a11y_label_n"
                            label=eyePath.label
                            count=eyePath.points.length
                          }}</span>
                        <button
                          type="button"
                          class="btn-small btn-default"
                          aria-pressed={{if
                            (eq eyePath.id this.selectedEyePathId)
                            "true"
                            "false"
                          }}
                          disabled={{this.isPosting}}
                          {{on "click" (fn this.selectEyePath eyePath.id)}}
                        >{{i18n
                            "npn_critique_reply.visual_notes.a11y_select"
                          }}</button>
                        <button
                          type="button"
                          class="btn-small btn-flat"
                          disabled={{this.isPosting}}
                          {{on "click" (fn this.removeEyePathById eyePath.id)}}
                        >{{i18n
                            "npn_critique_reply.visual_notes.a11y_remove"
                          }}</button>
                      </li>
                    {{/each}}
                    {{#each this.attentionPulls as |pull|}}
                      <li>
                        <span
                          class="npn-critique-reply-modal__a11y-list-label"
                        ><span
                            class="npn-annotation-badge npn-annotation-badge--attention"
                            aria-hidden="true"
                          >{{pull.label}}</span>{{i18n
                            "npn_critique_reply.visual_notes.area_note_a11y_label"
                            label=pull.label
                          }}</span>
                        <button
                          type="button"
                          class="btn-small btn-default"
                          aria-pressed={{if
                            (eq pull.id this.selectedAttentionPullId)
                            "true"
                            "false"
                          }}
                          disabled={{this.isPosting}}
                          {{on "click" (fn this.selectAttentionPull pull.id)}}
                        >{{i18n
                            "npn_critique_reply.visual_notes.a11y_select"
                          }}</button>
                        <button
                          type="button"
                          class="btn-small btn-flat"
                          disabled={{this.isPosting}}
                          {{on
                            "click"
                            (fn this.removeAttentionPullById pull.id)
                          }}
                        >{{i18n
                            "npn_critique_reply.visual_notes.a11y_remove"
                          }}</button>
                      </li>
                    {{/each}}
                    {{#each this.strongAreas as |area|}}
                      <li>
                        <span
                          class="npn-critique-reply-modal__a11y-list-label"
                        ><span
                            class="npn-annotation-badge npn-annotation-badge--strong-area"
                            aria-hidden="true"
                          >{{area.label}}</span>{{i18n
                            "npn_critique_reply.visual_notes.strong_area_a11y_label"
                            label=area.label
                          }}</span>
                        <button
                          type="button"
                          class="btn-small btn-default"
                          aria-pressed={{if
                            (eq area.id this.selectedStrongAreaId)
                            "true"
                            "false"
                          }}
                          disabled={{this.isPosting}}
                          {{on "click" (fn this.selectStrongArea area.id)}}
                        >{{i18n
                            "npn_critique_reply.visual_notes.a11y_select"
                          }}</button>
                        <button
                          type="button"
                          class="btn-small btn-flat"
                          disabled={{this.isPosting}}
                          {{on
                            "click"
                            (fn this.removeStrongAreaById area.id)
                          }}
                        >{{i18n
                            "npn_critique_reply.visual_notes.a11y_remove"
                          }}</button>
                      </li>
                    {{/each}}
                    {{#each this.directionArrows as |arrow|}}
                      <li>
                        <span
                          class="npn-critique-reply-modal__a11y-list-label"
                        ><span
                            class="npn-annotation-badge npn-annotation-badge--direction"
                            aria-hidden="true"
                          >{{arrow.label}}</span>{{i18n
                            "npn_critique_reply.visual_notes.direction_arrow_a11y_label"
                            label=arrow.label
                          }}</span>
                        <button
                          type="button"
                          class="btn-small btn-default"
                          aria-pressed={{if
                            (eq arrow.id this.selectedDirectionArrowId)
                            "true"
                            "false"
                          }}
                          disabled={{this.isPosting}}
                          {{on
                            "click"
                            (fn this.selectDirectionArrow arrow.id)
                          }}
                        >{{i18n
                            "npn_critique_reply.visual_notes.a11y_select"
                          }}</button>
                        <button
                          type="button"
                          class="btn-small btn-flat"
                          disabled={{this.isPosting}}
                          {{on
                            "click"
                            (fn this.removeDirectionArrowById arrow.id)
                          }}
                        >{{i18n
                            "npn_critique_reply.visual_notes.a11y_remove"
                          }}</button>
                      </li>
                    {{/each}}
                    {{#each this.relationshipArrows as |arrow|}}
                      <li>
                        <span
                          class="npn-critique-reply-modal__a11y-list-label"
                        ><span
                            class="npn-annotation-badge npn-annotation-badge--relationship"
                            aria-hidden="true"
                          >{{arrow.label}}</span>{{i18n
                            "npn_critique_reply.visual_notes.relationship_arrow_a11y_label"
                            label=arrow.label
                          }}</span>
                        <button
                          type="button"
                          class="btn-small btn-default"
                          aria-pressed={{if
                            (eq arrow.id this.selectedRelationshipArrowId)
                            "true"
                            "false"
                          }}
                          disabled={{this.isPosting}}
                          {{on
                            "click"
                            (fn this.selectRelationshipArrow arrow.id)
                          }}
                        >{{i18n
                            "npn_critique_reply.visual_notes.a11y_select"
                          }}</button>
                        <button
                          type="button"
                          class="btn-small btn-flat"
                          disabled={{this.isPosting}}
                          {{on
                            "click"
                            (fn this.removeRelationshipArrowById arrow.id)
                          }}
                        >{{i18n
                            "npn_critique_reply.visual_notes.a11y_remove"
                          }}</button>
                      </li>
                    {{/each}}
                  </ul>
                </details>
              {{/if}}

              {{! `__version-status` removed — its content moved up
                  to the canonical __image-status-row right under the
                  image, eliminating the duplicate "Showing Original"
                  the user was seeing. }}

            </aside>

            {{! Processing Example sits inside the left pane wrapper
                so it shares the single scroll context with image-col
                rather than the writing pane. The actual section
                markup is rendered once further down (after the
                __layout closes) and moved here via SCSS… NO — we
                actually render it here. The conditional gate keeps
                it out of the DOM when not eligible. The section
                content begins below. }}
            {{#if this.processingExampleAvailable}}
              <section
                class="npn-critique-reply-modal__processing-example-row
                  npn-critique-reply-modal__processing-example
                  is-open"
                aria-labelledby="npn-critique-reply-processing-example-heading"
              >
                {{! Always-expanded section header. The disclosure
                    pattern was dropped per beta feedback — the
                    section is short enough that hiding it behind
                    "Add" / "Manage" added friction without saving
                    meaningful space. Heading + helper now read as a
                    quiet section break and the actions are always
                    one click away. }}
                <h4
                  id="npn-critique-reply-processing-example-heading"
                  class="npn-critique-reply-modal__processing-example-heading
                    npn-critique-reply-modal__optional-section-heading"
                >
                  {{i18n
                    "npn_critique_reply.modal.optional_processing_example_heading"
                  }}
                </h4>

                <div
                  id="npn-critique-reply-processing-example-content"
                  class="npn-critique-reply-modal__processing-example-content"
                >
                  {{#if this.hasProcessingExample}}
                    {{! Uploaded state: thumbnail + filename were
                        dropped per beta feedback — they weren't
                        useful. Replace / Remove live in the view-
                        toggle row above the image so they're always
                        visible without scrolling here. This section
                        just confirms the upload exists. }}
                    <p
                      class="npn-critique-reply-modal__processing-example-status-text"
                    >
                      {{i18n
                        "npn_critique_reply.modal.processing_example.uploaded"
                      }}
                    </p>
                  {{else}}
                    {{! Helper now lives inside the expanded content
                        so it surfaces only when the user opens the
                        section. Collapsed state stays minimal: just
                        heading + Add. }}
                    <p
                      class="npn-critique-reply-modal__optional-section-helper"
                    >
                      {{i18n
                        "npn_critique_reply.modal.optional_processing_example_helper"
                      }}
                    </p>
                    <div
                      class="npn-critique-reply-modal__processing-example-actions"
                    >
                      <a
                        class="btn btn-default btn-small npn-critique-reply-modal__processing-example-download"
                        href={{this.processingExampleSourceUrl}}
                        download={{this.processingExampleSourceDownloadFilename}}
                        rel="noopener"
                        target="_blank"
                      >
                        {{dIcon "download"}}
                        <span>
                          {{i18n
                            "npn_critique_reply.modal.processing_example.download"
                          }}
                        </span>
                      </a>
                      <DButton
                        class="btn-default btn-small npn-critique-reply-modal__processing-example-upload"
                        @action={{this.triggerProcessingExampleFilePicker}}
                        @icon="upload"
                        @label="npn_critique_reply.modal.processing_example.upload"
                        @disabled={{this.processingExampleUploading}}
                        @isLoading={{this.processingExampleUploading}}
                      />
                    </div>
                  {{/if}}

                  {{#if this.processingExampleError}}
                    <p
                      class="npn-critique-reply-modal__processing-example-error"
                      role="alert"
                    >
                      {{this.processingExampleError.message}}
                    </p>
                  {{/if}}

                  {{#if this.keptExample}}
                    <div
                      class="npn-critique-reply-modal__processing-example-actions"
                    >
                      <DButton
                        class="btn-default btn-small npn-critique-reply-modal__processing-example-retry"
                        @action={{this.retryProcessingExample}}
                        @icon="arrow-rotate-right"
                        @label="npn_critique_reply.modal.processing_example.retry"
                        @disabled={{this.isPosting}}
                      />
                      <DButton
                        class="btn-flat btn-small npn-critique-reply-modal__processing-example-remove-kept"
                        @action={{this.removeKeptExample}}
                        @icon="trash-can"
                        @label="npn_critique_reply.modal.processing_example.remove_kept"
                        @disabled={{this.isPosting}}
                      />
                    </div>
                  {{/if}}

                  <input
                    id="npn-critique-reply-processing-example-input"
                    class="npn-critique-reply-modal__processing-example-input"
                    type="file"
                    accept="image/*"
                    hidden
                    {{on "change" this.onProcessingExampleFileChange}}
                  />
                </div>
              </section>
            {{/if}}
              {{/if}}{{! end project wall / single image }}

              {{! Sentinel for the IntersectionObserver. Sits at the
                  end of __left-pane's scrollable content; when it
                  intersects the pane viewport the user is at the
                  bottom and the scroll cue hides. }}
              <span
                class="npn-critique-reply-modal__pane-sentinel"
                tabindex="-1"
                {{didInsert (fn this.setupPaneSentinel "left")}}
              ></span>
              {{#if this._leftPaneHasMore}}
                <button
                  type="button"
                  class="npn-critique-reply-modal__pane-scroll-cue"
                  aria-label={{i18n
                    "npn_critique_reply.modal.scroll_more_below"
                  }}
                  {{on "click" (fn this.scrollPaneDown "left")}}
                >
                  <span class="npn-critique-reply-modal__pane-scroll-cue-text">
                    {{i18n "npn_critique_reply.modal.scroll_more_below_label"}}
                  </span>
                  {{dIcon "chevron-down"}}
                </button>
              {{/if}}
            </div>{{! end __left-pane }}
          {{/if}}

          <div
            class="npn-critique-reply-modal__write-col"
            {{didInsert this.setupRightPane}}
          >
            {{! Your Critique is the first thing in the right pane (the
                intro line and the standalone Photographer's Request card
                were removed). The writing panel now leads, with the
                Photographer's Request folded in just under the context
                switcher; Photographer's Notes / Questions to Consider
                remain below as separate reference sections. }}
            <section
              class="npn-critique-reply-modal__textarea-section"
              {{didInsert this.setupUploads}}
            >
              {{! Discourse's uploader needs one, also without a button for it. }}
              <input
                id="npn-critique-reply-upload-input"
                type="file"
                multiple
                hidden
              />
              {{! Photographer's Request — a compact row at the TOP of the
                  writing panel (above the context switcher + editor), not a
                  standalone bordered card. Stays visible in both the
                  Overall Critique and Image Notes contexts since the
                  request is relevant to either. All values preserved;
                  per-field labels are kept for screen readers (visually
                  hidden) and the pills wrap gracefully on narrow widths. }}
              <section
                class="npn-critique-reply-modal__request"
                aria-labelledby="npn-critique-reply-request-heading"
              >
                {{! Photographer (OP) avatar — sits to the left, spanning
                    the heading + request values via CSS grid. Native
                    Discourse avatar: `data-user-card` opens the user card
                    on click, and the link falls back to their profile. }}
                {{#if this.photographer}}
                  <a
                    href={{this.photographerPath}}
                    data-user-card={{this.photographer.username}}
                    class="npn-critique-reply-modal__request-avatar"
                    aria-label={{this.photographerName}}
                    {{on "click" this.showPhotographerCard}}
                  >
                    {{dAvatar this.photographer imageSize="large"}}
                  </a>
                {{/if}}
                <h3
                  id="npn-critique-reply-request-heading"
                  class="npn-critique-reply-modal__request-heading"
                >
                  {{this.requestHeading}}
                </h3>

                {{! One row under the heading: request values aligned left,
                    the "View Photographer's Notes" action aligned right
                    (request + notes are both "what the photographer told
                    you"). Stays on one line at desktop widths; on narrow
                    widths the pills stay grouped and the button wraps
                    below. Opens the notes overlay over the right pane
                    only; the reference image stays visible. }}
                <div class="npn-critique-reply-modal__request-bar">
                  {{#if this.hasRequestSummary}}
                    <dl class="npn-critique-reply-modal__request-list">
                      {{#if this.critiqueStyleLabel}}
                        <div class="npn-critique-reply-modal__request-row">
                          <dt>{{i18n
                              "npn_critique_reply.modal.critique_style"
                            }}</dt>
                          <dd><span
                              class="npn-critique-reply-modal__request-value"
                            >{{this.critiqueStyleLabel}}</span></dd>
                        </div>
                      {{/if}}
                      {{#if this.feedbackFocusLabel}}
                        <div class="npn-critique-reply-modal__request-row">
                          <dt>{{i18n
                              "npn_critique_reply.modal.feedback_focus"
                            }}</dt>
                          <dd><span
                              class="npn-critique-reply-modal__request-value"
                            >{{this.feedbackFocusLabel}}</span></dd>
                        </div>
                      {{/if}}
                      {{#if this.weeklyChallengeTitle}}
                        <div class="npn-critique-reply-modal__request-row">
                          <dt>{{i18n
                              "npn_critique_reply.modal.weekly_challenge"
                            }}</dt>
                          <dd><span
                              class="npn-critique-reply-modal__request-value"
                            >{{this.weeklyChallengeTitle}}</span></dd>
                        </div>
                      {{/if}}
                      {{#if this.weeklyChallengeDates}}
                        <div class="npn-critique-reply-modal__request-row">
                          <dt>{{i18n
                              "npn_critique_reply.modal.weekly_challenge_dates"
                            }}</dt>
                          <dd><span
                              class="npn-critique-reply-modal__request-value"
                            >{{this.weeklyChallengeDates}}</span></dd>
                        </div>
                      {{/if}}
                    </dl>
                  {{else}}
                    <span class="npn-critique-reply-modal__no-request">
                      {{i18n "npn_critique_reply.modal.no_request_found"}}
                    </span>
                  {{/if}}

                  <button
                    type="button"
                    class="btn btn-default btn-small btn-icon-text
                      npn-critique-reply-modal__view-notes-trigger"
                    aria-haspopup="dialog"
                    aria-expanded={{if
                      this.photographersNotesOpen
                      "true"
                      "false"
                    }}
                    {{on "click" this.togglePhotographersNotes}}
                  >
                    {{dIcon "far-file-lines"}}
                    <span
                      class="d-button-label"
                    >{{this.photographersNotesViewLabel}}</span>
                  </button>
                </div>

                {{! Artistic-focus directive — turns the passive "Focus"
                    pill into an instruction at the point of writing.
                    Only for Artistic / Expressive image requests. }}
                {{#if this.artisticDirective}}
                  <p class="npn-critique-reply-modal__focus-directive">
                    {{this.artisticDirective}}
                  </p>
                {{/if}}
              </section>

              {{! Pinned "Feedback Requested" — the photographer's ask,
                  sourced from the submission row (npn_feedback_requested) and
                  kept visible above the editor to guide the critique. Clamped
                  to a few lines with a Show more/less toggle; omitted
                  entirely when there's no ask (reaction-style submissions,
                  or non-form / pre-plugin topics with no row). The full ask
                  also appears in the Photographer's Notes panel — the pin is
                  a working reference, the panel the full document. }}
              {{#if this.pinnedFeedbackRaw}}
                <div class="npn-critique-reply-modal__pinned-request">
                  <span
                    class="npn-critique-reply-modal__pinned-request-label"
                  >{{i18n
                      "npn_critique_reply.modal.pinned_feedback_label"
                    }}</span>
                  {{! Clamped = flattened plain text (clamps reliably);
                      expanded = the full cooked ask. Two branches, so the
                      didInsert re-measures whenever the pin collapses. }}
                  {{#if this._pinnedFeedbackExpanded}}
                    <div
                      class="npn-critique-reply-modal__pinned-request-body cooked"
                    >
                      {{this._pinnedFeedbackCooked}}
                    </div>
                  {{else}}
                    <div
                      class="npn-critique-reply-modal__pinned-request-body --clamped"
                      {{didInsert this.setupPinnedFeedback}}
                    >{{this._pinnedFeedbackText}}</div>
                  {{/if}}
                  {{#if this._pinnedFeedbackOverflows}}
                    <button
                      type="button"
                      class="btn-flat btn-small npn-critique-reply-modal__pinned-request-toggle"
                      {{on "click" this.togglePinnedFeedback}}
                    >{{if
                        this._pinnedFeedbackExpanded
                        (i18n "npn_critique_reply.modal.pinned_feedback_show_less")
                        (i18n "npn_critique_reply.modal.pinned_feedback_show_more")
                      }}</button>
                  {{/if}}
                </div>
              {{/if}}

              {{! Pinned photographer's intent (artistic requests only) —
                  what they said the image is about, kept beside the ask so
                  crop / processing suggestions get measured against what
                  the photographer was going for. Clamped tighter than the
                  ask (2 lines); the full text lives in the notes panel. }}
              {{#if this.pinnedIntentField}}
                <div
                  class="npn-critique-reply-modal__pinned-request
                    npn-critique-reply-modal__pinned-request--intent
                    {{if this._pinnedIntentEmpty '--empty'}}"
                >
                  <span
                    class="npn-critique-reply-modal__pinned-request-label"
                  >{{this.pinnedIntentLabel}}</span>
                  {{#if this._pinnedIntentExpanded}}
                    <div
                      class="npn-critique-reply-modal__pinned-request-body cooked"
                    >
                      {{this._pinnedIntentCooked}}
                    </div>
                  {{else}}
                    <div
                      class="npn-critique-reply-modal__pinned-request-body --clamped"
                      {{didInsert this.setupPinnedIntent}}
                    >{{this._pinnedIntentText}}</div>
                  {{/if}}
                  {{#if this._pinnedIntentOverflows}}
                    <button
                      type="button"
                      class="btn-flat btn-small npn-critique-reply-modal__pinned-request-toggle"
                      {{on "click" this.togglePinnedIntent}}
                    >{{if
                        this._pinnedIntentExpanded
                        (i18n "npn_critique_reply.modal.pinned_feedback_show_less")
                        (i18n "npn_critique_reply.modal.pinned_feedback_show_more")
                      }}</button>
                  {{/if}}
                </div>
              {{/if}}

              {{! Writing-context switcher + editor controls on one row,
                  directly above the editor: the Your Overall Critique / Your
                  Visual Notes tabs on the left, the formatting + insert-link
                  icons on the right. The Image/Visual Notes tab stays hidden
                  until there's something to put there. Until then there is
                  nothing to switch between, so the Overall label is a plain
                  heading instead of a tab that does nothing. The editor's
                  accessible name is carried by a visually-hidden <label>
                  below (see writingPanelHeading). }}
              <div class="npn-critique-reply-modal__editor-header">
                {{#if this.imageNotesTabAvailable}}
                  <div
                    class="npn-critique-reply-modal__context-switcher"
                    inert={{this.workPending}}
                    role="tablist"
                    aria-label={{i18n
                      "npn_critique_reply.modal.writing_context.switcher_label"
                    }}
                  >
                    <button
                      type="button"
                      role="tab"
                      id="npn-critique-reply-context-overall"
                      aria-controls="npn-critique-reply-textarea"
                      aria-selected={{if
                        (eq this.activeWritingContext "overall")
                        "true"
                        "false"
                      }}
                      class="npn-critique-reply-modal__context-tab
                        {{if
                          (eq this.activeWritingContext 'overall')
                          'is-active'
                        }}"
                      disabled={{this.isPosting}}
                      {{on "click" (fn this.setWritingContext "overall")}}
                    >{{this.overallTabLabel}}{{#if this.hasOverallContent}}
                        <span
                          class="npn-critique-reply-modal__context-tab-dot"
                          aria-label={{i18n
                            "npn_critique_reply.modal.writing_context.overall_has_content"
                          }}
                        ></span>
                      {{/if}}</button>
                    <button
                      type="button"
                      role="tab"
                      id="npn-critique-reply-context-image"
                      aria-controls="npn-critique-reply-textarea"
                      aria-selected={{if
                        (eq this.activeWritingContext "image")
                        "true"
                        "false"
                      }}
                      class="npn-critique-reply-modal__context-tab
                        {{if
                          (eq this.activeWritingContext 'image')
                          'is-active'
                        }}"
                      disabled={{this.isPosting}}
                      {{on "click" (fn this.setWritingContext "image")}}
                    >{{this.imageNotesTabLabel}}{{#if this.activeImageMarkCount}}
                        <span
                          class="npn-critique-reply-modal__context-tab-count"
                          title={{this.imageNotesCountLabel}}
                          aria-label={{this.imageNotesCountLabel}}
                        >{{this.activeImageMarkCount}}</span>
                      {{/if}}</button>
                  </div>
                {{else}}
                  <h3
                    class="npn-critique-reply-modal__writing-heading"
                  >{{this.overallTabLabel}}</h3>
                {{/if}}

                {{! A button in this row, and a row of its own once there is
                    more to show, so that voice notes leave the editor in
                    view. It is one component throughout: a take ends when its
                    component goes away. }}
                {{#if this.voiceNoteAvailable}}
                  <NpnCritiqueVoiceRecorder
                    class="npn-critique-reply-modal__voice-note"
                    inert={{this.workPending}}
                    @voiceNote={{this.voiceNote}}
                    @onChange={{this.setVoiceNote}}
                    @onRecordingStart={{this.startVoicePointerCapture}}
                    @onRecordingStop={{this.stopVoicePointerCapture}}
                    @onBusyChange={{this.setVoiceBusy}}
                    @capturesPointer={{this.hasImage}}
                    @topicId={{this.topic.id}}
                    @disabled={{this.isPosting}}
                  />
                {{/if}}

                {{#unless this.linkFormOpen}}
                  <div
                    class="npn-critique-reply-modal__toolbar"
                    role="toolbar"
                    aria-label={{i18n "npn_critique_reply.modal.toolbar.label"}}
                  >
                    {{#if this.richEditorEnabled}}
                      {{! Two compact icon-only controls grouped to the
                          right: the "font" toggle reveals DEditor's
                          formatting toolbar (which also carries the
                          Markdown/WYSIWYG switch) and stays hidden by
                          default; the "link" icon opens the inline
                          insert-link form. No "markdown supported" hint —
                          in WYSIWYG that copy would be misleading. }}
                      <div class="npn-critique-reply-modal__toolbar-actions">
                        <DButton
                          @icon="font"
                          @translatedTitle={{this.formatToggleLabel}}
                          @translatedAriaLabel={{this.formatToggleLabel}}
                          @action={{this.toggleCritiqueToolbar}}
                          @disabled={{this.isPosting}}
                          aria-pressed={{if
                            this.critiqueToolbarOpen
                            "true"
                            "false"
                          }}
                          class="btn-flat btn-small npn-critique-reply-modal__toolbar-button npn-critique-reply-modal__toolbar-icon npn-critique-reply-modal__format-toggle
                            {{if this.critiqueToolbarOpen '--active'}}"
                        />
                        {{#if this.sequenceImages}}
                          <DButton
                            @icon="film"
                            @title="npn_submissions.sequence.toolbar_button"
                            @ariaLabel="npn_submissions.sequence.toolbar_button"
                            @action={{this.openSequenceBuilder}}
                            @disabled={{this.isPosting}}
                            class="btn-flat btn-small npn-critique-reply-modal__toolbar-button npn-critique-reply-modal__toolbar-icon npn-critique-reply-modal__sequence-button"
                            inert={{this.workPending}}
                          />
                        {{/if}}
                        <DButton
                          @icon="link"
                          @title="npn_critique_reply.modal.toolbar.insert_link"
                          @ariaLabel="npn_critique_reply.modal.toolbar.insert_link"
                          @action={{this.openLinkForm}}
                          @disabled={{this.isPosting}}
                          class="btn-flat btn-small npn-critique-reply-modal__toolbar-button npn-critique-reply-modal__toolbar-icon"
                        />
                      </div>
                    {{else}}
                      <span class="npn-critique-reply-modal__toolbar-hint">
                        {{i18n "npn_critique_reply.modal.markdown_supported"}}
                      </span>
                      {{#if this.sequenceImages}}
                        <DButton
                          @icon="film"
                          @label="npn_submissions.sequence.toolbar_button"
                          @action={{this.openSequenceBuilder}}
                          @disabled={{this.isPosting}}
                          class="btn-flat btn-small npn-critique-reply-modal__toolbar-button npn-critique-reply-modal__sequence-button"
                          inert={{this.workPending}}
                        />
                      {{/if}}
                      <DButton
                        @icon="link"
                        @label="npn_critique_reply.modal.toolbar.insert_link"
                        @action={{this.openLinkForm}}
                        @disabled={{this.isPosting}}
                        class="btn-flat btn-small npn-critique-reply-modal__toolbar-button"
                      />
                    {{/if}}
                  </div>
                {{/unless}}
              </div>

              {{! One-time reassurance shown the first time adding a visual
                  note auto-switches to Image Notes while an Overall Critique
                  is written — so the critic sees their writing isn't lost,
                  just under the other tab. Dismissible; won't return once
                  seen (or once they click back to Overall Critique). }}
              {{#if this._contextSwitchHintVisible}}
                <div
                  class="npn-critique-reply-modal__context-hint"
                  role="status"
                >
                  <span class="npn-critique-reply-modal__context-hint-text">
                    {{i18n
                      "npn_critique_reply.modal.writing_context.switch_hint"
                    }}
                  </span>
                  <DButton
                    class="btn-flat btn-small npn-critique-reply-modal__context-hint-dismiss"
                    @icon="xmark"
                    @label="npn_critique_reply.modal.writing_context.switch_hint_dismiss"
                    @action={{this.dismissContextSwitchHint}}
                  />
                </div>
              {{/if}}

              {{#if this.imageNotesContextLabel}}
                <p
                  class="npn-critique-reply-modal__context-indicator"
                  aria-live="polite"
                >
                  {{this.imageNotesContextLabel}}
                </p>
              {{/if}}

              {{#if this.validationMessage}}
                <p
                  class="npn-critique-reply-modal__inline-message --validation"
                  role="alert"
                >
                  {{this.validationMessage}}
                </p>
              {{/if}}
              {{#if this.errorMessage}}
                <div
                  class="npn-critique-reply-modal__inline-message --error"
                  role="alert"
                >
                  <span
                    class="npn-critique-reply-modal__inline-message-text"
                  >{{this.errorMessage}}</span>
                  {{! Fallback offered only when the failure was from the
                      visual-notes pipeline. Server validation errors don't
                      get a "post without visual notes" out, since the
                      problem isn't the export. }}
                  {{#if (eq this.visualNotesFailureContext "post")}}
                    <DButton
                      class="btn-small btn-flat npn-critique-reply-modal__fallback-action"
                      @action={{this.retryPostWithoutVisualNotes}}
                      @label="npn_critique_reply.modal.post_without_visual_notes"
                      @disabled={{this.isPosting}}
                    />
                  {{else if (eq this.visualNotesFailureContext "edit")}}
                    <DButton
                      class="btn-small btn-flat npn-critique-reply-modal__fallback-action"
                      @action={{this.retryEditWithoutVisualNotes}}
                      @label="npn_critique_reply.modal.continue_without_visual_notes"
                      @disabled={{this.isPosting}}
                    />
                  {{/if}}
                  {{! Always-on diagnostic copy button. Snapshots
                      pipeline state, browser info, server response,
                      and the last export/upload diagnostics into a
                      markdown JSON block on the clipboard. One-click
                      sharing replaces the back-and-forth of asking
                      the user to open devtools + paste console
                      output. }}
                  {{#if this._lastFailureReport}}
                    <DButton
                      class="btn-small btn-flat npn-critique-reply-modal__diagnostic-action"
                      @icon="clipboard"
                      @action={{this.copyFailureDiagnostic}}
                      @label="npn_critique_reply.modal.copy_diagnostic"
                      @title="npn_critique_reply.modal.copy_diagnostic_title"
                      @disabled={{this.isPosting}}
                    />
                  {{/if}}
                </div>
              {{/if}}
              {{#if this.statusMessage}}
                <p
                  class="npn-critique-reply-modal__inline-message --status"
                  role="status"
                  aria-live="polite"
                >
                  {{this.statusMessage}}
                </p>
              {{/if}}

              {{! Inline insert-link form. Replaces the header's toolbar
                  controls while open (rendered here, just below the
                  header). INLINE, not a sub-modal: Discourse's modal
                  service swaps the active modal instead of stacking,
                  which would dismiss the critique workspace if we used
                  DModal here. }}
              {{#if this.linkFormOpen}}
                <form
                  class="npn-critique-reply-modal__link-form"
                  aria-label={{i18n
                    "npn_critique_reply.modal.toolbar.link_modal.title"
                  }}
                  {{on "submit" this.submitLinkForm}}
                >
                  <label class="npn-critique-reply-modal__link-form-label">
                    <span>{{i18n
                        "npn_critique_reply.modal.toolbar.link_modal.url_label"
                      }}</span>
                    <input
                      class="npn-critique-reply-modal__link-form-input"
                      type="url"
                      autocomplete="off"
                      placeholder={{i18n
                        "npn_critique_reply.modal.toolbar.link_modal.url_placeholder"
                      }}
                      value={{this.linkFormUrl}}
                      {{on "input" this.updateLinkFormUrl}}
                      required
                      autofocus
                    />
                  </label>
                  <label class="npn-critique-reply-modal__link-form-label">
                    <span>{{i18n
                        "npn_critique_reply.modal.toolbar.link_modal.text_label"
                      }}</span>
                    <input
                      class="npn-critique-reply-modal__link-form-input"
                      type="text"
                      value={{this.linkFormText}}
                      {{on "input" this.updateLinkFormText}}
                    />
                  </label>
                  <div class="npn-critique-reply-modal__link-form-actions">
                    <DButton
                      @label="npn_critique_reply.modal.toolbar.link_modal.cancel"
                      @action={{this.closeLinkForm}}
                      @disabled={{this.isPosting}}
                      class="btn-flat npn-critique-reply-modal__link-form-cancel"
                    />
                    <DButton
                      @label="npn_critique_reply.modal.toolbar.link_modal.insert"
                      @action={{this.submitLinkForm}}
                      @disabled={{this.linkFormInsertDisabled}}
                      class="btn-primary npn-critique-reply-modal__link-form-submit"
                    />
                  </div>
                  <p class="npn-critique-reply-modal__link-form-note">
                    {{i18n
                      "npn_critique_reply.modal.toolbar.link_modal.markdown_note"
                    }}
                  </p>
                </form>
              {{/if}}

              {{! Visually-hidden label preserving the editor's accessible
                  name now that the visible "Your Critique" heading is gone
                  (the active tab shows the context visually). Targets either
                  editor branch — both carry id "npn-critique-reply-textarea".
                  }}
              <label
                for="npn-critique-reply-textarea"
                class="npn-critique-reply-modal__sr-only"
              >{{this.writingPanelHeading}}</label>

              {{! The region is there before the line, since a screen reader
                  only reads what is added to one that it already knows. }}
              {{#if (or (not this.editorChosen) this.richEditorLost)}}
                <div role="status">
                  {{#if this.richEditorLost}}
                    <p
                      class="npn-critique-reply-modal__inline-message --status npn-critique-reply-modal__plain-editor-note"
                    >
                      {{i18n "npn_critique_reply.modal.plain_editor"}}
                    </p>
                  {{/if}}
                </div>
              {{/if}}

              {{#if this.richEditorEnabled}}
                {{! EXPERIMENTAL rich (WYSIWYG) editor. The value stays
                    markdown, so it feeds the same draft/preview/post
                    pipeline as the textarea. @onSetup captures the
                    unified TextManipulation (for Insert-link / quote
                    inserts); @change mirrors the markdown back into the
                    active writing context. @topicId/@categoryId give it
                    native @mention/#hashtag/:emoji autocomplete. }}
                <div
                  class="npn-critique-reply-modal__editor-wrap
                    {{if this.critiqueToolbarOpen '--toolbar-open'}}"
                >
                  {{! A SEPARATE editor per writing context. The two if
                      branches are distinct component instances, so switching
                      contexts tears one down and builds the other — each
                      starts with a clean ProseMirror document seeded from its
                      own field, sidestepping core's skip-re-seed-when-value-
                      equals-lastSerialized guard that otherwise left the
                      prior context's text on screen. Each binds value/change
                      to its OWN field so a late teardown change cannot
                      clobber the other context. }}
                  {{#if (and this.editorChosen this.writingContextIsImage)}}
                    <DEditor
                      @value={{this._activeImageNotes}}
                      @change={{this.onImageNotesChange}}
                      @onSetup={{this.setupEditorManipulation}}
                      @forceEditorMode={{this.forcedEditorMode}}
                      @topicId={{this.topic.id}}
                      @categoryId={{this.topic.category_id}}
                      @placeholder={{i18n
                        "npn_critique_reply.modal.textarea_placeholder"
                      }}
                      @disabled={{this.isPosting}}
                      @showLink={{false}}
                      @textAreaId="npn-critique-reply-textarea"
                      class="npn-critique-reply-modal__editor"
                      data-writing-context="image"
                    />
                  {{else if this.editorChosen}}
                    <DEditor
                      @value={{this.overallCritiqueText}}
                      @change={{this.onOverallCritiqueChange}}
                      @onSetup={{this.setupEditorManipulation}}
                      @forceEditorMode={{this.forcedEditorMode}}
                      @topicId={{this.topic.id}}
                      @categoryId={{this.topic.category_id}}
                      @placeholder={{this.overallCritiquePlaceholder}}
                      @disabled={{this.isPosting}}
                      @showLink={{false}}
                      @textAreaId="npn-critique-reply-textarea"
                      class="npn-critique-reply-modal__editor"
                      data-writing-context="overall"
                    />
                  {{/if}}
                </div>
              {{else}}
                <Textarea
                  id="npn-critique-reply-textarea"
                  class="npn-critique-reply-modal__textarea"
                  @value={{this.activeWritingText}}
                  placeholder={{i18n
                    "npn_critique_reply.modal.textarea_placeholder"
                  }}
                  disabled={{this.isPosting}}
                  {{on "input" this.clearValidationOnInput}}
                  {{didInsert this.setupTextarea}}
                />
              {{/if}}
            </section>

            {{! Photographer's Notes are no longer an inline disclosure
                here — they open in an overlay panel (rendered in the
                modal body) via the "View Photographer's Notes" trigger
                under the request, so reading them never pushes the
                editor down. }}

            <section
              class="npn-critique-reply-modal__questions"
              aria-labelledby="npn-critique-reply-questions-heading"
            >
              <h3
                id="npn-critique-reply-questions-heading"
                class="npn-critique-reply-modal__questions-heading"
              >
                {{i18n "npn_critique_reply.modal.questions_to_consider"}}
              </h3>

              {{! Default trio — adapts to critique style + feedback
                  focus. Reads as quiet guidance: no buttons, no
                  insert affordances, just three short questions. }}
              <ul class="npn-critique-reply-modal__questions-list">
                {{#each this.defaultQuestions as |question|}}
                  <li
                    class="npn-critique-reply-modal__question-item"
                  >{{question}}</li>
                {{/each}}
              </ul>

              {{! Expandable More-ideas panel — same grouped bank
                  across every topic, with two conditional groups
                  (visual notes / project sequence). Persists open/
                  closed via localStorage + draft.ui. Still no
                  insert affordances; the panel is reference only. }}
              <button
                type="button"
                class="npn-critique-reply-modal__more-ideas-toggle"
                aria-expanded={{if this.moreIdeasExpanded "true" "false"}}
                aria-controls="npn-critique-reply-more-ideas"
                {{on "click" this.toggleMoreIdeas}}
              >
                {{#if this.moreIdeasExpanded}}
                  {{dIcon "chevron-up"}}
                  <span>{{i18n
                      "npn_critique_reply.modal.more_ideas_hide"
                    }}</span>
                {{else}}
                  {{dIcon "chevron-down"}}
                  <span>{{i18n
                      "npn_critique_reply.modal.more_ideas_show"
                    }}</span>
                {{/if}}
              </button>

              {{#if this.moreIdeasExpanded}}
                <div
                  id="npn-critique-reply-more-ideas"
                  class="npn-critique-reply-modal__more-ideas"
                >
                  {{#each this.moreIdeasGroups as |group|}}
                    <div class="npn-critique-reply-modal__prompt-group">
                      <h4
                        class="npn-critique-reply-modal__prompt-group-title"
                      >{{group.title}}</h4>
                      <ul
                        class="npn-critique-reply-modal__prompt-group-list"
                      >
                        {{#each group.prompts as |prompt|}}
                          <li
                            class="npn-critique-reply-modal__prompt-group-item"
                          >{{prompt}}</li>
                        {{/each}}
                      </ul>
                    </div>
                  {{/each}}
                </div>
              {{/if}}
            </section>

            {{! Sentinel + scroll cue for the write pane. Same shape
                as the left-pane cue — sentinel at the end of the
                scrollable content, sticky chevron when more is
                below. }}
            <span
              class="npn-critique-reply-modal__pane-sentinel"
              tabindex="-1"
              {{didInsert (fn this.setupPaneSentinel "right")}}
            ></span>
            {{#if this._rightPaneHasMore}}
              <button
                type="button"
                class="npn-critique-reply-modal__pane-scroll-cue"
                aria-label={{i18n
                  "npn_critique_reply.modal.scroll_more_below"
                }}
                {{on "click" (fn this.scrollPaneDown "right")}}
              >
                <span class="npn-critique-reply-modal__pane-scroll-cue-text">
                  {{i18n "npn_critique_reply.modal.scroll_more_below_label"}}
                </span>
                {{dIcon "chevron-down"}}
              </button>
            {{/if}}
          </div>

          {{! Photographer's Notes overlay — a grid sibling of the write
              column, placed in the same (last) grid cell so it covers
              ONLY the right writing pane; the reference image + visual
              tools on the left stay visible. Non-modal (the parent DModal
              owns the focus trap); on mobile it becomes a full-screen
              sheet (see SCSS). Lazy-loaded cooked OP content reuses the
              same in-notes text selection + Quote. }}
          {{#if this.photographersNotesOpen}}
            <div
              class="npn-critique-reply-modal__notes-panel"
              role="dialog"
              aria-modal="false"
              aria-labelledby="npn-critique-reply-notes-panel-title"
              tabindex="-1"
              {{didInsert this.focusNotesPanel}}
            >
              <div class="npn-critique-reply-modal__notes-panel-header">
                <h3
                  id="npn-critique-reply-notes-panel-title"
                  class="npn-critique-reply-modal__notes-panel-title"
                >
                  {{this.photographersNotesTitle}}
                </h3>
                <DButton
                  class="btn-flat npn-critique-reply-modal__notes-panel-close"
                  @icon="xmark"
                  @action={{this.closePhotographersNotes}}
                  @title="npn_critique_reply.modal.photographers_notes.close"
                  @ariaLabel="npn_critique_reply.modal.photographers_notes.close"
                />
              </div>
              <div class="npn-critique-reply-modal__notes-panel-body">
                {{#if this._structuredNotesCooked}}
                  {{! Built from the submission row's structured fields (the
                      ask first), cooked through Discourse's pipeline. One
                      shared .cooked container so the Quote-selection listener
                      spans all sections. Falls back to the cooked OP body
                      below when there is no submission row. }}
                  <div
                    class="npn-critique-reply-modal__photographers-notes-body cooked"
                    {{didInsert this.setupPhotographersNotes}}
                    {{willDestroy this.teardownPhotographersNotes}}
                  >
                    {{this._structuredNotesCooked}}
                  </div>
                {{else if this.hasStructuredNotes}}
                  {{! Structured sections are being cooked (client-side);
                      brief, but avoid a flash of empty panel. }}
                  <p
                    class="npn-critique-reply-modal__photographers-notes-status"
                    aria-live="polite"
                  >
                    {{i18n
                      "npn_critique_reply.modal.photographers_notes.loading"
                    }}
                  </p>
                {{else if this._opCookedLoading}}
                  <p
                    class="npn-critique-reply-modal__photographers-notes-status"
                    aria-live="polite"
                  >
                    {{i18n
                      "npn_critique_reply.modal.photographers_notes.loading"
                    }}
                  </p>
                {{else if this.opCookedSafe}}
                  <div
                    class="npn-critique-reply-modal__photographers-notes-body cooked"
                    {{didInsert this.setupPhotographersNotes}}
                    {{willDestroy this.teardownPhotographersNotes}}
                  >
                    {{this.opCookedSafe}}
                  </div>
                {{else if this._opCookedError}}
                  <p
                    class="npn-critique-reply-modal__photographers-notes-status --error"
                    role="alert"
                  >
                    {{i18n
                      "npn_critique_reply.modal.photographers_notes.failed"
                    }}
                  </p>
                {{/if}}
              </div>
            </div>
          {{/if}}

        </div>

        {{! Preview Critique overlay. Rendered as a sibling to the edit
            UI rather than replacing it so the Konva stage, autocomplete,
            and other long-lived state survive a round-trip into preview
            and back. CSS gates visibility from the modal's --preview
            class (see npn-critique-reply.scss). }}
        {{#if this.previewMode}}
          <section
            class="npn-critique-reply-modal__preview"
            role="region"
            aria-labelledby="npn-critique-reply-preview-heading"
          >
            <header class="npn-critique-reply-modal__preview-header">
              <h2
                id="npn-critique-reply-preview-heading"
                class="npn-critique-reply-modal__preview-title"
                tabindex="-1"
              >{{i18n
                  "npn_critique_reply.modal.preview_header_title"
                }}</h2>
              <p class="npn-critique-reply-modal__preview-subtitle">{{i18n
                  "npn_critique_reply.modal.preview_header_subtitle"
                }}</p>
              {{! Artistic requests: one last nudge before posting. A
                  reminder only — never blocks Post. }}
              {{#if this.artisticPreviewReminder}}
                <p class="npn-critique-reply-modal__preview-focus-reminder">
                  {{this.artisticPreviewReminder}}
                </p>
              {{/if}}
            </header>
            <div class="npn-critique-reply-modal__preview-body">
              {{! General critique section — shows the prose that
                  isn't routed under any single image. When the user
                  has annotation-only text (every paragraph belongs
                  to a specific image) this collapses; image
                  sections below carry the prose. Empty placeholder
                  only fires when there's no preview-eligible
                  content at all. }}
              {{#if this.previewHasText}}
                <section
                  class="npn-critique-reply-modal__preview-section
                    npn-critique-reply-modal__preview-section--critique"
                >
                  <h3
                    class="npn-critique-reply-modal__preview-section-title"
                  >
                    {{i18n
                      "npn_critique_reply.modal.preview_section_critique"
                    }}
                  </h3>
                  <div
                    class="npn-critique-reply-modal__preview-text cooked"
                  >{{this.previewTextHtml}}</div>
                </section>
              {{/if}}
              {{#if this.previewShowEmptyPlaceholder}}
                <section
                  class="npn-critique-reply-modal__preview-section
                    npn-critique-reply-modal__preview-section--critique"
                >
                  <h3
                    class="npn-critique-reply-modal__preview-section-title"
                  >
                    {{i18n
                      "npn_critique_reply.modal.preview_section_critique"
                    }}
                  </h3>
                  <p
                    class="npn-critique-reply-modal__preview-text-empty"
                  >{{i18n
                      "npn_critique_reply.modal.preview_empty_text"
                    }}</p>
                </section>
              {{/if}}

              {{#if this._previewSnapshot.hasVisualNotes}}
                {{! Iteration variable is `imgEntry` (NOT `img`)
                    because `<img>` is also an HTML element. In
                    strict-mode gjs/Glimmer, naming the each block-
                    scope variable `img` causes the literal `<img />`
                    inside the block to be parsed as a dynamic
                    component invocation against that variable —
                    surfacing "Expected a dynamic component
                    definition" mid-render. Same applies to
                    `<input>` / `<table>` / etc. for future
                    iterations. }}
                {{#each
                  this._previewSnapshot.visualNotesImages as |imgEntry|
                }}
                  <section
                    class="npn-critique-reply-modal__preview-section
                      npn-critique-reply-modal__preview-section--visual-notes"
                  >
                    <h3
                      class="npn-critique-reply-modal__preview-section-title"
                    >
                      {{#if imgEntry.label}}{{imgEntry.label}}{{else}}{{i18n
                          "npn_critique_reply.modal.preview_section_visual_notes"
                        }}{{/if}}
                    </h3>
                    {{#if imgEntry.paragraphsHtml}}
                      <div
                        class="npn-critique-reply-modal__preview-text cooked"
                      >{{imgEntry.paragraphsHtml}}</div>
                    {{/if}}
                    {{#if imgEntry.objectUrl}}
                      <img
                        class="npn-critique-reply-modal__preview-image"
                        src={{imgEntry.objectUrl}}
                        alt={{i18n
                          "npn_critique_reply.modal.preview_section_visual_notes"
                        }}
                      />
                    {{/if}}
                  </section>
                {{/each}}
              {{/if}}

              {{#if this._previewSnapshot.hasProcessingExample}}
                <section
                  class="npn-critique-reply-modal__preview-section
                    npn-critique-reply-modal__preview-section--processing-example"
                >
                  <h3 class="npn-critique-reply-modal__preview-section-title">
                    {{i18n
                      "npn_critique_reply.modal.preview_section_processing_example"
                    }}
                  </h3>
                  <img
                    class="npn-critique-reply-modal__preview-image"
                    src={{this._previewSnapshot.processingExampleUrl}}
                    alt={{i18n
                      "npn_critique_reply.modal.preview_section_processing_example"
                    }}
                  />
                </section>
              {{/if}}
            </div>
          </section>
        {{/if}}
      </:body>

      <:footer>
        {{! Footer hierarchy: Preview is the natural next step, so in the
            editing state it leads as the primary action and Post Critique
            follows as a clearly-available secondary (Post still submits
            directly — no forced preview gate). In PREVIEW state the order
            flips: Post is the confirm action (primary) and "Back to edit"
            returns. Post's label becomes "Update critique" when editing an
            existing post. }}
        {{#if this.previewMode}}
          <DButton
            class="btn-primary npn-critique-reply-modal__post"
            @action={{this.postCritique}}
            @icon="reply"
            @label={{this.postButtonLabel}}
            @disabled={{this.isPosting}}
            @isLoading={{this.isPosting}}
          />
          <DButton
            class="npn-critique-reply-modal__back-to-edit"
            @action={{this.exitPreview}}
            @icon="arrow-left"
            @label="npn_critique_reply.modal.preview_back_to_edit"
            @disabled={{this.isPosting}}
          />
        {{else}}
          <DButton
            class="btn-primary npn-critique-reply-modal__preview-button"
            @action={{this.enterPreview}}
            @icon="eye"
            @label={{this.previewButtonLabel}}
            @title={{this.previewButtonTitle}}
            @disabled={{or this.previewBuilding this.workPending}}
            @isLoading={{this.previewBuilding}}
          />
          <DButton
            class="btn-default npn-critique-reply-modal__post"
            @action={{this.postCritique}}
            @icon="reply"
            @label={{this.postButtonLabel}}
            @disabled={{or this.isPosting this.workPending}}
            @isLoading={{this.isPosting}}
          />
        {{/if}}
        {{! The standard-composer hand-off used to live here. Beta
            feedback: even rendered as a muted text link, "Use Standard
            Composer" added confusion about whether the workspace was
            optional or how drafts moved between the two surfaces.
            Removed. The underlying editInComposer / _launchComposer
            actions stay in place because the visual-notes failure
            recovery path ("Continue without visual notes") still
            uses _doEditInComposer to bail to the composer when an
            upload fails. }}

        {{! Server-side draft status + Discard action. Quiet — sits in
            the middle of the footer alongside the primary buttons. It isn't
            read aloud as it changes, see _sayDraftStatus(). }}
        {{#if this.draftsEnabled}}
          <span
            class="npn-critique-reply-modal__draft-status
              npn-critique-reply-modal__draft-status--{{this.draftStatus}}"
          >
            {{#if this.draftStatusLabel}}
              {{this.draftStatusLabel}}
            {{/if}}
          </span>
          {{#if this.showDraftDiscard}}
            <DButton
              class="btn-flat npn-critique-reply-modal__discard-draft"
              @action={{this.discardDraft}}
              @label="npn_critique_reply.modal.drafts.discard"
              @disabled={{this.isPosting}}
            />
          {{/if}}
        {{/if}}

        {{! Quiet — pushed to the far right via flex on the footer.
            Goes through `cancelOrExitFocus` so first press exits
            Visual Focus Mode rather than closing the modal — the
            X button has the same behaviour via DModal's beforeClose. }}
        <DButton
          class="btn-flat npn-critique-reply-modal__cancel"
          @action={{this.cancelOrExitFocus}}
          @label="npn_critique_reply.modal.cancel"
          @disabled={{this.isPosting}}
        />
      </:footer>
    </DModal>
  </template>
}
