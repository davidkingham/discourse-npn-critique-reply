import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { fn } from "@ember/helper";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import didInsert from "@ember/render-modifiers/modifiers/did-insert";
import { service } from "@ember/service";
import { trustHTML } from "@ember/template";
import KeyValueStore from "discourse/lib/key-value-store";
import lightbox from "discourse/lib/lightbox";
import { i18n } from "discourse-i18n";
import {
  isCritiqueTopic,
  isPhotographHidden,
} from "../lib/npn-critique-reply-eligibility.js";

const store = new KeyValueStore("npn-critique-reply_");
const OPEN_KEY = "composer-image-open";
const HEIGHT_KEY = "composer-image-height";

const DEFAULT_HEIGHT = 280;
const MIN_HEIGHT = 80;
// Room the composer needs besides the image and whatever else shares
// the top of the composer with it: title bar, a usable writing area,
// toolbar and buttons. The "whatever else" (the request strip, the
// submissions plugin's project strip) is measured, since it varies.
const COMPOSER_BASE = 260;
// Used until that measurement exists. Same as the stylesheet's fallback.
const DEFAULT_RESERVE = 320;

// App event another plugin fires to show one image here, opening the
// panel if it is closed: `{ topicId, number }`, where `number` is the
// project image number ("4", "A1"). The submissions plugin's composer
// thumbnail strip is the caller.
export const SHOW_COMPOSER_IMAGE_EVENT =
  "npn-critique-reply:show-composer-image";

export function projectViewKey(number) {
  return `p:${String(number).toUpperCase()}`;
}

// Collapsed unless the member has opened it before (per browser).
export function composerImageOpen() {
  return store.get(OPEN_KEY) === "1";
}

export function setComposerImageOpen(open) {
  store.set({ key: OPEN_KEY, value: open ? "1" : "0" });
}

// The images a reply's writer can look at, as `[{ key, label, url }]`:
// every version of the primary image (original, revisions) followed by
// the submission's other images. Empty when there is nothing to show.
//
// On a project critique the views are the project's images, labelled by
// number ("4", "A1"). The submissions plugin's thumbnail strip, pinned to
// the same composer, opens them here too (see SHOW_COMPOSER_IMAGE_EVENT).
export function composerImageViews(topic, siteSettings) {
  if (
    !topic ||
    !siteSettings?.npn_critique_reply_composer_image_panel ||
    isPhotographHidden(topic) ||
    !isCritiqueTopic({ topic, siteSettings })
  ) {
    return [];
  }
  const metadata =
    topic.get?.("npn_critique_reply") ?? topic.npn_critique_reply ?? null;
  const project =
    topic.get?.("npn_project_images") ?? topic.npn_project_images ?? null;
  if (project?.originals?.length) {
    return [...project.originals, ...(project.alternates ?? [])]
      .filter((image) => image?.url)
      .map((image) => ({
        key: projectViewKey(image.number),
        url: image.url,
        label: String(image.number),
      }));
  }
  // A project with no image data to show (older, text-only submissions).
  if (metadata?.submission_type === "project_critique") {
    return [];
  }

  const versions = (metadata?.image_versions?.versions ?? []).filter(
    (version) => version?.url
  );
  const images = (metadata?.submission_images ?? []).filter(
    (image) => image?.url
  );
  const multiImage = images.length >= 2;
  const imageLabel = (n) =>
    i18n("npn_critique_reply.composer_image.image_n", { n });

  const views = versions.map((version) => ({
    key: `v:${version.key}`,
    url: version.url,
    label: !multiImage
      ? version.label
      : versions.length > 1
        ? `${imageLabel(1)} · ${version.label}`
        : imageLabel(1),
  }));
  // No version chain recorded: the first submission image is the primary.
  if (views.length === 0 && images.length > 0) {
    views.push({ key: "i:0", url: images[0].url, label: imageLabel(1) });
  }
  images.slice(1).forEach((image, i) => {
    views.push({
      key: `i:${image.index ?? i + 1}`,
      url: image.url,
      label: imageLabel(i + 2),
    });
  });
  // Critique topics without submission metadata (category allow-list).
  if (views.length === 0 && topic.image_url) {
    views.push({ key: "topic", url: topic.image_url, label: "" });
  }
  return views;
}

