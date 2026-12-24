import { tracked } from "@glimmer/tracking";
import { getOwner } from "@ember/owner";
import Service, { service } from "@ember/service";
import { bind } from "discourse/lib/decorators";
import DiscourseURL from "discourse/lib/url";
import NpnCritiqueReplyModal from "../components/modal/npn-critique-reply-modal";
import {
  hasSavedDraft,
  isCritiqueEligible,
} from "../lib/npn-critique-reply-eligibility";

// The critiques that this member has started and not posted yet, the one saved
// last first: [{ topic_id, title, url, saved_at, kept_until }]. The server
// decides which ones, and tells open pages when that changes
// (unfinished_critiques.rb).
export default class NpnUnfinishedCritiquesService extends Service {
  @service appEvents;
  @service currentUser;
  @service messageBus;
  @service modal;
  @service siteSettings;

  @tracked list = [];

  // The topic to open the workspace on, once it is there.
  _resuming = null;

  constructor() {
    super(...arguments);
    const start = this.currentUser?.npn_unfinished_critiques;
    if (!start) {
      return;
    }
    this.list = start.list;
    this.messageBus.subscribe(
      this._channel,
      this._onChanged,
      start.message_bus_last_id
    );
    this.appEvents.on("page:changed", this, "_onPageChanged");
  }

  willDestroy() {
    super.willDestroy(...arguments);
    if (this.currentUser?.npn_unfinished_critiques) {
      this.messageBus.unsubscribe(this._channel, this._onChanged);
      this.appEvents.off("page:changed", this, "_onPageChanged");
    }
  }

  get _channel() {
    return `/npn-unfinished-critiques/${this.currentUser.id}`;
  }

  // Goes to the photograph and opens the workspace there, which restores the
  // draft.
  resume({ topic_id, url }) {
    this._resuming = topic_id;
    DiscourseURL.routeTo(url);
  }

  @bind
  _onChanged({ list }) {
    this.list = list;
  }

  // The topic has loaded by now, or the member went somewhere else. If the draft
  // is gone in the meantime, the photograph's page is where they stay.
  _onPageChanged() {
    const topicId = this._resuming;
    this._resuming = null;
    const topic = getOwner(this).lookup("controller:topic")?.model;
    if (
      topicId &&
      topic?.id === topicId &&
      hasSavedDraft(topic) &&
      isCritiqueEligible({
        topic,
        siteSettings: this.siteSettings,
        currentUser: this.currentUser,
      })
    ) {
      this.modal.show(NpnCritiqueReplyModal, {
        model: {
          topic,
          metadata: topic.npn_critique_reply ?? null,
          focusWriting: true,
        },
      });
    }
  }
}
