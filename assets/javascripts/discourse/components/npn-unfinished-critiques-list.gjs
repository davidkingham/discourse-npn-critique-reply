import Component from "@glimmer/component";
import { action } from "@ember/object";
import { service } from "@ember/service";
import { popupAjaxError } from "discourse/lib/ajax-error";
import DButton from "discourse/ui-kit/d-button";
import { i18n } from "discourse-i18n";
import { deleteDraft } from "../lib/npn-critique-reply-drafts";
import { DRAFT_CHANGED_EVENT } from "./modal/npn-critique-reply-modal";
import NpnUnfinishedCritiqueLink from "./npn-unfinished-critique-link";

const day = (time) =>
  moment(time).format(i18n("dates.long_date_with_year_without_time"));

// The member's unfinished critiques, above Discourse's own list on their Drafts
// page.
export default class NpnUnfinishedCritiquesList extends Component {
  @service appEvents;
  @service dialog;
  @service npnUnfinishedCritiques;
  @service router;

  get rows() {
    if (this.router.currentRouteName !== "userActivity.drafts") {
      return [];
    }
    return this.npnUnfinishedCritiques.list.map((critique) => ({
      critique,
      saved: critique.kept_until
        ? i18n("npn_critique_reply.unfinished.saved_until", {
            date: day(critique.saved_at),
            until: day(critique.kept_until),
          })
        : i18n("npn_critique_reply.unfinished.saved", {
            date: day(critique.saved_at),
          }),
    }));
  }

  @action
  resume(critique) {
    this.npnUnfinishedCritiques.resume(critique);
  }

  // The list changes when the server says that the draft is gone.
  @action
  remove({ topic_id: topicId }) {
    this.dialog.deleteConfirm({
      title: i18n("drafts.remove_confirmation"),
      didConfirm: async () => {
        try {
          await deleteDraft(topicId);
          this.appEvents.trigger(DRAFT_CHANGED_EVENT, {
            topicId,
            hasDraft: false,
          });
        } catch (error) {
          popupAjaxError(error);
        }
      },
    });
  }

  <template>
    {{#if this.rows.length}}
      <section class="npn-unfinished-critiques">
        <h3>{{i18n "npn_critique_reply.unfinished.heading"}}</h3>
        <ul>
          {{#each this.rows key="critique.topic_id" as |row|}}
            <li>
              <div class="npn-unfinished-critiques__critique">
                <NpnUnfinishedCritiqueLink
                  class="npn-unfinished-critiques__title"
                  @critique={{row.critique}}
                >{{row.critique.title}}</NpnUnfinishedCritiqueLink>
                <span
                  class="npn-unfinished-critiques__saved"
                >{{row.saved}}</span>
              </div>
              <DButton
                class="btn-default npn-unfinished-critiques__resume"
                @action={{this.resume}}
                @actionParam={{row.critique}}
                @icon="far-pen-to-square"
                @label="drafts.resume"
                @translatedAriaLabel={{i18n
                  "npn_critique_reply.unfinished.resume"
                  title=row.critique.title
                }}
              />
              <DButton
                class="btn-danger npn-unfinished-critiques__remove"
                @action={{this.remove}}
                @actionParam={{row.critique}}
                @icon="trash-can"
                @title="drafts.remove"
                @translatedAriaLabel={{i18n
                  "npn_critique_reply.unfinished.remove"
                  title=row.critique.title
                }}
              />
            </li>
          {{/each}}
        </ul>
      </section>
    {{/if}}
  </template>
}
