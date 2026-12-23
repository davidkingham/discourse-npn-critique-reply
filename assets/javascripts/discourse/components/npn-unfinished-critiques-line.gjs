import Component from "@glimmer/component";
import { service } from "@ember/service";
import { defaultHomepage } from "discourse/lib/utilities";
import { eq } from "discourse/truth-helpers";
import dIcon from "discourse/ui-kit/helpers/d-icon";
import { i18n } from "discourse-i18n";
import NpnUnfinishedCritiqueLink from "./npn-unfinished-critique-link";

// One line on Home while the member has a critique they started and didn't post.
// It leads back into the one saved last. The others are on their Drafts page.
export default class NpnUnfinishedCritiquesLine extends Component {
  @service currentUser;
  @service npnUnfinishedCritiques;
  @service router;

  get critiques() {
    return this.npnUnfinishedCritiques.list;
  }

  get latest() {
    return this.critiques[0];
  }

  get others() {
    return this.critiques.length - 1;
  }

  // Home is another page on some devices than on others.
  get isHome() {
    return this.router.currentRouteName === `discovery.${defaultHomepage()}`;
  }

  get draftsUrl() {
    return `${this.currentUser.path}/activity/drafts`;
  }

  <template>
    {{#if this.latest}}
      {{#if this.isHome}}
        <div class="npn-unfinished-critiques-line">
          <NpnUnfinishedCritiqueLink
            class="npn-unfinished-critiques-line__resume"
            @critique={{this.latest}}
          >
            {{dIcon "far-pen-to-square"}}
            <span>{{i18n
                "npn_critique_reply.unfinished.resume"
                title=this.latest.title
              }}</span>
          </NpnUnfinishedCritiqueLink>
          {{#unless (eq this.others 0)}}
            <a
              class="npn-unfinished-critiques-line__more"
              href={{this.draftsUrl}}
              aria-label={{i18n
                "npn_critique_reply.unfinished.more_label"
                count=this.others
              }}
            >{{i18n
                "npn_critique_reply.unfinished.more"
                count=this.others
              }}</a>
          {{/unless}}
        </div>
      {{/if}}
    {{/if}}
  </template>
}
