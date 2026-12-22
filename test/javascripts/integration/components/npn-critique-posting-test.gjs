import { getOwner } from "@ember/owner";
import {
  click,
  fillIn,
  find,
  render,
  settled,
  waitFor,
  waitUntil,
} from "@ember/test-helpers";
import { module, test } from "qunit";
import sinon from "sinon";
import ModalContainer from "discourse/components/modal-container";
import DialogHolder from "discourse/dialog-holder/components/dialog-holder";
import DiscourseURL from "discourse/lib/url";
import { setupRenderingTest } from "discourse/tests/helpers/component-test";
import pretender, { response } from "discourse/tests/helpers/create-pretender";
import NpnCritiqueReplyModal from "discourse/plugins/discourse-npn-critique-reply/discourse/components/modal/npn-critique-reply-modal";

const WORKSPACE = ".npn-critique-reply-modal";
const TEXT = `${WORKSPACE} textarea`;
const POST = `${WORKSPACE}__post`;
const ERROR = `${WORKSPACE}__inline-message.--error`;
const LAYOUT = `${WORKSPACE}__layout`;
const NOTICE = `${WORKSPACE}__draft-notice`;
const TRY_AGAIN = `${WORKSPACE}__load-work`;
const WITHOUT_VISUAL_NOTES = `${WORKSPACE}__fallback-action`;
const PHOTOGRAPHS = `${WORKSPACE}__image-picker button`;
const RECORDER = ".npn-critique-voice-recorder";
const QUESTION = ".dialog-body";
const YES = ".dialog-footer .btn-danger";
const NO = ".dialog-footer .btn-default";

const PHOTO = "/images/d-logo-sketch.png";
const METADATA = {
  image_versions: {
    default_key: "revision_1",
    versions: [
      { key: "original", kind: "original", label: "Original", url: PHOTO },
      { key: "revision_1", kind: "revision", label: "Revision 1", url: PHOTO },
    ],
  },
  submission_images: [
    { index: 0, label: "Image 1", url: PHOTO },
    { index: 1, label: "Image 2", url: PHOTO },
  ],
};
const TOPIC = {
  id: 1,
  user_id: 2,
  title: "Frosted reeds",
  npn_critique_reply: METADATA,
  details: { can_create_post: true },
};
const PIN = { id: "p1", kind: "pin", number: 1, x_pct: 40, y_pct: 40 };

// A test page gets no sound, and an empty take isn't uploaded.
class FakeRecorder extends EventTarget {
  static isTypeSupported = () => true;
  state = "inactive";

  start() {
    this.state = "recording";
  }

  stop() {
    this.state = "inactive";
    const data = new Blob(["sound"]);
    this.dispatchEvent(new BlobEvent("dataavailable", { data }));
    this.dispatchEvent(new Event("stop"));
  }
}

const serverError = () => response(500, {});

