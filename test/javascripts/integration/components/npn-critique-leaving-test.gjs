import { getOwner } from "@ember/owner";
import {
  click,
  fillIn,
  find,
  render,
  settled,
  triggerKeyEvent,
  waitFor,
} from "@ember/test-helpers";
import { module, test } from "qunit";
import sinon from "sinon";
import ModalContainer from "discourse/components/modal-container";
import DialogHolder from "discourse/dialog-holder/components/dialog-holder";
import DiscourseURL from "discourse/lib/url";
import { setupRenderingTest } from "discourse/tests/helpers/component-test";
import pretender, { response } from "discourse/tests/helpers/create-pretender";
import DModal from "discourse/ui-kit/d-modal";
import NpnCritiqueReplyModal from "discourse/plugins/discourse-npn-critique-reply/discourse/components/modal/npn-critique-reply-modal";

const WORKSPACE = ".npn-critique-reply-modal";
const TEXT = `${WORKSPACE} textarea`;
const QUESTION = ".dialog-body";
const DISCARD = ".dialog-footer .btn-danger";
const STAY = ".dialog-footer .btn-default";

const METADATA = {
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
  details: { can_create_post: true },
};

const OtherModal = <template>
  <DModal class="other-modal" @closeModal={{@closeModal}} />
</template>;

module("Integration | Component | npn critique | leaving", function (hooks) {
  setupRenderingTest(hooks);

  hooks.beforeEach(function () {
    Object.assign(getOwner(this).lookup("service:site-settings"), {
      npn_critique_reply_enabled: true,
      npn_critique_reply_enabled_category_ids: "",
      npn_critique_reply_visual_notes_enabled: true,
      npn_critique_reply_server_drafts_enabled: true,
      npn_critique_reply_voice_note_experiment: true,
    });
    this.modal = getOwner(this).lookup("service:modal");
    this.router = getOwner(this).lookup("service:router");

    this.open = async (model) => {
      await render(
        <template>
          <ModalContainer />
          <DialogHolder />
        </template>
      );
      this.modal.show(NpnCritiqueReplyModal, {
        model: { topic: TOPIC, metadata: METADATA, ...model },
      });
      await settled();
    };
    this.edit = (post) =>
      this.open({ editingPost: { id: 3, raw: "The reeds glow.", ...post } });

    // What the router does when a link is followed.
    this.changeRoute = async () => {
      const transition = {
        isAborted: false,
        retry: sinon.spy(),
        abort() {
          this.isAborted = true;
        },
      };
      this.router.trigger("routeWillChange", transition);
      await settled();
      return transition;
    };
  });

  test("an edit without changes closes without a question", async function (assert) {
    await this.edit();
    const transition = await this.changeRoute();
    assert.false(transition.isAborted, "a link is followed");

    await click(`${WORKSPACE} .modal-close`);
    assert.dom(QUESTION).doesNotExist();
    assert.dom(WORKSPACE).doesNotExist();
  });

  test("text that arrives late is not a change", async function (assert) {
    pretender.get("/posts/3.json", () => response({ raw: "The reeds glow." }));
    await this.edit({ raw: undefined });
    assert.dom(TEXT).hasValue("The reeds glow.");

    await click(`${WORKSPACE} .modal-close`);
    assert.dom(QUESTION).doesNotExist();
    assert.dom(WORKSPACE).doesNotExist();
  });

  test("every way out of a changed edit asks first", async function (assert) {
    await this.edit();
    await fillIn(TEXT, "The reeds glow softly.");

    const ways = {
      "the X": () => click(`${WORKSPACE} .modal-close`),
      Escape: () => triggerKeyEvent(document.body, "keydown", "Escape"),
      Cancel: () => click(`${WORKSPACE}__cancel`),
      "a route change": async () => {
        const transition = await this.changeRoute();
        assert.true(transition.isAborted, "the route change waits");
      },
      "another modal": async () => {
        this.modal.show(OtherModal);
        await settled();
      },
    };
    for (const [way, leave] of Object.entries(ways)) {
      await leave();
      assert
        .dom(QUESTION)
        .hasText("Do you want to discard your changes?", `${way} asks`);

      await click(STAY);
      assert
        .dom(TEXT)
        .hasValue("The reeds glow softly.", `${way}: staying keeps the text`);
      assert.dom(".other-modal").doesNotExist();
    }

    await click(`${WORKSPACE} .modal-close`);
    await triggerKeyEvent(STAY, "keydown", "Escape");
    assert.dom(QUESTION).doesNotExist("Escape answers it: stay");
    assert.dom(TEXT).hasValue("The reeds glow softly.");

    const unload = new Event("beforeunload", { cancelable: true });
    window.dispatchEvent(unload);
    assert.true(unload.defaultPrevented, "the browser asks about the tab");

    const transition = await this.changeRoute();
    await click(DISCARD);
    assert.dom(WORKSPACE).doesNotExist("discarding closes the workspace");
    assert.true(transition.retry.calledOnce, "and goes where the link went");
  });

  test("saving an edit does not ask", async function (assert) {
    pretender.put("/npn-critique-reply/posts/3/critique", () =>
      response({ post: { post_number: 2, url: "/t/frosted-reeds/1/2" } })
    );
    const routeTo = sinon
      .stub(DiscourseURL, "routeTo")
      .callsFake(() => this.changeRoute());

    await this.edit();
    await fillIn(TEXT, "The reeds glow softly.");
    await click(`${WORKSPACE}__post`);

    assert.true(routeTo.calledOnce, "it goes to the saved critique");
    assert.dom(QUESTION).doesNotExist();
    assert.dom(WORKSPACE).doesNotExist();
  });

  test("a new critique asks only about a recording", async function (assert) {
    pretender.get("/npn-critique-reply/topics/1/draft.json", () =>
      response({ draft: null })
    );
    pretender.put("/npn-critique-reply/topics/1/draft.json", () =>
      response({ success: true })
    );
    sinon.stub(navigator.mediaDevices, "getUserMedia").callsFake(async () => {
      const context = new AudioContext();
      return context.createMediaStreamDestination().stream;
    });
    getOwner(this).lookup(
      "service:site-settings"
    ).authorized_extensions = "webm|mp4|m4a|ogg";

    await this.open();
    await fillIn(TEXT, "The reeds glow.");
    await click(".npn-critique-voice-recorder__record");
    await waitFor(".npn-critique-voice-recorder__stop");

    await click(`${WORKSPACE} .modal-close`);
    assert.dom(QUESTION).exists("the take would be lost");
    await click(STAY);
    assert.dom(find(".npn-critique-voice-recorder__stop")).exists();

    await click(`${WORKSPACE} .modal-close`);
    await click(DISCARD);
    assert.dom(WORKSPACE).doesNotExist();

    await this.open();
    await fillIn(TEXT, "The reeds glow.");
    await click(`${WORKSPACE} .modal-close`);
    assert.dom(QUESTION).doesNotExist("the draft keeps the text");
    assert.dom(WORKSPACE).doesNotExist();
  });
});
