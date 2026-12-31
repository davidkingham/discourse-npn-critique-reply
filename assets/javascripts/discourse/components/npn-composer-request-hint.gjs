import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { action } from "@ember/object";
import didInsert from "@ember/render-modifiers/modifiers/did-insert";
import didUpdate from "@ember/render-modifiers/modifiers/did-update";
import { service } from "@ember/service";
import htmlClass from "discourse/helpers/html-class";
import { cook } from "discourse/lib/text";
import Composer from "discourse/models/composer";
import DButton from "discourse/ui-kit/d-button";
import { i18n } from "discourse-i18n";
import { shortDisplayName } from "../lib/npn-critique-reply-display-name.js";
import { isCritiqueTopic } from "../lib/npn-critique-reply-eligibility.js";
import {
  critiqueStyleLabel,
  feedbackFocusLabel,
} from "../lib/npn-critique-reply-labels.js";
import { unansweredCritics } from "../lib/npn-critique-reply-unanswered.js";
import NpnComposerImagePanel, {
  composerImageOpen,
  composerImageViews,
  projectViewKey,
  setComposerImageOpen,
  SHOW_COMPOSER_IMAGE_EVENT,
} from "./npn-composer-image-panel.gjs";
import NpnComposerOpenWorkspace, {
  canOpenWorkspaceFromComposer,
} from "./npn-composer-open-workspace.gjs";

// A compact reminder of what the photographer asked for, shown at the top
// of the NATIVE composer when someone replies to a critique topic without
// the Critique Workspace. The workspace pins the request beside its own
// editor; this keeps the same ask in front of people who just hit Reply.
//
// Rendered in the `before-composer-fields` outlet (`@outletArgs.model` is
// the composer model). Shown only for a new reply aimed at the photograph
// itself — the topic or its first post — by someone other than the
// photographer. Replies to another member's post are conversation, not a
// critique, and the author answering critics doesn't need their own ask.
//
// Reaction-style submissions have no pinned ask by design (their notes are
// hidden for an unbiased first impression), so those show the style/focus
// line only.
//
// The strip also carries the "Use critique tools" button that moves the
// reply into the workspace (npn-composer-open-workspace.gjs). When there
// is no request to show, the button gets a slim row of its own.
//
// It also owns the Show/Hide image button and the image panel beneath it
// (npn-composer-image-panel.gjs). The image is offered on every reply to
// a critique topic, to the author and on replies to other posts too, so
// it can show when the request itself does not. Collapsed by default; the
// choice is remembered per browser. Not on phones, where core slides the
// editor over this part of the composer while typing.
export default class NpnComposerRequestHint extends Component {
  @service currentUser;
  @service siteSettings;
  @service site;
  @service appEvents;

  cookFeedback = async () => {
    // Never write tracked state synchronously inside the render that
    // read it.
    await Promise.resolve();
    const raw = this.feedbackRaw;
    if (!raw || this._cookedFor === raw) {
      return;
    }
    let html = "";
    try {
      const cooked = await cook(raw);
      html = cooked?.toString?.() ?? String(cooked ?? "");
    } catch {
      // A failed cook just means no excerpt; the style/focus line still shows.
    }
    if (this.isDestroying) {
      return;
    }
    // Flatten the cooked ask to ONE run of plain text. Clamping cooked,
    // multi-paragraph HTML with line-clamp is unreliable: the paragraphs
    // after the clamp point can paint over the clamped line. A single text
    // block clamps cleanly, and markdown syntax is already resolved.
    const holder = document.createElement("div");
    holder.innerHTML = html;
    holder
      .querySelectorAll("img, video, iframe, aside, .lightbox-wrapper")
      .forEach((el) => el.remove());
    this._cooked = holder.textContent.replace(/\s+/g, " ").trim();
    this._cookedFor = raw;
  };

  @tracked _imageOpen = composerImageOpen();

  // Which image the panel shows (a view key), or null for its default.
  // Held with the topic it was chosen on, so it can't carry over when the
  // composer is reused for another topic.
  @tracked _imageChoice = null;

  @tracked _cooked = null;

  // The raw text `_cooked` was built from, so a stale cook from a previous
  // topic never shows while the composer is reused.
  @tracked _cookedFor = null;

  constructor() {
    super(...arguments);
    this.appEvents.on(SHOW_COMPOSER_IMAGE_EVENT, this, "_showImage");
  }

  willDestroy() {
    super.willDestroy(...arguments);
    this.appEvents.off(SHOW_COMPOSER_IMAGE_EVENT, this, "_showImage");
  }

  get model() {
    return this.args.outletArgs?.model;
  }

  get topic() {
    return this.model?.topic;
  }

  get metadata() {
    const t = this.topic;
    return t?.get?.("npn_critique_reply") ?? t?.npn_critique_reply ?? null;
  }

  get show() {
    const { model, topic, siteSettings } = this;
    if (
      !siteSettings.npn_critique_reply_enabled ||
      !siteSettings.npn_critique_reply_composer_request_hint ||
      !model ||
      !topic ||
      model.action !== Composer.REPLY
    ) {
      return false;
    }
    if (model.post && model.post.post_number !== 1) {
      return false;
    }
    if (!this.currentUser || this.currentUser.id === topic.user_id) {
      return false;
    }
    if (!isCritiqueTopic({ topic, siteSettings })) {
      return false;
    }
    return !!(this.styleLabel || this.focusLabel || this.feedbackRaw);
  }

  // The photographer writing to the whole topic while several critics wait.
  get answersCritics() {
    const { model, topic, siteSettings } = this;
    return (
      siteSettings.npn_critique_reply_enabled &&
      model?.action === Composer.REPLY &&
      !model.post &&
      !!this.currentUser &&
      this.currentUser.id === topic?.user_id &&
      isCritiqueTopic({ topic, siteSettings }) &&
      unansweredCritics(topic).length > 1
    );
  }

