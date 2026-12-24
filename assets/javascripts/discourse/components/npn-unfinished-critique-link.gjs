import Component from "@glimmer/component";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { service } from "@ember/service";
import { wantsNewWindow } from "discourse/lib/intercept-click";

// Opens the workspace on an unfinished critique. In a new tab it leads to the
// photograph's page, where the button to resume is.
export default class NpnUnfinishedCritiqueLink extends Component {
  @service npnUnfinishedCritiques;

  @action
  resume(event) {
    if (!wantsNewWindow(event)) {
      event.preventDefault();
      this.npnUnfinishedCritiques.resume(this.args.critique);
    }
  }

  <template>
    <a href={{@critique.url}} ...attributes {{on "click" this.resume}}>
      {{~yield~}}
    </a>
  </template>
}