module("Integration | Component | npn critique | posting", function (hooks) {
  setupRenderingTest(hooks);

  hooks.beforeEach(function () {
    Object.assign(getOwner(this).lookup("service:site-settings"), {
      npn_critique_reply_enabled: true,
      npn_critique_reply_enabled_category_ids: "",
      npn_critique_reply_visual_notes_enabled: true,
      npn_critique_reply_server_drafts_enabled: true,
      npn_critique_reply_voice_note_experiment: true,
      authorized_extensions: "webm|mp4|m4a|ogg|jpg|jpeg|png",
    });
    sinon.stub(DiscourseURL, "routeTo");

    this.saved = [];
    const save = (request) => {
      this.saved.push(JSON.parse(request.requestBody));
      return response({ post: { post_number: 2, url: "/t/reeds/1/2" } });
    };
    pretender.post("/npn-critique-reply/topics/1/replies", save);
    pretender.put("/npn-critique-reply/posts/3/critique", save);
    pretender.get("/npn-critique-reply/topics/1/draft.json", () =>
      response({ draft: this.draft ?? null })
    );
    pretender.put("/npn-critique-reply/topics/1/draft.json", () =>
      response({ success: true })
    );
    pretender.delete("/npn-critique-reply/topics/1/draft.json", () =>
      response({ success: true })
    );
    pretender.post("/uploads.json", () =>
      response({ id: 7, url: "/uploads/take.webm", short_url: "upload://take" })
    );

    this.open = async (model) => {
      await render(
        <template>
          <ModalContainer />
          <DialogHolder />
        </template>
      );
      getOwner(this)
        .lookup("service:modal")
        .show(NpnCritiqueReplyModal, {
          model: { topic: TOPIC, metadata: METADATA, ...model },
        });
      await settled();
    };

    this.record = async () => {
      sinon
        .stub(navigator.mediaDevices, "getUserMedia")
        .resolves(new MediaStream());
      sinon.stub(window, "MediaRecorder").value(FakeRecorder);
      await click(`${RECORDER}__record`);
      await waitFor(`${RECORDER}__stop`);
    };
    // Exporting a picture takes time that the test helpers don't know of.
    this.untilDone = async (selector) => {
      await waitUntil(() => find(selector) || !find(WORKSPACE), {
        timeout: 5000,
      });
      await settled();
    };
  });

  test("a double click posts one critique", async function (assert) {
    await this.open();
    await fillIn(TEXT, "The reeds glow.");
    find(POST).click();
    find(POST).click();
    await settled();
    assert.strictEqual(this.saved.length, 1);
  });

  test("posting in the middle of a take includes it", async function (assert) {
    await this.open();
    await fillIn(TEXT, "The reeds glow.");
    await this.record();
    find(POST).click();
    await this.untilDone(ERROR);

    assert.dom(WORKSPACE).doesNotExist();
    assert.strictEqual(this.saved.length, 1);
    assert.true(this.saved[0].raw.includes("upload://take"));
  });

  test("a take that can't be uploaded holds the critique back", async function (assert) {
    pretender.post("/uploads.json", serverError);
    await this.open();
    await fillIn(TEXT, "The reeds glow.");
    await this.record();
    find(POST).click();
    await this.untilDone(`${RECORDER}__error`);

    assert.dom(`${RECORDER}__error`).exists("the recorder says why");
    assert.deepEqual(this.saved, [], "nothing is posted");
    assert.dom(TEXT).isEnabled().hasValue("The reeds glow.");

    await click(POST);
    assert.strictEqual(this.saved.length, 1, "the next press posts the words");
  });

  test("a failure from Preview shows its message", async function (assert) {
    pretender.post("/npn-critique-reply/topics/1/replies", serverError);
    await this.open();
    await fillIn(TEXT, "The reeds glow.");
    await click(`${WORKSPACE}__preview-button`);
    await this.untilDone(`${WORKSPACE}__preview`);
    await click(POST);

    assert.dom(`${WORKSPACE}__preview`).doesNotExist();
    assert.dom(ERROR).exists();
    assert.dom(TEXT).hasValue("The reeds glow.");
  });

  test("an edit asks before it removes the visual notes", async function (assert) {
    pretender.post("/uploads.json", serverError);
    await this.open({
      editingPost: {
        id: 3,
        raw: "The reeds glow.",
        npn_visual_notes: {
          schema_version: 2,
          overall_critique_text: "The reeds glow.",
          source: { image_version_key: "original" },
          annotations: [PIN],
        },
      },
    });
    await fillIn(TEXT, "The reeds glow softly.");
    find(POST).click();
    await this.untilDone(WITHOUT_VISUAL_NOTES);

    await click(WITHOUT_VISUAL_NOTES);
    assert.dom(QUESTION).exists();
    await click(NO);
    assert.deepEqual(this.saved, [], "no keeps the critique as it is");
    assert.dom(TEXT).hasValue("The reeds glow softly.");

    await click(WITHOUT_VISUAL_NOTES);
    await click(YES);
    assert.strictEqual(this.saved.length, 1);
    assert.strictEqual(this.saved[0].visual_notes, null);
  });

  test("an older critique can't be edited before its text is there", async function (assert) {
    let online = false;
    pretender.get("/posts/3.json", () =>
      online ? response({ raw: "The reeds glow." }) : serverError()
    );
    await this.open({ editingPost: { id: 3 } });
    assert.dom(NOTICE).exists("the critic is told");
    assert.dom(LAYOUT).hasAttribute("inert");
    assert.dom(POST).isDisabled();
    assert
      .dom(`${NOTICE} button`)
      .exists({ count: 1 }, "a posted critique has no fresh start");

    await click(TRY_AGAIN);
    assert.dom(NOTICE).exists("still no connection");

    online = true;
    await click(TRY_AGAIN);
    assert.dom(NOTICE).doesNotExist();
    assert.dom(LAYOUT).doesNotHaveAttribute("inert");
    assert.dom(TEXT).hasValue("The reeds glow.").isFocused();

    await fillIn(TEXT, "The reeds glow softly.");
    await click(POST);
    assert.strictEqual(this.saved.length, 1);
    assert.true(this.saved[0].raw.endsWith("The reeds glow softly."));
  });

  test("an older critique opens as the post is now", async function (assert) {
    pretender.get("/posts/3.json", () =>
      response({ raw: "The reeds shine.", npn_critique_text_digest: "new" })
    );
    await this.open({
      editingPost: {
        id: 3,
        raw: "The reeds glow.",
        npn_critique_text_digest: "newer than the text",
      },
    });
    assert.dom(TEXT).hasValue("The reeds shine.");

    await click(POST);
    assert.strictEqual(this.saved[0].text_digest, "new");
  });

  test("an edit says which text it started from", async function (assert) {
    const editingPost = {
      id: 3,
      raw: "The reeds glow.",
      npn_critique_text_digest: "opened",
      npn_visual_notes: {
        schema_version: 2,
        overall_critique_text: "The reeds glow.",
      },
    };
    const refusal = "This critique was changed after you opened it.";
    pretender.put("/npn-critique-reply/posts/3/critique", (request) => {
      this.saved.push(JSON.parse(request.requestBody));
      return response(409, { errors: [refusal] });
    });
    await this.open({ editingPost });
    assert.dom(NOTICE).doesNotExist("nobody is warned for nothing");

    await fillIn(TEXT, "The reeds glow softly.");
    await click(POST);
    assert.strictEqual(this.saved[0].text_digest, "opened");
    assert.dom(ERROR).includesText(refusal);
    assert.dom(TEXT).isEnabled().hasValue("The reeds glow softly.");
  });

  test("an edit says when the post has changes without a place", async function (assert) {
    await this.open({
      editingPost: {
        id: 3,
        raw: "The reeds glow.",
        npn_visual_notes: {
          schema_version: 2,
          overall_critique_text: "The reeds glow.\n\nEdit: and they shine.",
          unplaced_changes: true,
        },
      },
    });
    assert.dom(`${NOTICE}--unplaced-changes`).exists();
    assert.dom(TEXT).hasValue("The reeds glow.\n\nEdit: and they shine.");

    await click(POST);
    assert.strictEqual(this.saved.length, 1, "the critic can still update");
  });

  test("an edit doesn't take off a voice note it couldn't load", async function (assert) {
    let online = false;
    pretender.get("/posts/3.json", () =>
      online
        ? response({ raw: "The reeds glow.\n\n![Voice|audio](/uploads/take.webm)" })
        : serverError()
    );
    await this.open({
      editingPost: {
        id: 3,
        npn_visual_notes: {
          schema_version: 2,
          overall_critique_text: "The reeds glow.",
        },
      },
    });
    await fillIn(TEXT, "The reeds glow softly.");
    await click(POST);
    assert.dom(ERROR).exists();
    assert.deepEqual(this.saved, []);

    online = true;
    await click(POST);
    assert.strictEqual(this.saved.length, 1);
    assert.true(this.saved[0].raw.includes("The reeds glow softly."));
    assert.true(this.saved[0].raw.includes("|audio](/uploads/take.webm)"));
  });

  test("the chosen version stays chosen while another photograph is shown", async function (assert) {
    await this.open();
    await click(`${WORKSPACE}__version-button:first-child`);
    await click(`${PHOTOGRAPHS}:nth-of-type(3)`);
    await click(`${PHOTOGRAPHS}:nth-of-type(2)`);
    assert
      .dom(`${WORKSPACE}__version-button.is-selected`)
      .includesText("Original");
  });

  test("the first photograph's notes stay when only the second has marks", async function (assert) {
    this.draft = {
      schema_version: 2,
      selected_image_version_key: "original",
      overall_critique_text: "The reeds glow.",
      image_notes_by_image: { 0: "A quiet frame.", 1: "A bright edge." },
      annotations_by_image: { 1: [PIN] },
      annotations: [{ ...PIN, image_index: 1 }],
    };
    await this.open();
    find(POST).click();
    await this.untilDone(ERROR);
    const critique = this.saved.pop();
    assert.true(critique.raw.includes("A quiet frame."));

    await this.open({
      editingPost: {
        id: 3,
        raw: critique.raw,
        npn_visual_notes: critique.visual_notes,
      },
    });
    assert
      .dom(`${WORKSPACE}__version-button.is-selected`)
      .includesText("Original", "the notes were on this version");
    find(POST).click();
    await this.untilDone(ERROR);
    assert.true(this.saved.pop().raw.includes("A quiet frame."));
  });
});