  get imageViews() {
    const model = this.model;
    if (!model || model.action !== Composer.REPLY || this.site.mobileView) {
      return [];
    }
    return composerImageViews(this.topic, this.siteSettings);
  }

  get imageAvailable() {
    return this.imageViews.length > 0;
  }

  get imageOpen() {
    return this.imageAvailable && this._imageOpen;
  }

  get showBareActions() {
    return this.canOpenWorkspace || this.imageAvailable;
  }

  get canOpenWorkspace() {
    return canOpenWorkspaceFromComposer({
      model: this.model,
      siteSettings: this.siteSettings,
      currentUser: this.currentUser,
    });
  }

  get styleLabel() {
    return critiqueStyleLabel(this.metadata?.critique_style);
  }

  get focusLabel() {
    return feedbackFocusLabel(this.metadata?.feedback_focus);
  }

  get heading() {
    const name = shortDisplayName(
      this.topic?.details?.created_by,
      this.siteSettings
    );
    return name
      ? i18n("npn_critique_reply.composer_hint.heading_named", { name })
      : i18n("npn_critique_reply.composer_hint.heading");
  }

  // Same rule as the workspace: Artistic / Expressive on an image (projects
  // have their own cohesion-oriented guidance).
  get focusHint() {
    const m = this.metadata;
    return m?.feedback_focus === "artistic_expressive" &&
      m?.submission_type !== "project_critique"
      ? i18n("npn_critique_reply.composer_hint.artistic")
      : null;
  }

  get feedbackRaw() {
    const t = this.topic;
    const raw =
      t?.get?.("npn_feedback_requested") ?? t?.npn_feedback_requested ?? "";
    return raw.trim().length > 0 ? raw.trim() : null;
  }

  get feedbackCooked() {
    return this._cookedFor === this.feedbackRaw ? this._cooked : null;
  }

  get imageKey() {
    const choice = this._imageChoice;
    return choice && choice.topicId === this.topic?.id ? choice.key : null;
  }

  @action
  toggleImage() {
    this._imageOpen = !this._imageOpen;
    setComposerImageOpen(this._imageOpen);
  }

  @action
  selectImage(key) {
    this._imageChoice = { topicId: this.topic?.id, key };
  }

  // A project thumbnail was clicked in the submissions plugin's strip:
  // show that image, opening the panel if needed.
  _showImage({ topicId, number } = {}) {
    if (!this.imageAvailable || topicId !== this.topic?.id) {
      return;
    }
    const key = projectViewKey(number);
    if (!this.imageViews.some((view) => view.key === key)) {
      return;
    }
    this.selectImage(key);
    if (!this._imageOpen) {
      this.toggleImage();
    }
  }

  <template>
    {{#if this.answersCritics}}
      {{! Room for a line under each name, see the stylesheet. }}
      {{htmlClass "npn-composer-answers-critics"}}
    {{/if}}
    {{#if this.show}}
      {{! Makes the reply box taller by this strip, see the stylesheet. }}
      {{htmlClass "npn-composer-request-open"}}
      <div
        class="npn-composer-request-hint"
        {{didInsert this.cookFeedback}}
        {{didUpdate this.cookFeedback this.feedbackRaw}}
      >
        <div class="npn-composer-request-hint__summary">
          <span
            class="npn-composer-request-hint__heading"
          >{{this.heading}}</span>
          {{#if this.styleLabel}}
            <span
              class="npn-composer-request-hint__value"
            >{{this.styleLabel}}</span>
          {{/if}}
          {{#if this.focusLabel}}
            <span
              class="npn-composer-request-hint__value"
            >{{this.focusLabel}}</span>
          {{/if}}
          <span class="npn-composer-request-hint__actions">
            {{#if this.imageAvailable}}
              <DButton
                aria-expanded={{if this.imageOpen "true" "false"}}
                class="btn-default btn-small npn-composer-image-toggle"
                @action={{this.toggleImage}}
                @icon="image"
                @label={{if
                  this.imageOpen
                  "npn_critique_reply.composer_image.hide"
                  "npn_critique_reply.composer_image.show"
                }}
              />
            {{/if}}
            <NpnComposerOpenWorkspace @model={{this.model}} />
          </span>
        </div>
        {{#if this.focusHint}}
          <p class="npn-composer-request-hint__focus">{{this.focusHint}}</p>
        {{/if}}
        {{#if this.feedbackCooked}}
          <p
            class="npn-composer-request-hint__ask"
            title={{this.feedbackRaw}}
          >{{this.feedbackCooked}}</p>
        {{/if}}
      </div>
    {{else if this.showBareActions}}
      <div class="npn-composer-request-hint npn-composer-request-hint--bare">
        <span class="npn-composer-request-hint__actions">
          {{#if this.imageAvailable}}
            <DButton
              aria-expanded={{if this.imageOpen "true" "false"}}
              class="btn-default btn-small npn-composer-image-toggle"
              @action={{this.toggleImage}}
              @icon="image"
              @label={{if
                this.imageOpen
                "npn_critique_reply.composer_image.hide"
                "npn_critique_reply.composer_image.show"
              }}
            />
          {{/if}}
          <NpnComposerOpenWorkspace @model={{this.model}} />
        </span>
      </div>
    {{/if}}
    {{#if this.imageOpen}}
      <NpnComposerImagePanel
        @onSelect={{this.selectImage}}
        @selectedKey={{this.imageKey}}
        @topic={{this.topic}}
        @views={{this.imageViews}}
      />
    {{/if}}
  </template>
}
