import Component from "@glimmer/component";
import { fn } from "@ember/helper";
import { action } from "@ember/object";
import { service } from "@ember/service";
import ComposerTipCloseButton from "discourse/components/composer-tip-close-button";
import DButton from "discourse/ui-kit/d-button";
import { i18n } from "discourse-i18n";
import {
  convertMentionBlock,
  MENTION_LAYOUT_INLINE,
  MENTION_LAYOUT_LINES,
  setMentionLayout,
  silenceMentionLayoutNotice,
} from "../lib/npn-critique-reply-unanswered.js";

// Composer notice shown right after "Respond to critiques" pre-fills the
// @mentions: lets the author flip between one name per line (room to
// answer each person) and all names on one line (thank everyone, then
// write one response). The choice is remembered in this browser and used
// the next time names are inserted.
//
// Registered under the `npn-mention-layout` template name (see the
// api-initializer) and raised by the footer's Respond to critiques
// button. `@message.usernames` are the names just inserted and
// `@message.layout` the layout they were inserted in.
export default class NpnMentionLayoutMessage extends Component {
  @service composer;
  @service toasts;

  get inline() {
    return this.args.message.layout === MENTION_LAYOUT_INLINE;
  }

  get otherLayout() {
    return this.inline ? MENTION_LAYOUT_LINES : MENTION_LAYOUT_INLINE;
  }

  @action
  switchLayout() {
    const model = this.composer.model;
    const converted = convertMentionBlock(
      model?.reply,
      this.args.message.usernames,
      this.otherLayout
    );
    if (converted !== null) {
      model.set("reply", converted);
    } else {
      // The author has already written between the names — leave their
      // text alone and just use the new layout from next time.
      this.toasts.success({
        duration: "short",
        data: {
          message: i18n("npn_critique_reply.mention_layout.next_time"),
        },
      });
    }
    setMentionLayout(this.otherLayout);
    this.args.closeMessage(this.args.message);
  }

  @action
  dontAskAgain() {
    silenceMentionLayoutNotice();
    this.args.closeMessage(this.args.message);
  }

  <template>
    <ComposerTipCloseButton @action={{fn @closeMessage @message}} />

    <div class="composer-popup__content npn-mention-layout">
      <p>
        {{i18n
          (if
            this.inline
            "npn_critique_reply.mention_layout.body_inline"
            "npn_critique_reply.mention_layout.body_lines"
          )
        }}
      </p>

      <DButton
        class="btn-primary npn-mention-layout__switch"
        @action={{this.switchLayout}}
        @label={{if
          this.inline
          "npn_critique_reply.mention_layout.to_lines"
          "npn_critique_reply.mention_layout.to_inline"
        }}
      />
      <DButton
        class="btn-transparent npn-mention-layout__quiet"
        @action={{this.dontAskAgain}}
        @label="npn_critique_reply.mention_layout.dont_ask"
      />
    </div>
  </template>
}