function defaultViewKey(topic) {
  const metadata =
    topic?.get?.("npn_critique_reply") ?? topic?.npn_critique_reply ?? null;
  const key = metadata?.image_versions?.default_key;
  return key ? `v:${key}` : null;
}

// The photograph, inside the native reply composer.
//
// Being able to glance at the image while writing is one of the most
// useful things about the Critique Workspace; this brings that to a plain
// reply. The request strip (npn-composer-request-hint.gjs) owns the
// Show/Hide button and renders this panel while it is open.
//
//   - The image sits above the writing area. Drag the bar under it to
//     trade image height against writing height; the composer's own top
//     edge still sizes the whole thing.
//   - Pills switch between versions (original, revisions) and the other
//     images of a multi-image submission, or a project's images. The
//     strip owns which one is selected (`@selectedKey` / `@onSelect`), so
//     a request from outside the panel can pick one too.
//   - Clicking the image opens core's lightbox.
//
// The stylesheet caps the image so it can never squeeze the writing area
// out (see `.npn-composer-image`). Because core's default reply composer
// is short, opening the panel grows the composer to make room, and gives
// that height back on close unless the member has resized it since.
export default class NpnComposerImagePanel extends Component {
  @service composer;
  @service appEvents;

  @tracked height = this._storedHeight();
  @tracked reserve = DEFAULT_RESERVE;

  _observer = null;
  _grownTo = null;
  _heightBeforeGrow = null;
  _drag = null;

  willDestroy() {
    super.willDestroy(...arguments);
    this._observer?.disconnect();
    this._giveBackComposerHeight();
  }

  get views() {
    return this.args.views ?? [];
  }

  get selected() {
    const views = this.views;
    const wanted = this.args.selectedKey ?? defaultViewKey(this.args.topic);
    return views.find((view) => view.key === wanted) ?? views[0] ?? null;
  }

  // One-element list keyed on the URL, so the lightbox anchor is rebuilt
  // (and core's lightbox re-bound) whenever the image changes.
  get selectedList() {
    return this.selected ? [this.selected] : [];
  }

  get hasChoices() {
    return this.views.length > 1;
  }

  // `--npn-composer-image-reserve` feeds the stylesheet's max-height: how
  // much of the composer everything but the image needs.
  get style() {
    return trustHTML(
      `height: ${Math.round(this.height)}px; ` +
        `--npn-composer-image-reserve: ${Math.round(this.reserve)}px;`
    );
  }

  @action
  select(view) {
    this.args.onSelect?.(view.key);
  }

  @action
  bindLightbox(element) {
    lightbox(element);
  }

  // Core's default reply composer (255px) has no room for an image, so
  // make room once when the panel opens.
  @action
  makeRoom(panel) {
    // Keep the reserve current as the neighbours change (the project
    // strip collapsing, the request loading).
    const fields = panel.closest(".composer-fields");
    if (fields && window.ResizeObserver) {
      this._observer = new ResizeObserver(() =>
        this._measureReserve(panel, fields)
      );
      this._observer.observe(fields);
    }
    this._measureReserve(panel, fields);

    const model = this.composer.model;
    const control = document.getElementById("reply-control");
    if (!model || !control) {
      return;
    }
    // Prefer the height the composer is set to over the one on screen:
    // this runs while the composer may still be animating open, when a
    // measurement reads short and would "grow" a tall composer smaller.
    const declared = parseInt(model.composerHeight, 10);
    const current = Number.isFinite(declared)
      ? declared
      : control.getBoundingClientRect().height;
    const wanted = Math.min(
      this.height + this.reserve,
      window.innerHeight - 60
    );
    if (current >= wanted) {
      return;
    }
    this._heightBeforeGrow = model.composerHeight;
    this._grownTo = `${Math.round(wanted)}px`;
    this._setComposerHeight(this._grownTo);
  }

  // Listeners are added here rather than with `on` in the template: a
  // drag has to start on pointer down. They go away with the element.
  @action
  bindHandle(handle) {
    handle.addEventListener("pointerdown", this.startResize);
    handle.addEventListener("pointermove", this.resize);
    handle.addEventListener("pointerup", this.endResize);
    handle.addEventListener("pointercancel", this.endResize);
  }

