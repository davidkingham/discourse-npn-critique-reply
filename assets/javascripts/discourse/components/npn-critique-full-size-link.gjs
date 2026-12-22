import Component from "@glimmer/component";
import { action } from "@ember/object";
import didInsert from "@ember/render-modifiers/modifiers/did-insert";
import lightbox from "discourse/lib/lightbox";

// A second tap this soon after a tap in the full-size view was meant for it.
const DOUBLE_TAP_MS = 500;

// Opens an image of the Critique Workspace in Discourse's PhotoSwipe
// lightbox (fullscreen + scroll/pinch zoom to 100% + pan) so the critic can
// inspect detail / sharpness. PhotoSwipe renders its own top-layer overlay,
// so the workspace underneath is untouched.
//
// Mirrors the canonical `uppy-image-uploader` trigger: a hidden
// `a.lightbox` anchor that is wired once and then clicked by script. Render
// it beside the image, in an element of its own; `@onReady` receives the
// function that opens the view.
export default class NpnCritiqueFullSizeLink extends Component {
  _anchor = null;
  _escapeHandler = null;
  _lastTapInView = -Infinity;

  // The view's X sits right above the workspace's own X, and the view drops
  // behind the workspace as it starts to close. So the second tap of a
  // double tap would land on the workspace's X. (`detail` is 0 for a click
  // made with the keyboard or by script.)
  _onClick = (event) => {
    if (event.target.closest?.(".pswp")) {
      this._lastTapInView = event.timeStamp;
    } else if (
      event.detail > 0 &&
      event.timeStamp - this._lastTapInView < DOUBLE_TAP_MS
    ) {
      event.preventDefault();
      event.stopImmediatePropagation();
    }
  };

  willDestroy() {
    super.willDestroy(...arguments);
    if (this._escapeHandler) {
      window.removeEventListener("keydown", this._escapeHandler, true);
      this._escapeHandler = null;
      window.removeEventListener("click", this._onClick, true);
    }
  }

  @action
  register(element) {
    this._anchor = element;
    this.args.onReady(this.open);
  }

  @action
  async open() {
    this._wireEscape();
    // NOTE: do NOT pass siteSettings (or any large object) as the 2nd
    // arg — `lightbox()` treats it as `additionalData` and copies every
    // key onto each slide, so `siteSettings.title` ("Discourse") would
    // clobber the caption title. The lib reads siteSettings it needs
    // from its own helperContext.
    await lightbox(this._anchor.parentElement);
    if (this.isDestroying) {
      return;
    }
    this._anchor.click();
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
  _wireEscape() {
    if (this._escapeHandler) {
      return;
    }
    this._escapeHandler = (event) => {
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
    window.addEventListener("keydown", this._escapeHandler, true);
    window.addEventListener("click", this._onClick, true);
  }

  // href = full-res source, dims drive zoom-to-100%. Visually hidden via
  // CSS. No `title` on purpose: a title makes the shared lightbox render a
  // caption AND reserve 75px of bottom padding for it (paddingFn). Without
  // one there's no caption and the image expands into that space
  // (symmetric ~20px padding).
  <template>
    <a
      aria-hidden="true"
      class="lightbox npn-critique-full-size-link"
      data-large-src={{@imageUrl}}
      data-target-height={{@height}}
      data-target-width={{@width}}
      href={{@imageUrl}}
      rel="nofollow ugc noopener"
      tabindex="-1"
      {{didInsert this.register}}
    >
      <div class="meta">
        <span class="informations">
          {{@width}}x{{@height}}
        </span>
      </div>
    </a>
  </template>
}
