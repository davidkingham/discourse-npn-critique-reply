import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { action, get } from "@ember/object";
import { getOwner } from "@ember/owner";
import { service } from "@ember/service";
import Composer from "discourse/models/composer";
import Draft from "discourse/models/draft";
import DButton from "discourse/ui-kit/d-button";
import { i18n } from "discourse-i18n";
import { shortDisplayName } from "../lib/npn-critique-reply-display-name.js";
import {
  isCritiqueEligible,
  isCritiqueTopic,
  isPhotographHidden,
} from "../lib/npn-critique-reply-eligibility.js";
import { footerReplyLabelFor } from "../lib/npn-critique-reply-footer-labels.js";
import {
  mentionBlock,
  mentionLayout,
  mentionLayoutNoticeSilenced,
  raiseComposerMessageWhenOpen,
  unansweredCritics,
  unmentionedUsernames,
} from "../lib/npn-critique-reply-unanswered.js";
import NpnCritiqueReplyModal, {
  CRITIQUE_POSTED_EVENT,
  DRAFT_CHANGED_EVENT,
} from "./modal/npn-critique-reply-modal.gjs";
import NpnCritiqueReplyStartButton from "./npn-critique-reply-start-button.gjs";

// The topic footer's reply area, rendered into
// `topic-footer-main-buttons-before-create`.
//
// Instead of sitting a "Start a Critique" button NEXT TO the native Reply
// button, this component owns the whole reply area and shows ONE primary
// action chosen by who is looking:
//
//   critique topic, not the author, hasn't posted here yet
//       → [Critique with tools]  [Reply to topic]     (first is primary)
//   critique topic, not the author, already posted
//       → [Critique with tools]  [Reply to topic]     (second is primary)
//     The same pair both times; only the emphasis moves. Critics told us
//     "Start a Critique" vs "leave a quick comment" was the wrong split:
//     a written critique without visual notes is not a quick comment. The
//     real difference is the tools, so that's what the labels say — and a
//     reply can move into the workspace later ("Use critique tools" in
//     the composer), so the choice here isn't final.
//   critique topic, the author, critics still waiting on a response
//       → [Respond to 3 critiques]  "or reply without mentions"
//         One reply pre-filled with an @mention per waiting critic, so
//         each gets a single notification instead of the author posting
//         a separate reply under every critique.
//   everything else (the author, non-critique categories, people outside
//   the critique groups)
//       → [Reply to topic], or the category's label from
//         `npn_critique_reply_footer_reply_labels`
//
// The native Reply button is hidden by one CSS rule keyed on this
// component's wrapper (`:has(.npn-footer-reply)`), so if this component
// renders nothing the native button is still there. Core offers no hook to
// relabel or hide that button, hence CSS.
//
// On phones core hides every footer label, leaving icons only. The quiet
// "or reply without mentions" link (author's respond mode) therefore
// carries a reply icon that CSS shows only there, so a plain reply stays
// reachable on mobile.
//
// These buttons deliberately do NOT carry core's `create` class: older
// theme CSS targets `.btn-primary.create` in the footer to rewrite the
// label, and would rewrite ours too.
//
// `npn_critique_reply_footer_takeover` off → the previous behaviour: the
// standalone Start a Critique button beside the untouched native Reply.
export default class NpnCritiqueReplyFooterButtons extends Component {
  @service siteSettings;
  @service currentUser;
  @service modal;
  @service appEvents;
  @service router;

  // Per-session overrides for serializer values baked into the topic JSON
  // at page load, so the buttons update the moment a draft is saved or a
  // reply is posted. `null` → no override, use the serializer value.
  @tracked _hasDraftOverride = null;
  @tracked _postedOverride = null;

  constructor() {
    super(...arguments);
    this.appEvents.on(DRAFT_CHANGED_EVENT, this, "_onDraftChanged");
    this.appEvents.on(CRITIQUE_POSTED_EVENT, this, "_onCritiquePosted");
    this.appEvents.on("post:created", this, "_onPostCreated");
  }

  willDestroy() {
    super.willDestroy(...arguments);
    this.appEvents.off(DRAFT_CHANGED_EVENT, this, "_onDraftChanged");
    this.appEvents.off(CRITIQUE_POSTED_EVENT, this, "_onCritiquePosted");
    this.appEvents.off("post:created", this, "_onPostCreated");
  }

  get topic() {
    return this.args.outletArgs?.topic;
  }

  // The outlet also renders in footers where core hides its own Reply
  // button (the nested view passes `showCreate=false`). Only take over on
  // the regular topic route.
  get takeover() {
    return (
      this.siteSettings.npn_critique_reply_enabled &&
      this.siteSettings.npn_critique_reply_footer_takeover &&
      this.router.currentRouteName?.startsWith("topic.")
    );
  }

