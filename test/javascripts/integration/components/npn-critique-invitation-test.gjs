import { getOwner } from "@ember/owner";
import { clearRender, render, settled } from "@ember/test-helpers";
import { module, test } from "qunit";
import { setupRenderingTest } from "discourse/tests/helpers/component-test";
import { i18n } from "discourse-i18n";
import NpnCritiqueReplyInvitationPanel from "discourse/plugins/discourse-npn-critique-reply/discourse/components/npn-critique-reply-invitation-panel";
import NpnCritiqueReplyStartButton from "discourse/plugins/discourse-npn-critique-reply/discourse/components/npn-critique-reply-start-button";
import { rememberSavedDraft } from "discourse/plugins/discourse-npn-critique-reply/discourse/lib/npn-critique-reply-eligibility";

const PANEL_BUTTON = ".npn-critique-reply-invitation-panel__start";
const FOOTER_BUTTON = ".npn-critique-reply-start";

module(
  "Integration | Component | npn critique | invitation",
  function (hooks) {
    setupRenderingTest(hooks);

    hooks.beforeEach(function () {
      Object.assign(getOwner(this).lookup("service:site-settings"), {
        npn_critique_reply_enabled: true,
        npn_critique_reply_enabled_category_ids: "",
        npn_critique_reply_show_below_op: true,
        npn_critique_reply_button_label: "",
      });
      Object.assign(this.currentUser, {
        id: 7,
        npn_critique_reply_can_critique: true,
      });

      this.show = async (topicAttrs) => {
        this.topic = {
          id: 1,
          user_id: this.currentUser.id + 1,
          npn_critique_reply: {},
          details: { can_create_post: true },
          ...topicAttrs,
        };
        await this.renderBoth();
      };
      this.renderBoth = async () => {
        const { topic } = this;
        const outletArgs = { topic, post: { post_number: 1, topic } };
        await render(
          <template>
            <NpnCritiqueReplyInvitationPanel @outletArgs={{outletArgs}} />
            <NpnCritiqueReplyStartButton @outletArgs={{outletArgs}} />
          </template>
        );
      };
      this.draftChanged = async (hasDraft) => {
        rememberSavedDraft(this.topic, hasDraft);
        await settled();
      };
    });

    test("another member's photograph", async function (assert) {
      const start = i18n("npn_critique_reply.start_button");
      await this.show();
      assert.dom(PANEL_BUTTON).hasText(start);
      assert.dom(FOOTER_BUTTON).hasText(start);
    });

    test("their own photograph", async function (assert) {
      await this.show({ user_id: this.currentUser.id });
      assert.dom(PANEL_BUTTON).doesNotExist();
      assert.dom(FOOTER_BUTTON).doesNotExist();
    });

    test("their own photograph, with a draft", async function (assert) {
      const resume = i18n("npn_critique_reply.resume_button");
      await this.show({
        user_id: this.currentUser.id,
        npn_critique_reply_has_draft: true,
      });
      assert.dom(PANEL_BUTTON).hasText(resume);
      assert.dom(FOOTER_BUTTON).hasText(resume);

      await this.draftChanged(false);
      assert.dom(PANEL_BUTTON).doesNotExist("the draft was posted");
      assert.dom(FOOTER_BUTTON).doesNotExist();

      await this.draftChanged(true);
      assert.dom(PANEL_BUTTON).hasText(resume, "a new draft was saved");
      assert.dom(FOOTER_BUTTON).hasText(resume);

      await clearRender();
      await this.renderBoth();
      assert.dom(PANEL_BUTTON).hasText(resume, "back from off screen");
    });
  }
);
