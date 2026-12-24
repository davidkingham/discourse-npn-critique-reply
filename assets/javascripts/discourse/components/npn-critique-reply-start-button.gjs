import Component from "@glimmer/component";
import { action } from "@ember/object";
import { service } from "@ember/service";
import DButton from "discourse/ui-kit/d-button";
import { i18n } from "discourse-i18n";
import {
  hasSavedDraft,
  isCritiqueEligible,
  isOwnPhotograph,
} from "../lib/npn-critique-reply-eligibility";
import NpnCritiqueReplyModal from "./modal/npn-critique-reply-modal";

// Renders into `topic-footer-main-buttons-before-create` (next to the native
// Reply button). The component owns per-topic eligibility, the icon/label,
// and the action that opens the Step 3 Critique Helper modal.
export default class NpnCritiqueReplyStartButton extends Component {
  @service siteSettings;
  @service currentUser;
  @service modal;

  get topic() {
    return this.args.outletArgs?.topic;
  }

  // Standard critique eligibility (feature on, topic repliable, category
  // + group allow-lists). The `npn_critique_reply_show_below_op` setting
  // used to also gate this footer button but was reclaimed by the
  // below-OP invitation panel, so the footer follows just the shared
  // checks — admins can dial the panel off independently.
  get eligible() {
    // On their own photograph a member only gets the way back to a draft.
    if (
      !this.hasDraft &&
      isOwnPhotograph({ topic: this.topic, currentUser: this.currentUser })
    ) {
      return false;
    }
    return isCritiqueEligible({
      topic: this.topic,
      siteSettings: this.siteSettings,
      currentUser: this.currentUser,
    });
  }

  get hasDraft() {
    return hasSavedDraft(this.topic);
  }

  get label() {
    if (this.hasDraft) {
      return i18n("npn_critique_reply.resume_button");
    }
    const override = this.siteSettings.npn_critique_reply_button_label;
    return override && override.trim().length > 0
      ? override
      : i18n("npn_critique_reply.start_button");
  }

  get title() {
    return this.hasDraft
      ? i18n("npn_critique_reply.resume_button_title")
      : i18n("npn_critique_reply.start_button_title");
  }

  @action
  async start() {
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
        // Capture the metadata at click-time. The modal renders off this
        // snapshot so a topic re-fetch mid-interaction can't shift the
        // displayed request out from under the user.
        metadata: topic?.npn_critique_reply ?? null,
      },
    });
  }

  <template>
    {{#if this.eligible}}
      {{! `create` is the topic-footer-specific tuning class Discourse
          applies to the native Reply button (see core's
          topic-footer-buttons.gjs). Without it, default DButton
          sizing makes our button visibly taller than its peers in
          the footer row; with it, height + padding match Reply. }}
      <DButton
        class="btn-primary create topic-footer-button npn-critique-reply-start"
        @action={{this.start}}
        @icon="far-pen-to-square"
        @translatedLabel={{this.label}}
        @translatedTitle={{this.title}}
      />
    {{/if}}
  </template>
}