  get canReply() {
    return !!this.topic?.details?.can_create_post;
  }

  get critiqueEligible() {
    return isCritiqueEligible({
      topic: this.topic,
      siteSettings: this.siteSettings,
      currentUser: this.currentUser,
    });
  }

  get isAuthor() {
    const authorId = this.topic?.user_id ?? this.topic?.details?.created_by?.id;
    return !!authorId && authorId === this.currentUser?.id;
  }

  // Core's `posted` flag: has the viewer posted in this topic at all.
  get hasPosted() {
    if (this._postedOverride !== null) {
      return this._postedOverride;
    }
    return !!this._topicValue("posted");
  }

  get hasDraft() {
    if (this._hasDraftOverride !== null) {
      return this._hasDraftOverride;
    }
    return !!this._topicValue("npn_critique_reply_has_draft");
  }

  // Their work is safe on the server, but there is no button to it for now.
  get draftWaits() {
    return this.hasDraft && isPhotographHidden(this.topic);
  }

  // Critics the author hasn't answered yet, `[{ username, name }]`. The
  // serializer only sends this to the topic's author.
  get unansweredCritics() {
    return unansweredCritics(this.topic);
  }

  // "respond" | "critique-first" | "reply-first" | "reply-only"
  get mode() {
    if (this.isAuthor) {
      return this.siteSettings.npn_critique_reply_respond_to_critiques &&
        this.unansweredCritics.length > 0 &&
        isCritiqueTopic({ topic: this.topic, siteSettings: this.siteSettings })
        ? "respond"
        : "reply-only";
    }
    if (!this.critiqueEligible) {
      return "reply-only";
    }
    return this.hasPosted ? "reply-first" : "critique-first";
  }

  get respond() {
    return this.mode === "respond";
  }

  get respondLabel() {
    const critics = this.unansweredCritics;
    if (critics.length === 1) {
      return i18n("npn_critique_reply.footer.respond_one", {
        name: shortDisplayName(critics[0], this.siteSettings),
      });
    }
    return i18n("npn_critique_reply.footer.respond_many", {
      count: critics.length,
    });
  }

  get critiqueFirst() {
    return this.mode === "critique-first";
  }

  get replyFirst() {
    return this.mode === "reply-first";
  }

  get startLabel() {
    if (this.hasDraft) {
      return i18n("npn_critique_reply.resume_button");
    }
    const override = this.siteSettings.npn_critique_reply_button_label;
    return override && override.trim().length > 0
      ? override
      : i18n("npn_critique_reply.footer.critique_with_tools");
  }

  get startTitle() {
    return this.hasDraft
      ? i18n("npn_critique_reply.resume_button_title")
      : i18n("npn_critique_reply.footer.critique_with_tools_title");
  }

  get replyLabel() {
    return (
      footerReplyLabelFor(
        this.topic?.category,
        this.siteSettings.npn_critique_reply_footer_reply_labels
      ) ?? i18n("npn_critique_reply.footer.reply_to_topic")
    );
  }

  @action
  async startCritique() {
    const topic = this.topic;
    if (this.siteSettings.npn_critique_reply_debug_enabled) {
      // eslint-disable-next-line no-console
      console.info("[npn-critique-reply] opening modal", {
        topicId: topic?.id,
        metadata: topic?.npn_critique_reply,
      });
    }

    await this.modal.show(NpnCritiqueReplyModal, {
      model: {
        topic,
        // Snapshot at click-time so a topic re-fetch mid-interaction can't
        // shift the displayed request out from under the user.
        metadata: topic?.npn_critique_reply ?? null,
      },
    });
  }

  // Same path as the native footer Reply button and the `shift+r`
  // shortcut: the topic controller's `replyToPost()` with no post.
  @action
  replyToTopic() {
    getOwner(this).lookup("controller:topic")?.replyToPost();
  }

  // One reply addressed to everyone still waiting: an @mention each, in
  // the author's preferred layout. Mentions already in the text (an open
  // composer, or a saved draft) aren't repeated.
  @action
  async respondToCritiques() {
    const topic = this.topic;
    const composer = getOwner(this).lookup("service:composer");
    const layout = mentionLayout();

    // A reply to this topic is already open → add the missing mentions to
    // it rather than replacing what the author has written.
    if (
      composer.model?.topic?.id === topic.id &&
      composer.model.action === Composer.REPLY
    ) {
      const usernames = unmentionedUsernames(
        this.unansweredCritics,
        composer.model.reply ?? ""
      );
      composer.model.set("composeState", Composer.OPEN);
      if (usernames.length > 0) {
        this.appEvents.trigger(
          "composer:insert-block",
          mentionBlock(this.unansweredCritics, composer.model.reply ?? "")
        );
        this._offerLayoutSwitch(usernames, layout);
      }
      return;
    }

    // Otherwise open a reply to the topic, merging into a saved draft the
    // same way core's `replyToPost` does.
    const opts = {
      action: Composer.REPLY,
      draftKey: topic.draft_key,
      draftSequence: topic.draft_sequence,
      topic,
    };
    let existing = "";
    try {
      const draftData = await Draft.get(opts.draftKey);
      if (draftData?.draft) {
        existing = JSON.parse(draftData.draft).reply ?? "";
        opts.draftSequence = draftData.draft_sequence;
      }
    } catch {
      // No readable draft — start from the mentions alone.
    }
    const usernames = unmentionedUsernames(this.unansweredCritics, existing);
    const block = mentionBlock(this.unansweredCritics, existing);
    opts.reply = [existing.trimEnd(), block].filter(Boolean).join("\n\n");

    this._offerLayoutSwitch(usernames, layout);
    composer.open(opts);
  }