  @action
  startResize(event) {
    if (event.button > 0) {
      return;
    }
    event.preventDefault();
    const panel = event.currentTarget.closest(".npn-composer-image");
    // Start from the rendered height: the stylesheet may be holding the
    // panel below the stored one.
    this._drag = {
      startY: event.clientY,
      startHeight: panel.getBoundingClientRect().height,
      panel,
    };
    event.currentTarget.setPointerCapture?.(event.pointerId);
  }

  @action
  resize(event) {
    if (!this._drag) {
      return;
    }
    const { startY, startHeight } = this._drag;
    this.height = Math.max(
      MIN_HEIGHT,
      Math.min(window.innerHeight, startHeight + event.clientY - startY)
    );
  }

  @action
  endResize(event) {
    if (!this._drag) {
      return;
    }
    const { panel } = this._drag;
    this._drag = null;
    event.currentTarget.releasePointerCapture?.(event.pointerId);
    // Keep what is actually on screen (the stylesheet caps the height), so
    // the next drag starts where this one visibly ended.
    this.height = Math.max(MIN_HEIGHT, panel.getBoundingClientRect().height);
    store.set({ key: HEIGHT_KEY, value: String(Math.round(this.height)) });
  }

  // Everything in the composer's top area except this panel, plus the
  // fixed base. Subtracting the panel's own height keeps this stable
  // while the panel itself is resized.
  _measureReserve(panel, fields) {
    if (!fields || this.isDestroying) {
      return;
    }
    const others =
      fields.getBoundingClientRect().height -
      panel.getBoundingClientRect().height;
    const reserve = COMPOSER_BASE + Math.max(0, others);
    if (Math.abs(reserve - this.reserve) > 1) {
      this.reserve = reserve;
    }
  }

  _storedHeight() {
    const stored = parseInt(store.get(HEIGHT_KEY), 10);
    return Number.isFinite(stored) && stored >= MIN_HEIGHT
      ? stored
      : DEFAULT_HEIGHT;
  }

  // Undo `makeRoom` when the panel closes, unless the member has dragged
  // the composer to a height of their own in the meantime.
  _giveBackComposerHeight() {
    const model = this.composer.model;
    if (!this._grownTo || !model || model.composerHeight !== this._grownTo) {
      return;
    }
    this._setComposerHeight(this._heightBeforeGrow);
  }

  // Same two writes core's own resize handle makes; not persisted, so the
  // member's saved composer height is untouched.
  _setComposerHeight(value) {
    this.composer.model.set("composerHeight", value);
    document.documentElement.style.setProperty(
      "--composer-height",
      value ?? ""
    );
    this.appEvents.trigger("composer:resized");
  }

  <template>
    {{#if this.selected}}
      <div
        class="npn-composer-image"
        style={{this.style}}
        {{didInsert this.makeRoom}}
      >
        {{#if this.hasChoices}}
          <div
            aria-label={{i18n "npn_critique_reply.composer_image.choose"}}
            class="npn-composer-image__pills"
            role="group"
          >
            {{#each this.views key="key" as |view|}}
              <button
                aria-pressed={{if
                  (eq view.key this.selected.key)
                  "true"
                  "false"
                }}
                class="npn-composer-image__pill
                  {{if (eq view.key this.selected.key) 'is-selected'}}"
                type="button"
                {{on "click" (fn this.select view)}}
              >{{view.label}}</button>
            {{/each}}
          </div>
        {{/if}}
        {{#each this.selectedList key="url" as |view|}}
          <div
            class="npn-composer-image__frame"
            {{didInsert this.bindLightbox}}
          >
            <a
              aria-label={{i18n "npn_critique_reply.composer_image.full_size"}}
              class="lightbox npn-composer-image__link"
              data-download-href={{view.url}}
              href={{view.url}}
            >
              <img
                alt={{@topic.title}}
                class="npn-composer-image__img"
                src={{view.url}}
              />
            </a>
          </div>
        {{/each}}
        <div
          aria-orientation="horizontal"
          class="npn-composer-image__handle"
          role="separator"
          title={{i18n "npn_critique_reply.composer_image.resize"}}
          {{didInsert this.bindHandle}}
        ></div>
      </div>
    {{/if}}
  </template>
}
