import { getOwner } from "@ember/owner";
import {
  click,
  find,
  render,
  settled,
  triggerEvent,
  waitFor,
} from "@ember/test-helpers";
import { module, test } from "qunit";
import ModalContainer from "discourse/components/modal-container";
import Composer from "discourse/models/composer";
import { setupRenderingTest } from "discourse/tests/helpers/component-test";
import NpnCritiqueReplyModal from "discourse/plugins/discourse-npn-critique-reply/discourse/components/modal/npn-critique-reply-modal";
import NpnComposerRequestHint from "discourse/plugins/discourse-npn-critique-reply/discourse/components/npn-composer-request-hint";

const METADATA = {
  critique_style: "standard",
  feedback_focus: "artistic_technical",
  image_versions: {
    default_key: "original",
    versions: [
      { key: "original", kind: "original", url: "/images/d-logo-sketch.png" },
    ],
  },
};

const TOPIC = {
  id: 1,
  user_id: 2,
  title: "Frosted reeds",
  npn_critique_reply: METADATA,
  details: {
    can_create_post: true,
    created_by: { id: 2, username: "willow", name: "Willow" },
  },
};

const LABELS = ["Standard Critique", "Artistic + Technical"];

// Places a note in the middle of the photograph.
async function pressCanvas() {
  const canvas = find(".npn-critique-image-reference .konvajs-content");
  const { left, top, width, height } = canvas.getBoundingClientRect();
  const at = { clientX: left + width / 2, clientY: top + height / 2 };
  for (const type of ["mousedown", "mouseup", "click"]) {
    await triggerEvent(canvas, type, at);
  }
}

module(
  "Integration | Component | npn critique request labels",
  function (hooks) {
    setupRenderingTest(hooks);

    hooks.beforeEach(function () {
      Object.assign(getOwner(this).lookup("service:site-settings"), {
        npn_critique_reply_enabled: true,
        npn_critique_reply_enabled_category_ids: "",
        npn_critique_reply_composer_request_hint: true,
        npn_critique_reply_visual_notes_enabled: true,
        npn_critique_reply_server_drafts_enabled: false,
      });
    });

    test("the reply box shows the request as plain text", async function (assert) {
      const outletArgs = { model: { topic: TOPIC, action: Composer.REPLY } };
      await render(
        <template>
          <NpnComposerRequestHint @outletArgs={{outletArgs}} />
        </template>
      );

      const values = [
        ...document.querySelectorAll(".npn-composer-request-hint__value"),
      ];
      assert.deepEqual(
        values.map((value) => value.textContent.trim()),
        LABELS
      );
      for (const value of values) {
        assert.strictEqual(getComputedStyle(value).borderTopWidth, "0px");
      }
    });

    test("the reply box makes room for the request", async function (assert) {
      const outletArgs = { model: { topic: TOPIC, action: Composer.REPLY } };
      await render(
        <template>
          <NpnComposerRequestHint @outletArgs={{outletArgs}} />
        </template>
      );
      assert.dom(document.documentElement).hasClass("npn-composer-request-open");

      // A reply to another member shows no request.
      outletArgs.model.post = { post_number: 2 };
      await render(
        <template>
          <NpnComposerRequestHint @outletArgs={{outletArgs}} />
        </template>
      );
      assert
        .dom(document.documentElement)
        .doesNotHaveClass("npn-composer-request-open");
    });

    test("the lone writing tab is a heading until there are two", async function (assert) {
      getOwner(this).lookup(
        "service:current-user"
      ).npn_critique_reply_can_use_visual_notes = true;

      await render(<template><ModalContainer /></template>);
      getOwner(this)
        .lookup("service:modal")
        .show(NpnCritiqueReplyModal, {
          model: { topic: TOPIC, metadata: METADATA },
        });
      await settled();

      // The test page keeps it off screen, where a lazy image never loads.
      find(".npn-critique-image-reference__img").loading = "eager";
      await waitFor(".npn-critique-image-reference.is-enlargeable");

      assert
        .dom(".npn-critique-reply-modal__writing-heading")
        .hasText("Your Overall Critique");
      assert.dom(".npn-critique-reply-modal [role='tab']").doesNotExist();

      await click(".npn-critique-reply-modal__visual-notes-toolbar > button");
      await waitFor(".npn-critique-image-reference.is-konva-active");
      await pressCanvas();

      assert.dom(".npn-critique-reply-modal__writing-heading").doesNotExist();
      assert
        .dom(".npn-critique-reply-modal [role='tab']")
        .exists({ count: 2 }, "both tabs show once there is a visual note");
    });
  }
);
