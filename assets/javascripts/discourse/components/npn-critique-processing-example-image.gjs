import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { action } from "@ember/object";
import didInsert from "@ember/render-modifiers/modifiers/did-insert";
import { i18n } from "discourse-i18n";
import NpnCritiqueFullSizeLink from "./npn-critique-full-size-link";

// The critic's processing example in the Critique Workspace's large image
// area. Pressing it opens it larger, like the photograph it stands in for
// (npn-critique-image-reference.gjs). The annotation tools don't apply
// here, so unlike there, a chosen tool has no claim on the press.
export default class NpnCritiqueProcessingExampleImage extends Component {
  // Intrinsic size of the loaded image, 0 until it decodes.
  @tracked _naturalWidth = 0;
  @tracked _naturalHeight = 0;

  _openFullSize = null;

  // Presses are part of a voice note while it records.
  get canEnlarge() {
    return this._naturalWidth > 0 && !this.args.pointerRecording;
  }

  get enlargeLabel() {
    return i18n("npn_critique_reply.modal.image_enlarge", {
      image: this.args.alt,
    });
  }

  @action
  registerOpen(open) {
    this._openFullSize = open;
  }

  @action
  captureSize(target) {
    // From didInsert (a cached image may be decoded already) or `load`.
    const image = target.currentTarget ?? target;
    this._naturalWidth = image.naturalWidth;
    this._naturalHeight = image.naturalHeight;
  }

  @action
  enlarge() {
    if (this.canEnlarge) {
      this._openFullSize();
    }
  }

  // The empty space beside the example, inside the same box.
  @action
  enlargeFromBeside(event) {
    if (event.target === event.currentTarget) {
      this.enlarge();
    }
  }

  @action
  enlargeOnKey(event) {
    if (this.canEnlarge && (event.key === "Enter" || event.key === " ")) {
      event.preventDefault();
      this._openFullSize();
    }
  }

  <template>
    <div
      class="npn-critique-reply-modal__processing-example-large
        {{if this.canEnlarge 'is-enlargeable'}}"
      {{on "click" this.enlargeFromBeside}}
    >
      <img
        alt={{@alt}}
        aria-label={{if this.canEnlarge this.enlargeLabel}}
        class="npn-critique-reply-modal__processing-example-large-img"
        role={{if this.canEnlarge "button"}}
        src={{@imageUrl}}
        tabindex={{if this.canEnlarge "0"}}
        {{didInsert this.captureSize}}
        {{on "load" this.captureSize}}
        {{on "click" this.enlarge}}
        {{on "keydown" this.enlargeOnKey}}
      />
      <NpnCritiqueFullSizeLink
        @height={{this._naturalHeight}}
        @imageUrl={{@imageUrl}}
        @onReady={{this.registerOpen}}
        @width={{this._naturalWidth}}
      />
    </div>
  </template>
}