  _onDraftChanged({ topicId, hasDraft } = {}) {
    if (topicId && topicId === this.topic?.id) {
      this._hasDraftOverride = !!hasDraft;
    }
  }

  _onCritiquePosted({ topicId } = {}) {
    if (topicId && topicId === this.topic?.id) {
      this._postedOverride = true;
    }
  }

  // Core fires this after the normal composer creates a post. (The
  // api-initializer's own `post:created` handler updates the author's
  // list of critics still waiting.)
  _onPostCreated(post) {
    if (post?.topic_id && post.topic_id === this.topic?.id) {
      this._postedOverride = true;
    }
  }

  // Serializer values are plain properties on the topic model, which core
  // overwrites in place when it reloads the topic. Reading through `get`
  // subscribes to that, so the buttons follow a reload.
  _topicValue(key) {
    return this.topic ? get(this.topic, key) : undefined;
  }

  // After pre-filling two or more names, offer the other layout (one per
  // line ↔ all on one line). Pointless for a single name.
  _offerLayoutSwitch(usernames, layout) {
    if (usernames.length < 2 || mentionLayoutNoticeSilenced()) {
      return;
    }
    const topicId = this.topic.id;
    raiseComposerMessageWhenOpen({
      appEvents: this.appEvents,
      composer: getOwner(this).lookup("service:composer"),
      isMine: (model) => model.topic?.id === topicId,
      info: {
        id: "npn-mention-layout",
        templateName: "npn-mention-layout",
        extraClass: "npn-mention-layout-message",
        usernames,
        layout,
      },
    });
  }

  <template>
    {{#if this.draftWaits}}
      <p class="npn-critique-draft-waits">
        {{i18n "npn_critique_reply.footer.draft_waits"}}
      </p>
    {{/if}}
    {{#if this.takeover}}
      {{#if this.canReply}}
        <span class="npn-footer-reply npn-footer-reply--{{this.mode}}">
          {{#if this.respond}}
            <DButton
              class="btn-primary topic-footer-button npn-footer-reply__btn npn-footer-reply__respond"
              @action={{this.respondToCritiques}}
              @icon="reply-all"
              @title="npn_critique_reply.footer.respond_title"
              @translatedLabel={{this.respondLabel}}
            />
            <DButton
              class="btn-transparent npn-footer-reply__quick"
              @action={{this.replyToTopic}}
              @icon="reply"
              @label="npn_critique_reply.footer.plain_reply"
              @title="npn_critique_reply.footer.plain_reply_title"
            />
          {{else if this.critiqueFirst}}
            <DButton
              class="btn-primary topic-footer-button npn-footer-reply__btn npn-critique-reply-start"
              @action={{this.startCritique}}
              @icon="far-pen-to-square"
              @translatedLabel={{this.startLabel}}
              @translatedTitle={{this.startTitle}}
            />
            <DButton
              class="btn-default topic-footer-button npn-footer-reply__btn npn-footer-reply__reply"
              @action={{this.replyToTopic}}
              @icon="reply"
              @title="topic.reply.help"
              @translatedLabel={{this.replyLabel}}
            />
          {{else}}
            {{#if this.replyFirst}}
              <DButton
                class="btn-default topic-footer-button npn-footer-reply__btn npn-critique-reply-start"
                @action={{this.startCritique}}
                @icon="far-pen-to-square"
                @translatedLabel={{this.startLabel}}
                @translatedTitle={{this.startTitle}}
              />
            {{/if}}
            <DButton
              class="btn-primary topic-footer-button npn-footer-reply__btn npn-footer-reply__reply"
              @action={{this.replyToTopic}}
              @icon="reply"
              @title="topic.reply.help"
              @translatedLabel={{this.replyLabel}}
            />
          {{/if}}
        </span>
      {{/if}}
    {{else}}
      <NpnCritiqueReplyStartButton @outletArgs={{@outletArgs}} />
    {{/if}}
  </template>
}
