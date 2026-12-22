import Component from "@glimmer/component";
import { fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { service } from "@ember/service";
import { tracked } from "@glimmer/tracking";
import didInsert from "@ember/render-modifiers/modifiers/did-insert";
import didUpdate from "@ember/render-modifiers/modifiers/did-update";
import willDestroy from "@ember/render-modifiers/modifiers/will-destroy";
import { modifier } from "ember-modifier";
import lightbox from "discourse/lib/lightbox";
import dIcon from "discourse/ui-kit/helpers/d-icon";
import { eq } from "discourse/truth-helpers";
import { i18n } from "discourse-i18n";
import { createAnnotationStage } from "../lib/npn-critique-reply-konva-stage";
import { recordPluginError } from "../lib/npn-critique-reply-error-bus";
import { logImageContrastProbe } from "../lib/npn-critique-reply-mark-contrast";

// Wraps the OP's primary image inside the Critique Helper modal and
// hosts the Visual Notes overlay.
//
// Renderer strategy (spike): try Konva first, fall back to the existing
// HTML pin overlay if Konva fails to load or fails to mount. Konva is
// lazy-loaded — only when the user activates note mode OR opens the
// modal on a topic that already has pins. Normal topic pages never
// fetch Konva.
//
// The data model is unchanged: pins remain `{ number, xPct, yPct }`
// in the modal, and the schema in `lib/npn-critique-reply-annotation-
// schema.js` stays canonical. Konva is purely a renderer that consumes
// the pin list and emits add/select callbacks.

const positionPin = modifier(function (element, [xPct, yPct]) {
  element.style.left = `${xPct}%`;
  element.style.top = `${yPct}%`;
});

export default class NpnCritiqueImageReference extends Component {
  @service siteSettings;

  // DOM refs captured via didInsert.
  _imageElement = null;
  // Feasibility-prototype gate — only run the mark-contrast probe
  // once per image swap, regardless of how many times mountKonva is
  // called. Plain field (not @tracked) — no UI depends on it.
  _markContrastProbedFor = null;

  // Konva stage handle (returned by createAnnotationStage). `null`
  // means: not loaded, or loading, or load failed and we're on the
  // HTML fallback path.
  @tracked _konvaStage = null;

  // True once we've decided to attempt Konva for this modal session.
  // Flips to true on the first frame where note mode is active or
  // pins exist. The container div renders only when this is true.
  @tracked _konvaContainerNeeded = false;

  // True if Konva loading or stage initialization threw. Sticky for
  // the modal session — we don't retry until the modal reopens.
  @tracked _konvaFailed = false;

  // Inflight load guard so a flurry of arg changes can't kick off
  // multiple parallel loadScript calls.
  _konvaInitInFlight = false;

  // Component destroy guard so async tasks completing after teardown
  // don't touch a torn-down stage / tracked properties.
  _destroyed = false;

  // Natural (intrinsic) pixel size of the loaded image. Fed to the
  // lightbox anchor's `.informations` so PhotoSwipe can zoom to actual
  // pixels for a sharpness check. 0 until the image decodes.
  @tracked _naturalWidth = 0;
  @tracked _naturalHeight = 0;

  get altText() {
    return this.args.alt ?? i18n("npn_critique_reply.modal.image_alt");
  }

  // The "inspect detail" zoom affordance is only meaningful once we
  // know the real dimensions (so the lightbox can offer 100%).
  get canZoom() {
    return this._naturalWidth > 0 && this._naturalHeight > 0;
  }

  // With no tool chosen, pressing the photograph opens it larger, as it
  // does everywhere else on the site. A chosen tool owns every press, and
  // so does a voice note being recorded: presses are part of that take.
  get canEnlarge() {
    return this.canZoom && !this.args.visualMode && !this.args.pointerRecording;
  }

  get enlargeLabel() {
    return i18n("npn_critique_reply.modal.image_enlarge", {
      image: this.altText,
    });
  }

  get pins() {
    return Array.isArray(this.args.pins) ? this.args.pins : [];
  }

  // Should the Konva container be in the DOM right now? We only mount
  // the container element after we've actually decided to use Konva
  // for this session, AND the load hasn't failed.
  get _showKonvaContainer() {
    return this._konvaContainerNeeded && !this._konvaFailed;
  }

  // HTML overlay (the pre-Konva renderer) shows whenever Konva isn't
  // active. That covers three cases:
  //   1. Konva hasn't been triggered yet (no note mode, no pins).
  //   2. Konva is loading — fallback shows during the brief window.
  //   3. Konva failed to load (network, missing vendor file, etc.).
  get _showHtmlOverlay() {
    return !this._konvaContainerNeeded || this._konvaFailed;
  }

  // Decide whether we need to start loading Konva for this session.
  // Triggers: any visual mode active, or any existing annotation.
  _maybeFlagKonvaNeeded() {
    if (this._konvaContainerNeeded || this._konvaFailed) {
      return;
    }
    if (
      this.args.visualMode ||
      this.pins.length > 0 ||
      this.args.crop ||
      (this.args.eyePaths?.length ?? 0) > 0 ||
      (this.args.attentionPulls?.length ?? 0) > 0 ||
      (this.args.strongAreas?.length ?? 0) > 0 ||
      (this.args.directionArrows?.length ?? 0) > 0 ||
      (this.args.relationshipArrows?.length ?? 0) > 0
    ) {
      this._konvaContainerNeeded = true;
    }
  }

  // ---- DOM ref capture --------------------------------------------

  @action
  registerImage(element) {
    this._imageElement = element;
    // Cached images may already be decoded by the time this runs.
    this._captureNaturalSize();
    // If the modal opened mid-session with pins already present (a
    // future scenario), trigger Konva loading immediately.
    this._maybeFlagKonvaNeeded();
  }

  @action
  handleImageLoad() {
    // Record the intrinsic size for the zoom/inspect lightbox. (The
    // resize observer inside the stage handles annotation reflow.)
    this._captureNaturalSize();
  }

  _captureNaturalSize() {
    const img = this._imageElement;
    if (!img) {
      return;
    }
    if (img.naturalWidth > 0 && img.naturalHeight > 0) {
      this._naturalWidth = img.naturalWidth;
      this._naturalHeight = img.naturalHeight;
    }
  }

  // Open the currently-displayed reference image in Discourse's
  // PhotoSwipe lightbox (fullscreen + scroll/pinch zoom to 100% + pan)
  // so the critic can inspect detail / sharpness. Mirrors the canonical
  // `uppy-image-uploader` trigger: wire the hidden `a.lightbox` anchor,
  // then click it. PhotoSwipe renders its own top-layer overlay, so the
  // workspace modal + Konva stage are untouched underneath.
  // Hand the zoom affordance up to the modal so it can render the
  // "Inspect detail" button inline with the Optional Visual Notes heading
  // (rather than overlaid on the image). We pass the current availability
  // plus the bound trigger; the trigger keeps the Escape-guard + lightbox
  // wiring here, in the component that owns the image + hidden anchor.
  // Fires on mount and whenever `canZoom` flips (image load / swap).
  @action
  reportZoomState() {
    this.args.onZoomStateChange?.(this.canZoom, this.openDetailLightbox);
  }

  @action
  reportZoomTeardown() {
    this.args.onZoomStateChange?.(false, null);
  }

  // Bound to the photograph and to the canvas that covers it once Konva
  // has loaded. It has to be the native `click`: browsers don't send one
  // after a scroll or a pinch. Pressing an existing mark selects it and
  // its tool before `click` arrives, so `canEnlarge` is already false.
  @action
  enlarge() {
    if (this.canEnlarge) {
      // Focus returns here when the large view closes. The canvas can't
      // hold focus, so without this it would land on the whole workspace.
      this._imageElement?.focus({ preventScroll: true });
      this.openDetailLightbox();
    }
  }

  @action
  enlargeOnKey(event) {
    if (this.canEnlarge && (event.key === "Enter" || event.key === " ")) {
      event.preventDefault();
      this.openDetailLightbox();
    }
  }

  @action
  async openDetailLightbox() {
    const anchor = document.querySelector(
      ".npn-critique-image-reference__lightbox-anchor"
    );
    if (!anchor) {
      return;
    }
    this._wireLightboxGuards();
    // NOTE: do NOT pass siteSettings (or any large object) as the 2nd
    // arg — `lightbox()` treats it as `additionalData` and copies every
    // key onto each slide, so `siteSettings.title` ("Discourse") would
    // clobber the caption title. The lib reads siteSettings it needs
    // from its own helperContext.
    await lightbox(anchor.closest(".npn-critique-image-reference__frame"));
    if (this._destroyed) {
      return;
    }
    anchor.click();
  }

  // The workspace DModal listens for Escape in the CAPTURE phase on
  // documentElement; PhotoSwipe's own Escape handler is bubble-phase
  // (and the lib disables PhotoSwipe's built-in escKey), so without
  // help, Escape closes the workspace and leaves the lightbox up.
  // Register a capture-phase handler on `window` (the outermost target
  // → fires first in the capture phase, before any document /
  // documentElement listener): when a PhotoSwipe overlay is open, close
  // IT and stop the event so the modal stays; otherwise let Escape fall
  // through to the modal as normal. Wired once per component; inert when
  // no lightbox is open; removed on teardown.
  _wireLightboxGuards() {
    if (this._lightboxGuardsWired) {
      return;
    }
    this._lightboxGuardsWired = true;
    this._lightboxEscHandler = (event) => {
      if (event.key !== "Escape") {
        return;
      }
      const pswp = document.querySelector(".pswp");
      if (!pswp) {
        return;
      }
      event.preventDefault();
      event.stopImmediatePropagation();
      pswp.querySelector("button.pswp__button--close")?.click();
    };
    window.addEventListener("keydown", this._lightboxEscHandler, true);
  }

  _teardownLightboxGuards() {
    if (!this._lightboxGuardsWired) {
      return;
    }
    if (this._lightboxEscHandler) {
      window.removeEventListener("keydown", this._lightboxEscHandler, true);
      this._lightboxEscHandler = null;
    }
    this._lightboxGuardsWired = false;
  }

  // ---- Konva mount / sync / destroy -------------------------------

  @action
  async mountKonva(containerElement) {
    if (this._konvaInitInFlight || this._konvaStage || this._konvaFailed) {
      return;
    }
    if (!this._imageElement) {
      return;
    }
    this._konvaInitInFlight = true;

    try {
      // Wait for the source image to be fully decoded so we can size
      // the stage to it. Cached images may already be complete.
      if (
        !this._imageElement.complete ||
        this._imageElement.naturalWidth === 0
      ) {
        await new Promise((resolve) => {
          const done = () => {
            this._imageElement.removeEventListener("load", done);
            this._imageElement.removeEventListener("error", done);
            resolve();
          };
          this._imageElement.addEventListener("load", done, { once: true });
          this._imageElement.addEventListener("error", done, { once: true });
        });
      }

      if (this._destroyed) {
        return;
      }

      // Feasibility-prototype probe — see
      // npn-critique-reply-mark-contrast.js. Logs a recommended
      // mark contrast hint ("light-mark" / "dark-mark" / "fallback")
      // for the just-loaded image once per image source, only when
      // the debug site setting is on. NOT user-facing — informs the
      // decision on whether an Auto mark color is worth shipping.
      if (
        this.siteSettings?.npn_critique_reply_debug_enabled &&
        this._imageElement &&
        this._imageElement.src !== this._markContrastProbedFor
      ) {
        this._markContrastProbedFor = this._imageElement.src;
        try {
          logImageContrastProbe(this._imageElement, "reference");
        } catch (_e) {
          // Probe is best-effort and already swallows internal
          // errors; this catch is belt-and-suspenders so a probe
          // bug never blocks the Konva mount path.
        }
      }

      const stage = await createAnnotationStage({
        container: containerElement,
        imageElement: this._imageElement,
        pins: this.pins,
        crop: this.args.crop,
        eyePaths: this.args.eyePaths,
        selectedPinNumber: this.args.selectedNumber,
        cropSelected: this.args.cropSelected,
        selectedEyePathId: this.args.selectedEyePathId,
        visualMode: this.args.visualMode,
        areaShapeMode: this.args.areaShapeMode,
        eyePathInteractionMode: this.args.eyePathInteractionMode,
        eyePathCreating: this.args.eyePathCreating,
        aspectRatio: this.args.cropAspectRatio,
        pinMoveEnabled: this.args.pinMoveEnabled,
        onAddPin: (xPct, yPct) => this.args.onImageClick?.(xPct, yPct),
        onSelectPin: (pin) => this.args.onPinSelect?.(pin),
        onMovePin: (number, xPct, yPct) =>
          this.args.onMovePin?.(number, xPct, yPct),
        onAddCrop: (xPct, yPct, widthPct, heightPct) =>
          this.args.onAddCrop?.(xPct, yPct, widthPct, heightPct),
        onSelectCrop: () => this.args.onSelectCrop?.(),
        onUpdateCrop: (xPct, yPct, widthPct, heightPct) =>
          this.args.onUpdateCrop?.(xPct, yPct, widthPct, heightPct),
        onAddEyePathPoint: (xPct, yPct) =>
          this.args.onAddEyePathPoint?.(xPct, yPct),
        onCommitEyePath: (points) =>
          this.args.onCommitEyePath?.(points),
        onSelectEyePath: (pathId) => this.args.onSelectEyePath?.(pathId),
        onMoveEyePathPoint: (pathId, number, xPct, yPct) =>
          this.args.onMoveEyePathPoint?.(pathId, number, xPct, yPct),
        attentionPulls: this.args.attentionPulls,
        selectedAttentionPullId: this.args.selectedAttentionPullId,
        attentionPullEditEnabled: this.args.attentionPullEditEnabled,
        retracingAttentionPullId: this.args.retracingAttentionPullId,
        onAddAttentionPull: (xPct, yPct, widthPct, heightPct) =>
          this.args.onAddAttentionPull?.(xPct, yPct, widthPct, heightPct),
        onAddAttentionPullPath: (points) =>
          this.args.onAddAttentionPullPath?.(points),
        onRetraceAttentionPullPath: (id, points) =>
          this.args.onRetraceAttentionPullPath?.(id, points),
        onMoveAttentionPullPoint: (id, index, xPct, yPct) =>
          this.args.onMoveAttentionPullPoint?.(id, index, xPct, yPct),
        onSelectAttentionPull: (id) =>
          this.args.onSelectAttentionPull?.(id),
        onUpdateAttentionPull: (id, xPct, yPct, widthPct, heightPct) =>
          this.args.onUpdateAttentionPull?.(
            id,
            xPct,
            yPct,
            widthPct,
            heightPct
          ),
        strongAreas: this.args.strongAreas,
        selectedStrongAreaId: this.args.selectedStrongAreaId,
        strongAreaEditEnabled: this.args.strongAreaEditEnabled,
        retracingStrongAreaId: this.args.retracingStrongAreaId,
        onAddStrongArea: (xPct, yPct, widthPct, heightPct) =>
          this.args.onAddStrongArea?.(xPct, yPct, widthPct, heightPct),
        onAddStrongAreaPath: (points) =>
          this.args.onAddStrongAreaPath?.(points),
        onRetraceStrongAreaPath: (id, points) =>
          this.args.onRetraceStrongAreaPath?.(id, points),
        onMoveStrongAreaPoint: (id, index, xPct, yPct) =>
          this.args.onMoveStrongAreaPoint?.(id, index, xPct, yPct),
        onSelectStrongArea: (id) => this.args.onSelectStrongArea?.(id),
        onUpdateStrongArea: (id, xPct, yPct, widthPct, heightPct) =>
          this.args.onUpdateStrongArea?.(
            id,
            xPct,
            yPct,
            widthPct,
            heightPct
          ),
        directionArrows: this.args.directionArrows,
        selectedDirectionArrowId: this.args.selectedDirectionArrowId,
        onAddDirectionArrow: (x1Pct, y1Pct, x2Pct, y2Pct) =>
          this.args.onAddDirectionArrow?.(x1Pct, y1Pct, x2Pct, y2Pct),
        onSelectDirectionArrow: (id) =>
          this.args.onSelectDirectionArrow?.(id),
        onUpdateDirectionArrow: (id, x1Pct, y1Pct, x2Pct, y2Pct) =>
          this.args.onUpdateDirectionArrow?.(
            id,
            x1Pct,
            y1Pct,
            x2Pct,
            y2Pct
          ),
        relationshipArrows: this.args.relationshipArrows,
        selectedRelationshipArrowId: this.args.selectedRelationshipArrowId,
        onAddRelationshipArrow: (x1Pct, y1Pct, x2Pct, y2Pct) =>
          this.args.onAddRelationshipArrow?.(x1Pct, y1Pct, x2Pct, y2Pct),
        onSelectRelationshipArrow: (id) =>
          this.args.onSelectRelationshipArrow?.(id),
        onUpdateRelationshipArrow: (id, x1Pct, y1Pct, x2Pct, y2Pct) =>
          this.args.onUpdateRelationshipArrow?.(
            id,
            x1Pct,
            y1Pct,
            x2Pct,
            y2Pct
          ),
      });

      if (this._destroyed) {
        // Modal closed mid-load. Tear down the stage we just made so
        // we don't leak a Konva.Stage in memory.
        stage.destroy();
        return;
      }
      this._konvaStage = stage;
    } catch (e) {
      // Most likely paths:
      //   • vendored konva.min.js missing → loadScript 404
      //   • CSP blocking the script tag
      //   • Konva loaded but constructor threw
      // All resolve to: record on the plugin error bus, flag failed,
      // fall back to HTML overlay. The modal's listener picks the
      // entry up so the next "Copy diagnostic" report carries this.
      recordPluginError(
        "konva_stage_init",
        e,
        {
          hasImage: !!this._imageElement,
          imageNaturalWidth: this._imageElement?.naturalWidth ?? null,
          imageNaturalHeight: this._imageElement?.naturalHeight ?? null,
          imageSrc: this.args.imageUrl ?? null,
        },
        "warn"
      );
      this._konvaFailed = true;
    } finally {
      this._konvaInitInFlight = false;
    }
  }

  // didUpdate fires whenever any of the tracked args we list in the
  // template change. We push the new values into the stage so Konva
  // re-renders pins / selection state in lockstep with the modal.
  @action
  syncKonva() {
    if (!this._konvaStage) {
      return;
    }
    this._konvaStage.update({
      pins: this.pins,
      crop: this.args.crop,
      eyePaths: this.args.eyePaths,
      attentionPulls: this.args.attentionPulls,
      strongAreas: this.args.strongAreas,
      directionArrows: this.args.directionArrows,
      relationshipArrows: this.args.relationshipArrows,
      selectedPinNumber: this.args.selectedNumber,
      cropSelected: this.args.cropSelected,
      selectedEyePathId: this.args.selectedEyePathId,
      selectedAttentionPullId: this.args.selectedAttentionPullId,
      selectedStrongAreaId: this.args.selectedStrongAreaId,
      selectedDirectionArrowId: this.args.selectedDirectionArrowId,
      selectedRelationshipArrowId: this.args.selectedRelationshipArrowId,
      visualMode: this.args.visualMode,
      areaShapeMode: this.args.areaShapeMode,
      eyePathInteractionMode: this.args.eyePathInteractionMode,
      eyePathCreating: this.args.eyePathCreating,
      aspectRatio: this.args.cropAspectRatio,
      pinMoveEnabled: this.args.pinMoveEnabled,
      attentionPullEditEnabled: this.args.attentionPullEditEnabled,
      strongAreaEditEnabled: this.args.strongAreaEditEnabled,
      retracingAttentionPullId: this.args.retracingAttentionPullId,
      retracingStrongAreaId: this.args.retracingStrongAreaId,
    });
  }

  @action
  watchArgsForKonvaNeed() {
    // Called by didUpdate on the figure; flips _konvaContainerNeeded
    // to true the first time we see noteModeActive or pins.
    this._maybeFlagKonvaNeeded();
  }

  @action
  teardownKonva() {
    this._destroyed = true;
    this._teardownLightboxGuards();
    if (this._konvaStage) {
      try {
        this._konvaStage.destroy();
      } catch (_e) {
        // Konva already torn down — fine.
      }
      this._konvaStage = null;
    }
  }

  // ---- HTML fallback handlers (unchanged from previous step) -----

  // ---- Note popover -----------------------------------------------

  // Auto-focus the input the moment the popover mounts. The pending
  // pin is the user's most recent intent — moving focus there lets
  // them type a note immediately or hit Escape to skip.
  @action
  focusNoteInput(element) {
    // Defer one frame so the element has its initial layout before
    // we steal focus. This avoids the rare case where focus lands
    // before the popover has been positioned and the browser
    // scrolls to a phantom location.
    requestAnimationFrame(() => {
      try {
        element.focus({ preventScroll: true });
        // Select all so re-opening the popover with stale text
        // (shouldn't happen with our state reset, but cheap defense)
        // would be one keystroke away from being replaced.
        element.select?.();
      } catch (_e) {
        // Ignore — DOM may have been replaced or the element may
        // already be focused. Either way the popover still works.
      }
    });
  }

  // Anchored positioning. We measure the figure frame and the
  // popover, place it near the anchor's pixel coords, then flip to
  // the opposite side when it would overflow.
  //
  // The anchor object is shape-flexible — pins pass `{xPct, yPct}`,
  // the attention-pull and eye-path popovers pass `{anchorXPct,
  // anchorYPct}`. We accept either.
  @action
  positionNotePopover(element, [anchor]) {
    if (!anchor || !this._imageElement) {
      return;
    }
    const xPct = anchor.xPct ?? anchor.anchorXPct;
    const yPct = anchor.yPct ?? anchor.anchorYPct;
    if (xPct == null || yPct == null) {
      return;
    }
    const frame = element.parentElement;
    if (!frame) {
      return;
    }
    const fw = frame.clientWidth;
    const fh = frame.clientHeight;
    if (fw === 0 || fh === 0) {
      return;
    }
    const pinX = (xPct / 100) * fw;
    const pinY = (yPct / 100) * fh;

    // Allow the popover to measure itself before flipping. width/
    // height are clientWidth/Height which include padding but not
    // border (border is 1px here — close enough for flipping).
    const pw = element.offsetWidth;
    const ph = element.offsetHeight;
    const gap = 16;

    let left = pinX + gap;
    let top = pinY + gap;
    if (left + pw > fw) {
      left = pinX - pw - gap;
    }
    if (top + ph > fh) {
      top = pinY - ph - gap;
    }
    left = Math.max(4, Math.min(fw - pw - 4, left));
    top = Math.max(4, Math.min(fh - ph - 4, top));

    element.style.left = `${left}px`;
    element.style.top = `${top}px`;
  }

  // Each popover's Save button is disabled until the critic has
  // typed a non-empty description. Mirrors the modal-side gates
  // (pendingXPopoverCanConfirm getters); we invert here because
  // the template uses `disabled={{...}}`. Enter-key handlers below
  // short-circuit on the same condition so an empty Enter is a
  // no-op rather than a silent confirm.
  get pinSaveDisabled() {
    return !this.args.pendingPinNoteCanConfirm;
  }
  get attentionPullSaveDisabled() {
    return !this.args.pendingAttentionPullPopoverCanConfirm;
  }
  get strongAreaSaveDisabled() {
    return !this.args.pendingStrongAreaPopoverCanConfirm;
  }
  get eyePathSaveDisabled() {
    return !this.args.pendingEyePathPopoverCanConfirm;
  }
  get directionArrowSaveDisabled() {
    return !this.args.pendingDirectionArrowPopoverCanConfirm;
  }
  get relationshipArrowSaveDisabled() {
    return !this.args.pendingRelationshipArrowPopoverCanConfirm;
  }
  get cropSaveDisabled() {
    return !this.args.pendingCropPopoverCanConfirm;
  }

  @action
  handleNoteKeydown(event) {
    if (event.key === "Enter") {
      event.preventDefault();
      if (this.args.pendingPinNoteCanConfirm) {
        this.args.onConfirmPendingNote?.();
      }
    } else if (event.key === "Escape") {
      event.preventDefault();
      this.args.onCancelPendingNote?.();
    }
  }

  @action
  handleAttentionPullPopoverKeydown(event) {
    if (event.key === "Enter") {
      event.preventDefault();
      if (this.args.pendingAttentionPullPopoverCanConfirm) {
        this.args.onConfirmPendingAttentionPullPopover?.();
      }
    } else if (event.key === "Escape") {
      event.preventDefault();
      this.args.onCancelPendingAttentionPullPopover?.();
    }
  }

  @action
  handleStrongAreaPopoverKeydown(event) {
    if (event.key === "Enter") {
      event.preventDefault();
      if (this.args.pendingStrongAreaPopoverCanConfirm) {
        this.args.onConfirmPendingStrongAreaPopover?.();
      }
    } else if (event.key === "Escape") {
      event.preventDefault();
      this.args.onCancelPendingStrongAreaPopover?.();
    }
  }

  @action
  handleEyePathPopoverKeydown(event) {
    if (event.key === "Enter") {
      event.preventDefault();
      if (this.args.pendingEyePathPopoverCanConfirm) {
        this.args.onConfirmPendingEyePathPopover?.();
      }
    } else if (event.key === "Escape") {
      event.preventDefault();
      this.args.onCancelPendingEyePathPopover?.();
    }
  }

  @action
  handleCropPopoverKeydown(event) {
    if (event.key === "Enter") {
      event.preventDefault();
      if (this.args.pendingCropPopoverCanConfirm) {
        this.args.onConfirmPendingCropPopover?.();
      }
    } else if (event.key === "Escape") {
      event.preventDefault();
      this.args.onCancelPendingCropPopover?.();
    }
  }

  @action
  handleDirectionArrowPopoverKeydown(event) {
    if (event.key === "Enter") {
      event.preventDefault();
      if (this.args.pendingDirectionArrowPopoverCanConfirm) {
        this.args.onConfirmPendingDirectionArrowPopover?.();
      }
    } else if (event.key === "Escape") {
      event.preventDefault();
      this.args.onCancelPendingDirectionArrowPopover?.();
    }
  }

  @action
  handleRelationshipArrowPopoverKeydown(event) {
    if (event.key === "Enter") {
      event.preventDefault();
      if (this.args.pendingRelationshipArrowPopoverCanConfirm) {
        this.args.onConfirmPendingRelationshipArrowPopover?.();
      }
    } else if (event.key === "Escape") {
      event.preventDefault();
      this.args.onCancelPendingRelationshipArrowPopover?.();
    }
  }

  @action
  handleOverlayClick(event) {
    // HTML fallback only supports the numbered-notes mode — crop is
    // Konva-only. The toolbar already hides the Crop tool when Konva
    // failed; this guard is belt-and-braces.
    if (this.args.visualMode !== "numbered_notes" || !this.args.onImageClick) {
      return;
    }
    const rect = event.currentTarget.getBoundingClientRect();
    if (rect.width === 0 || rect.height === 0) {
      return;
    }
    const xPct = clamp(
      ((event.clientX - rect.left) / rect.width) * 100,
      0,
      100
    );
    const yPct = clamp(
      ((event.clientY - rect.top) / rect.height) * 100,
      0,
      100
    );
    this.args.onImageClick(xPct, yPct);
  }

  @action
  handlePinClick(pin, event) {
    event.stopPropagation();
    this.args.onPinSelect?.(pin);
  }

  <template>
    {{#if @imageUrl}}
      <figure
        class="npn-critique-image-reference
          {{if @visualMode 'is-visual-mode'}}
          {{if (eq @visualMode 'numbered_notes') 'is-note-mode'}}
          {{if (eq @visualMode 'crop_suggestion') 'is-crop-mode'}}
          {{if (eq @visualMode 'eye_path') 'is-eye-path-mode'}}
          {{if (eq @visualMode 'attention_pull') 'is-attention-pull-mode'}}
          {{if (eq @visualMode 'strong_area') 'is-strong-area-mode'}}
          {{if (eq @visualMode 'direction_arrow') 'is-direction-arrow-mode'}}
          {{if (eq @visualMode 'relationship_arrow') 'is-relationship-arrow-mode'}}
          {{if this._konvaStage 'is-konva-active'}}
          {{if this.canEnlarge 'is-enlargeable'}}"
        data-markup-slot="image"
        {{didUpdate
          this.watchArgsForKonvaNeed
          @visualMode
          this.pins.length
          @crop
          @eyePaths
          @attentionPulls
          @strongAreas
          @directionArrows
          @relationshipArrows
        }}
        {{willDestroy this.teardownKonva}}
        {{didInsert this.reportZoomState}}
        {{didUpdate this.reportZoomState this.canZoom}}
        {{willDestroy this.reportZoomTeardown}}
      >
        <div class="npn-critique-image-reference__frame">
          <img
            class="npn-critique-image-reference__img"
            src={{@imageUrl}}
            alt={{this.altText}}
            loading="lazy"
            decoding="async"
            role={{if this.canEnlarge "button"}}
            tabindex={{if this.canEnlarge "0"}}
            aria-label={{if this.canEnlarge this.enlargeLabel}}
            {{didInsert this.registerImage}}
            {{on "load" this.handleImageLoad}}
            {{on "click" this.enlarge}}
            {{on "keydown" this.enlargeOnKey}}
          />

          {{! Hidden anchor PhotoSwipe reads (href = full-res source,
              dims drive zoom-to-100%). Triggered programmatically by
              `openDetailLightbox`; visually hidden via CSS. No `title`
              on purpose: a title makes the shared lightbox render a
              caption AND reserve 75px of bottom padding for it
              (paddingFn). Without one there's no caption and the image
              expands into that space (symmetric ~20px padding). }}
          <a
            class="lightbox npn-critique-image-reference__lightbox-anchor"
            href={{@imageUrl}}
            data-large-src={{@imageUrl}}
            data-target-width={{this._naturalWidth}}
            data-target-height={{this._naturalHeight}}
            rel="nofollow ugc noopener"
            aria-hidden="true"
            tabindex="-1"
          >
            <div class="meta">
              <span class="informations">
                {{this._naturalWidth}}x{{this._naturalHeight}}
              </span>
            </div>
          </a>

          {{#if this._showKonvaContainer}}
            <div
              class="npn-critique-image-reference__konva-container"
              data-markup-slot="overlay"
              {{on "click" this.enlarge}}
              {{didInsert this.mountKonva}}
              {{didUpdate
                this.syncKonva
                this.pins
                @selectedNumber
                @visualMode
                @areaShapeMode
                @eyePathInteractionMode
                @eyePathCreating
                @crop
                @cropSelected
                @cropAspectRatio
                @pinMoveEnabled
                @eyePaths
                @selectedEyePathId
                @attentionPulls
                @selectedAttentionPullId
                @attentionPullEditEnabled
                @retracingAttentionPullId
                @strongAreas
                @selectedStrongAreaId
                @strongAreaEditEnabled
                @retracingStrongAreaId
                @directionArrows
                @selectedDirectionArrowId
                @relationshipArrows
                @selectedRelationshipArrowId
              }}
            ></div>
          {{/if}}

          {{#if this._showHtmlOverlay}}
            <div
              class="npn-critique-image-reference__overlay"
              data-markup-slot="overlay"
              aria-hidden={{unless @visualMode "true"}}
              {{on "click" this.handleOverlayClick}}
            >
              {{#each this.pins as |pin|}}
                <button
                  type="button"
                  class="npn-critique-pin
                    {{if (eq pin.number @selectedNumber) 'is-selected'}}"
                  aria-label={{i18n
                    "npn_critique_reply.visual_notes.pin_label"
                    number=pin.number
                  }}
                  aria-pressed={{if
                    (eq pin.number @selectedNumber)
                    "true"
                    "false"
                  }}
                  {{positionPin pin.xPct pin.yPct}}
                  {{on "click" (fn this.handlePinClick pin)}}
                >{{pin.number}}</button>
              {{/each}}
            </div>
          {{/if}}

          {{#if @pendingPin}}
            <div
              class="npn-critique-image-reference__note-popover"
              role="dialog"
              aria-label={{i18n
                "npn_critique_reply.visual_notes.note_popover_dialog_label"
                number=@pendingPin.number
              }}
              {{didInsert this.positionNotePopover @pendingPin}}
              {{didUpdate this.positionNotePopover @pendingPin}}
            >
              <div
                class="npn-critique-image-reference__note-popover-title"
              >{{i18n
                  "npn_critique_reply.visual_notes.note_popover_title"
                  number=@pendingPin.number
                }}</div>
              <input
                type="text"
                class="npn-critique-image-reference__note-popover-input"
                placeholder={{i18n
                  "npn_critique_reply.visual_notes.note_popover_placeholder"
                }}
                value={{@pendingPinNoteText}}
                autocomplete="off"
                {{on "input" @onPendingNoteInput}}
                {{on "keydown" this.handleNoteKeydown}}
                {{didInsert this.focusNoteInput}}
              />
              <div
                class="npn-critique-image-reference__note-popover-actions"
              >
                <button
                  type="button"
                  class="btn btn-primary btn-small
                    npn-critique-image-reference__note-popover-add"
                  disabled={{this.pinSaveDisabled}}
                  {{on "click" @onConfirmPendingNote}}
                >{{i18n
                    "npn_critique_reply.visual_notes.popover_save"
                  }}</button>
                <button
                  type="button"
                  class="btn btn-default btn-small
                    npn-critique-image-reference__note-popover-redraw"
                  {{on "click" @onRedrawPendingNote}}
                >{{i18n
                    "npn_critique_reply.visual_notes.popover_redraw"
                  }}</button>
                <button
                  type="button"
                  class="btn btn-flat btn-small
                    npn-critique-image-reference__note-popover-cancel"
                  {{on "click" @onCancelPendingNote}}
                >{{i18n
                    "npn_critique_reply.visual_notes.popover_cancel"
                  }}</button>
              </div>
            </div>
          {{/if}}

          {{#if @pendingAttentionPullPopover}}
            <div
              class="npn-critique-image-reference__note-popover"
              role="dialog"
              aria-label={{i18n
                "npn_critique_reply.visual_notes.area_note_popover_dialog_label"
              }}
              {{didInsert
                this.positionNotePopover
                @pendingAttentionPullPopover
              }}
              {{didUpdate
                this.positionNotePopover
                @pendingAttentionPullPopover
              }}
            >
              <div
                class="npn-critique-image-reference__note-popover-title"
              >{{i18n
                  "npn_critique_reply.visual_notes.area_note_popover_title"
                }}</div>
              <input
                type="text"
                class="npn-critique-image-reference__note-popover-input"
                placeholder={{if
                  @artisticFocus
                  (i18n
                    "npn_critique_reply.visual_notes.artistic_attention_popover_placeholder"
                  )
                  (i18n
                    "npn_critique_reply.visual_notes.area_note_popover_placeholder"
                  )
                }}
                value={{@pendingAttentionPullPopoverText}}
                autocomplete="off"
                {{on "input" @onPendingAttentionPullPopoverInput}}
                {{on "keydown" this.handleAttentionPullPopoverKeydown}}
                {{didInsert this.focusNoteInput}}
              />
              <div
                class="npn-critique-image-reference__note-popover-actions"
              >
                <button
                  type="button"
                  class="btn btn-primary btn-small
                    npn-critique-image-reference__note-popover-add"
                  disabled={{this.attentionPullSaveDisabled}}
                  {{on "click" @onConfirmPendingAttentionPullPopover}}
                >{{i18n
                    "npn_critique_reply.visual_notes.popover_save"
                  }}</button>
                <button
                  type="button"
                  class="btn btn-default btn-small
                    npn-critique-image-reference__note-popover-redraw"
                  {{on "click" @onRedrawPendingAttentionPullPopover}}
                >{{i18n
                    "npn_critique_reply.visual_notes.popover_redraw"
                  }}</button>
                <button
                  type="button"
                  class="btn btn-flat btn-small
                    npn-critique-image-reference__note-popover-cancel"
                  {{on "click" @onCancelPendingAttentionPullPopover}}
                >{{i18n
                    "npn_critique_reply.visual_notes.popover_cancel"
                  }}</button>
              </div>
            </div>
          {{/if}}

          {{#if @pendingStrongAreaPopover}}
            <div
              class="npn-critique-image-reference__note-popover"
              role="dialog"
              aria-label={{i18n
                "npn_critique_reply.visual_notes.strong_area_popover_dialog_label"
              }}
              {{didInsert
                this.positionNotePopover
                @pendingStrongAreaPopover
              }}
              {{didUpdate
                this.positionNotePopover
                @pendingStrongAreaPopover
              }}
            >
              <div
                class="npn-critique-image-reference__note-popover-title"
              >{{i18n
                  "npn_critique_reply.visual_notes.strong_area_popover_title"
                }}</div>
              <input
                type="text"
                class="npn-critique-image-reference__note-popover-input"
                placeholder={{i18n
                  "npn_critique_reply.visual_notes.strong_area_popover_placeholder"
                }}
                value={{@pendingStrongAreaPopoverText}}
                autocomplete="off"
                {{on "input" @onPendingStrongAreaPopoverInput}}
                {{on "keydown" this.handleStrongAreaPopoverKeydown}}
                {{didInsert this.focusNoteInput}}
              />
              <div
                class="npn-critique-image-reference__note-popover-actions"
              >
                <button
                  type="button"
                  class="btn btn-primary btn-small
                    npn-critique-image-reference__note-popover-add"
                  disabled={{this.strongAreaSaveDisabled}}
                  {{on "click" @onConfirmPendingStrongAreaPopover}}
                >{{i18n
                    "npn_critique_reply.visual_notes.popover_save"
                  }}</button>
                <button
                  type="button"
                  class="btn btn-default btn-small
                    npn-critique-image-reference__note-popover-redraw"
                  {{on "click" @onRedrawPendingStrongAreaPopover}}
                >{{i18n
                    "npn_critique_reply.visual_notes.popover_redraw"
                  }}</button>
                <button
                  type="button"
                  class="btn btn-flat btn-small
                    npn-critique-image-reference__note-popover-cancel"
                  {{on "click" @onCancelPendingStrongAreaPopover}}
                >{{i18n
                    "npn_critique_reply.visual_notes.popover_cancel"
                  }}</button>
              </div>
            </div>
          {{/if}}

          {{#if @pendingEyePathPopover}}
            <div
              class="npn-critique-image-reference__note-popover"
              role="dialog"
              aria-label={{i18n
                "npn_critique_reply.visual_notes.eye_path_popover_dialog_label"
              }}
              {{didInsert
                this.positionNotePopover
                @pendingEyePathPopover
              }}
              {{didUpdate
                this.positionNotePopover
                @pendingEyePathPopover
              }}
            >
              <div
                class="npn-critique-image-reference__note-popover-title"
              >{{i18n
                  "npn_critique_reply.visual_notes.eye_path_popover_title"
                }}</div>
              <input
                type="text"
                class="npn-critique-image-reference__note-popover-input"
                placeholder={{i18n
                  "npn_critique_reply.visual_notes.eye_path_popover_placeholder"
                }}
                value={{@pendingEyePathPopoverText}}
                autocomplete="off"
                {{on "input" @onPendingEyePathPopoverInput}}
                {{on "keydown" this.handleEyePathPopoverKeydown}}
                {{didInsert this.focusNoteInput}}
              />
              <div
                class="npn-critique-image-reference__note-popover-actions"
              >
                <button
                  type="button"
                  class="btn btn-primary btn-small
                    npn-critique-image-reference__note-popover-add"
                  disabled={{this.eyePathSaveDisabled}}
                  {{on "click" @onConfirmPendingEyePathPopover}}
                >{{i18n
                    "npn_critique_reply.visual_notes.popover_save"
                  }}</button>
                <button
                  type="button"
                  class="btn btn-default btn-small
                    npn-critique-image-reference__note-popover-skip"
                  {{on "click" @onSkipPendingEyePathPopover}}
                >{{i18n
                    "npn_critique_reply.visual_notes.popover_skip"
                  }}</button>
                <button
                  type="button"
                  class="btn btn-default btn-small
                    npn-critique-image-reference__note-popover-redraw"
                  {{on "click" @onRedrawPendingEyePathPopover}}
                >{{i18n
                    "npn_critique_reply.visual_notes.popover_redraw"
                  }}</button>
                <button
                  type="button"
                  class="btn btn-flat btn-small
                    npn-critique-image-reference__note-popover-cancel"
                  {{on "click" @onCancelPendingEyePathPopover}}
                >{{i18n
                    "npn_critique_reply.visual_notes.popover_cancel"
                  }}</button>
              </div>
            </div>
          {{/if}}

          {{#if @pendingCropPopover}}
            <div
              class="npn-critique-image-reference__note-popover"
              role="dialog"
              aria-label={{i18n
                "npn_critique_reply.visual_notes.crop_popover_dialog_label"
              }}
              {{didInsert
                this.positionNotePopover
                @pendingCropPopover
              }}
              {{didUpdate
                this.positionNotePopover
                @pendingCropPopover
              }}
            >
              <div
                class="npn-critique-image-reference__note-popover-title"
              >{{i18n
                  "npn_critique_reply.visual_notes.crop_popover_title"
                }}</div>
              <input
                type="text"
                class="npn-critique-image-reference__note-popover-input"
                placeholder={{if
                  @artisticFocus
                  (i18n
                    "npn_critique_reply.visual_notes.artistic_crop_popover_placeholder"
                  )
                  (i18n "npn_critique_reply.visual_notes.crop_popover_placeholder")
                }}
                value={{@pendingCropPopoverText}}
                autocomplete="off"
                {{on "input" @onPendingCropPopoverInput}}
                {{on "keydown" this.handleCropPopoverKeydown}}
                {{didInsert this.focusNoteInput}}
              />
              <div
                class="npn-critique-image-reference__note-popover-actions"
              >
                <button
                  type="button"
                  class="btn btn-primary btn-small
                    npn-critique-image-reference__note-popover-add"
                  disabled={{this.cropSaveDisabled}}
                  {{on "click" @onConfirmPendingCropPopover}}
                >{{i18n
                    "npn_critique_reply.visual_notes.popover_save"
                  }}</button>
                <button
                  type="button"
                  class="btn btn-default btn-small
                    npn-critique-image-reference__note-popover-redraw"
                  {{on "click" @onRedrawPendingCropPopover}}
                >{{i18n
                    "npn_critique_reply.visual_notes.popover_redraw"
                  }}</button>
                <button
                  type="button"
                  class="btn btn-flat btn-small
                    npn-critique-image-reference__note-popover-cancel"
                  {{on "click" @onCancelPendingCropPopover}}
                >{{i18n
                    "npn_critique_reply.visual_notes.popover_cancel"
                  }}</button>
              </div>
            </div>
          {{/if}}

          {{#if @pendingDirectionArrowPopover}}
            <div
              class="npn-critique-image-reference__note-popover"
              role="dialog"
              aria-label={{i18n
                "npn_critique_reply.visual_notes.direction_arrow_popover_dialog_label"
              }}
              {{didInsert
                this.positionNotePopover
                @pendingDirectionArrowPopover
              }}
              {{didUpdate
                this.positionNotePopover
                @pendingDirectionArrowPopover
              }}
            >
              <div
                class="npn-critique-image-reference__note-popover-title"
              >{{i18n
                  "npn_critique_reply.visual_notes.direction_arrow_popover_title"
                }}</div>
              <input
                type="text"
                class="npn-critique-image-reference__note-popover-input"
                placeholder={{i18n
                  "npn_critique_reply.visual_notes.direction_arrow_popover_placeholder"
                }}
                value={{@pendingDirectionArrowPopoverText}}
                autocomplete="off"
                {{on "input" @onPendingDirectionArrowPopoverInput}}
                {{on "keydown" this.handleDirectionArrowPopoverKeydown}}
                {{didInsert this.focusNoteInput}}
              />
              <div
                class="npn-critique-image-reference__note-popover-actions"
              >
                <button
                  type="button"
                  class="btn btn-primary btn-small
                    npn-critique-image-reference__note-popover-add"
                  disabled={{this.directionArrowSaveDisabled}}
                  {{on "click" @onConfirmPendingDirectionArrowPopover}}
                >{{i18n
                    "npn_critique_reply.visual_notes.popover_save"
                  }}</button>
                <button
                  type="button"
                  class="btn btn-default btn-small
                    npn-critique-image-reference__note-popover-skip"
                  {{on "click" @onSkipPendingDirectionArrowPopover}}
                >{{i18n
                    "npn_critique_reply.visual_notes.popover_skip"
                  }}</button>
                <button
                  type="button"
                  class="btn btn-flat btn-small
                    npn-critique-image-reference__note-popover-cancel"
                  {{on "click" @onCancelPendingDirectionArrowPopover}}
                >{{i18n
                    "npn_critique_reply.visual_notes.popover_cancel"
                  }}</button>
              </div>
            </div>
          {{/if}}

          {{#if @pendingRelationshipArrowPopover}}
            <div
              class="npn-critique-image-reference__note-popover"
              role="dialog"
              aria-label={{i18n
                "npn_critique_reply.visual_notes.relationship_arrow_popover_dialog_label"
              }}
              {{didInsert
                this.positionNotePopover
                @pendingRelationshipArrowPopover
              }}
              {{didUpdate
                this.positionNotePopover
                @pendingRelationshipArrowPopover
              }}
            >
              <div
                class="npn-critique-image-reference__note-popover-title"
              >{{i18n
                  "npn_critique_reply.visual_notes.relationship_arrow_popover_title"
                }}</div>
              <input
                type="text"
                class="npn-critique-image-reference__note-popover-input"
                placeholder={{i18n
                  "npn_critique_reply.visual_notes.relationship_arrow_popover_placeholder"
                }}
                value={{@pendingRelationshipArrowPopoverText}}
                autocomplete="off"
                {{on "input" @onPendingRelationshipArrowPopoverInput}}
                {{on "keydown" this.handleRelationshipArrowPopoverKeydown}}
                {{didInsert this.focusNoteInput}}
              />
              <div
                class="npn-critique-image-reference__note-popover-actions"
              >
                <button
                  type="button"
                  class="btn btn-primary btn-small
                    npn-critique-image-reference__note-popover-add"
                  disabled={{this.relationshipArrowSaveDisabled}}
                  {{on "click" @onConfirmPendingRelationshipArrowPopover}}
                >{{i18n
                    "npn_critique_reply.visual_notes.popover_save"
                  }}</button>
                <button
                  type="button"
                  class="btn btn-default btn-small
                    npn-critique-image-reference__note-popover-skip"
                  {{on "click" @onSkipPendingRelationshipArrowPopover}}
                >{{i18n
                    "npn_critique_reply.visual_notes.popover_skip"
                  }}</button>
                <button
                  type="button"
                  class="btn btn-flat btn-small
                    npn-critique-image-reference__note-popover-cancel"
                  {{on "click" @onCancelPendingRelationshipArrowPopover}}
                >{{i18n
                    "npn_critique_reply.visual_notes.popover_cancel"
                  }}</button>
              </div>
            </div>
          {{/if}}
        </div>

        {{! All per-tool hints (crop included) live in the modal's
            secondary toolbar under Optional Visual Notes, right where the
            tool was activated. No below-image hint here — it pushed the
            tool row down and hid it, and duplicated the toolbar hint. }}
      </figure>
    {{/if}}
  </template>
}

function clamp(value, min, max) {
  return Math.max(min, Math.min(max, value));
}
