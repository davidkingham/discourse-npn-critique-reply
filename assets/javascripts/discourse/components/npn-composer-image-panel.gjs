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
import { isCritiqueTopic } from "../lib/npn-critique-reply-eligibility.js";

const store = new KeyValueStore("npn-critique-reply_");
const OPEN_KEY = "composer-image-open";
const HEIGHT_KEY = "composer-image-height";

const DEFAULT_HEIGHT = 280;
const MIN_HEIGHT = 80;
// Room the rest of the composer needs around the image: title bar, the
// request strip, a usable writing area, toolbar and buttons. Mirrors the
// `20rem` in the stylesheet's max-height for `.npn-composer-image`.
const COMPOSER_CHROME = 320;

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
// Project critiques are left out: the submissions plugin already pins a
// thumbnail strip of the project to the composer.
export function composerImageViews(topic, siteSettings) {
  if (
    !topic ||
    !siteSettings?.npn_critique_reply_composer_image_panel ||
    !isCritiqueTopic({ topic, siteSettings })
  ) {
    return [];
  }
  const metadata =
    topic.get?.("npn_critique_reply") ?? topic.npn_critique_reply ?? null;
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
//     images of a multi-image submission.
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
  @tracked _selectedKey = null;

  _grownTo = null;
  _heightBeforeGrow = null;
  _drag = null;

  willDestroy() {
    super.willDestroy(...arguments);
    this._giveBackComposerHeight();
  }

  get views() {
    return this.args.views ?? [];
  }

  get selected() {
    const views = this.views;
    const wanted = this._selectedKey ?? defaultViewKey(this.args.topic);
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

  get style() {
    return trustHTML(`height: ${Math.round(this.height)}px;`);
  }

  @action
  select(view) {
    this._selectedKey = view.key;
  }

  @action
  bindLightbox(element) {
    lightbox(element);
  }

  // Core's default reply composer (255px) has no room for an image, so
  // make room once when the panel opens.
  @action
  makeRoom() {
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
      this.height + COMPOSER_CHROME,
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
