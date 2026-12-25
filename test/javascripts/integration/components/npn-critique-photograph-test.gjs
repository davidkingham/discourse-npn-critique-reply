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
import escapeRegExp from "discourse/lib/escape-regexp";
import DiscourseURL from "discourse/lib/url";
import { setupRenderingTest } from "discourse/tests/helpers/component-test";
import pretender, { response } from "discourse/tests/helpers/create-pretender";
import { createFile, paste } from "discourse/tests/helpers/qunit-helpers";
import NpnCritiqueReplyModal from "discourse/plugins/discourse-npn-critique-reply/discourse/components/modal/npn-critique-reply-modal";
import { SILENCE_MS } from "discourse/plugins/discourse-npn-critique-reply/discourse/lib/npn-critique-reply-silence";

const WORKSPACE = ".npn-critique-reply-modal";
const TEXT = `${WORKSPACE} textarea`;
const POST = `${WORKSPACE}__post`;
const PREVIEW = `${WORKSPACE}__preview-button`;
const ERROR = `${WORKSPACE}__inline-message.--error`;
const STATUS = `${WORKSPACE}__inline-message.--status`;
const TABS = `${WORKSPACE}__context-tab`;
const QUESTION = ".dialog-body";
const OK = ".dialog-footer .btn-primary";
const NO = ".dialog-footer .btn-default";

const PHOTO = "/images/d-logo-sketch.png";
const METADATA = {
  image_versions: {
    default_key: "original",
    versions: [{ key: "original", kind: "original", url: PHOTO }],
  },
};
const TOPIC = {
  id: 1,
  user_id: 2,
  title: "Frosted reeds",
  npn_critique_reply: METADATA,
  details: { can_create_post: true },
};
const PIN = { id: "p1", kind: "pin", number: 1, x_pct: 40, y_pct: 40 };
const MARKDOWN = "![reeds|690x460](upload://reeds.jpeg)";
const UPLOAD = {
  id: 7,
  url: PHOTO,
  short_url: "upload://reeds.jpeg",
  original_filename: "reeds.jpg",
  width: 1380,
  height: 920,
  thumbnail_width: 690,
  thumbnail_height: 460,
  extension: "jpeg",
};

module("Integration | Component | npn critique | photograph", function (hooks) {
  setupRenderingTest(hooks);

  hooks.beforeEach(function () {
    Object.assign(getOwner(this).lookup("service:site-settings"), {
      npn_critique_reply_enabled: true,
      npn_critique_reply_enabled_category_ids: "",
      npn_critique_reply_visual_notes_enabled: true,
      npn_critique_reply_server_drafts_enabled: true,
      authorized_extensions: "jpg|jpeg|png",
      simultaneous_uploads: 5,
    });
    getOwner(this)
      .lookup("service:current-user")
      .set("can_embed_media", true);
    sinon.stub(DiscourseURL, "routeTo");

    this.saved = [];
    this.drafts = [];
    const save = (request) => {
      this.saved.push(JSON.parse(request.requestBody));
      return response({ post: { post_number: 2, url: "/t/reeds/1/2" } });
    };
    pretender.post("/npn-critique-reply/topics/1/replies", save);
    pretender.put("/npn-critique-reply/posts/3/critique", save);
    pretender.get("/npn-critique-reply/topics/1/draft.json", () =>
      response({ draft: this.draft ?? null })
    );
    pretender.put("/npn-critique-reply/topics/1/draft.json", (request) => {
      this.drafts.push(JSON.parse(request.requestBody).draft);
      return response({ success: true });
    });
    pretender.delete("/npn-critique-reply/topics/1/draft.json", () =>
      response({ success: true })
    );

    // Each upload is answered by calling the next function in here.
    this.arrivals = [];
    pretender.post(
      "/uploads.json",
      () => new Promise((resolve) => this.arrivals.push(resolve))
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

    this.paste = (name = "reeds.jpg") => {
      const file = createFile(name, "image/jpeg");
      return paste(TEXT, "", { types: ["Files"], files: [file] });
    };
    this.pasteSlowly = async (name) => {
      const count = this.arrivals.length;
      this.paste(name);
      await waitUntil(() => this.arrivals.length > count);
    };
    this.arrive = (answer = response(UPLOAD)) => this.arrivals.shift()(answer);
    this.textHas = (words) =>
      waitUntil(() => find(TEXT)?.value.includes(words));
    this.untilDone = async (selector) => {
      await waitUntil(() => find(selector) || !find(WORKSPACE), {
        timeout: 5000,
      });
      await settled();
    };
  });

  test("a pasted photograph is in the critique", async function (assert) {
    await this.open();
    await fillIn(TEXT, "The reeds glow.");
    await this.pasteSlowly();
    assert.dom(TEXT).includesValue("[Uploading: reeds.jpg…]()");

    this.arrive();
    await this.textHas(MARKDOWN);
    assert.dom(TEXT).doesNotIncludeValue("Uploading");

    await click(POST);
    assert.strictEqual(this.saved.length, 1);
    assert.true(this.saved[0].raw.includes("The reeds glow."));
    assert.true(this.saved[0].raw.includes(MARKDOWN));
  });

  test("a dropped photograph is in the critique", async function (assert) {
    await this.open();
    const dataTransfer = new DataTransfer();
    dataTransfer.items.add(createFile("reeds.jpg", "image/jpeg"));
    find(TEXT).dispatchEvent(
      new DragEvent("drop", { bubbles: true, cancelable: true, dataTransfer })
    );
    await waitUntil(() => this.arrivals.length);
    this.arrive();
    await this.textHas(MARKDOWN);
    assert.dom(TEXT).doesNotIncludeValue("Uploading");
  });

  test("posting while a photograph uploads waits for it", async function (assert) {
    await this.open();
    await fillIn(TEXT, "The reeds glow.");
    await this.pasteSlowly();
    find(POST).click();
    await waitFor(STATUS);
    assert.dom(STATUS).includesText("Uploading your photograph");
    assert.deepEqual(this.saved, [], "the critique waits");

    this.arrive();
    await this.untilDone(ERROR);
    assert.dom(WORKSPACE).doesNotExist();
    assert.strictEqual(this.saved.length, 1);
    assert.true(this.saved[0].raw.includes(MARKDOWN));
    assert.false(this.saved[0].raw.includes("Uploading"));
  });

  test("a photograph that can't be uploaded holds the critique back", async function (assert) {
    await this.open();
    await fillIn(TEXT, "The reeds glow.");
    await this.pasteSlowly();
    find(POST).click();
    await waitFor(STATUS);
    this.arrive(response(422, { errors: ["This photograph is too large."] }));
    await this.untilDone(ERROR);

    assert.dom(QUESTION).includesText("too large", "Discourse says why");
    assert.dom(ERROR).includesText("hasn't been posted");
    assert.dom(STATUS).doesNotExist();
    assert.deepEqual(this.saved, []);
    assert.dom(TEXT).isEnabled().doesNotIncludeValue("Uploading");

    await click(OK);
    await click(POST);
    assert.strictEqual(this.saved.length, 1, "the critic has been told");
    assert.strictEqual(this.saved[0].raw.trim(), "The reeds glow.");
  });

  test("a photograph is given up when the connection falls silent", async function (assert) {
    await this.open();
    await fillIn(TEXT, "The reeds glow.");
    const clock = sinon.useFakeTimers({
      toFake: ["setTimeout", "clearTimeout", "Date"],
      shouldAdvanceTime: true,
    });
    try {
      await this.pasteSlowly();
      click(POST);
      await waitFor(STATUS);
      await clock.tickAsync(SILENCE_MS - 1000);
      assert.dom(QUESTION).doesNotExist();
      await clock.tickAsync(SILENCE_MS);
    } finally {
      clock.restore();
    }
    await waitFor(QUESTION);
    await waitFor(ERROR);
    assert.strictEqual(find(TEXT).value.trim(), "The reeds glow.");
    assert.strictEqual(this.saved.length, 0);
  });

  test("a file that isn't allowed leaves the text as it was", async function (assert) {
    await this.open();
    await fillIn(TEXT, "The reeds glow.");
    await this.paste("reeds.exe");
    assert.dom(QUESTION).includesText("not authorized");
    assert.dom(TEXT).hasValue("The reeds glow.");
    assert.deepEqual(this.arrivals, []);
  });

  test("a member who may not add photographs is told so", async function (assert) {
    getOwner(this)
      .lookup("service:current-user")
      .set("can_embed_media", false);
    await this.open();
    await fillIn(TEXT, "The reeds glow.");
    await this.paste();
    assert.dom(QUESTION).exists();
    assert.dom(TEXT).hasValue("The reeds glow.");
    assert.deepEqual(this.arrivals, []);
  });

  test("closing while a photograph uploads asks, and the draft has no trace of it", async function (assert) {
    await this.open();
    await fillIn(TEXT, "The reeds glow.");
    await this.pasteSlowly();
    await click(`${WORKSPACE}__cancel`);
    assert.dom(QUESTION).exists();
    assert.true(
      this.drafts.every(
        ({ overall_critique_text }) =>
          !overall_critique_text.includes("Uploading")
      )
    );

    await click(NO);
    this.arrive();
    await this.textHas(MARKDOWN);
    await click(`${WORKSPACE}__cancel`);
    assert.dom(WORKSPACE).doesNotExist();
    assert.true(this.drafts.pop().overall_critique_text.includes(MARKDOWN));
  });

  test("the preview waits for a photograph", async function (assert) {
    await this.open();
    await fillIn(TEXT, "The reeds glow.");
    await this.pasteSlowly();
    find(PREVIEW).click();
    await waitUntil(() => find(PREVIEW).classList.contains("is-loading"));
    this.arrive();
    await waitFor("#npn-critique-reply-preview-heading", { timeout: 5000 });
    await settled();
    await click(POST);
    assert.true(this.saved[0].raw.includes(MARKDOWN));
  });

  test("a photograph stays with the text it was added to", async function (assert) {
    this.draft = {
      schema_version: 2,
      selected_image_version_key: "original",
      overall_critique_text: "The reeds glow.",
      image_notes_by_image: { 0: "A quiet frame." },
      annotations: [PIN],
    };
    await this.open();
    await this.pasteSlowly();
    await click(`${TABS}:last-child`);
    assert.dom(TEXT).hasValue("A quiet frame.");
    this.arrive();
    await waitUntil(() => !this.arrivals.length);
    await settled();
    assert.dom(TEXT).hasValue("A quiet frame.");

    await click(`${TABS}:first-child`);
    await this.textHas(MARKDOWN);
    assert.dom(TEXT).doesNotIncludeValue("Uploading");
  });

  test("two photographs with the same name each stay in their own text", async function (assert) {
    this.draft = {
      schema_version: 2,
      selected_image_version_key: "original",
      image_notes_by_image: { 0: "A quiet frame." },
      annotations: [PIN],
    };
    await this.open();
    await this.pasteSlowly();
    await click(`${TABS}:last-child`);
    await this.pasteSlowly();
    this.arrive();
    await settled();
    assert.dom(TEXT).includesValue("Uploading");
    this.arrive(response({ ...UPLOAD, short_url: "upload://pond.jpeg" }));
    await this.textHas("upload://pond.jpeg");
    assert.dom(TEXT).doesNotIncludeValue("Uploading");
    assert.dom(TEXT).doesNotIncludeValue(MARKDOWN);

    await click(`${TABS}:first-child`);
    assert.dom(TEXT).hasValue(new RegExp(`^${escapeRegExp(MARKDOWN)}\\s*$`));
  });

  test("a deleted photograph takes no other one's place", async function (assert) {
    await this.open();
    await this.pasteSlowly();
    const first = find(TEXT).value;
    await this.pasteSlowly();
    await fillIn(TEXT, first);
    const [arrive, arriveDeleted] = this.arrivals;
    arriveDeleted(response({ ...UPLOAD, short_url: "upload://pond.jpeg" }));
    await new Promise((resolve) => setTimeout(resolve, 100));
    assert.dom(TEXT).hasValue(first);
    arrive(response(UPLOAD));
    await this.textHas(MARKDOWN);
    assert.dom(TEXT).doesNotIncludeValue("pond");
  });

  test("too many photographs at once leave nothing half done", async function (assert) {
    await this.open();
    await fillIn(TEXT, "The reeds glow.");
    for (let i = 0; i < 3; i++) {
      await this.pasteSlowly();
    }
    paste(TEXT, "", {
      types: ["Files"],
      files: ["a.jpg", "b.jpg", "c.jpg"].map((name) =>
        createFile(name, "image/jpeg")
      ),
    });
    await waitFor(QUESTION);
    await waitUntil(() => !find(TEXT).value.includes("Uploading"));
    assert.strictEqual(find(TEXT).value.trim(), "The reeds glow.");
  });

  test("a photograph that was deleted while it uploads stays away", async function (assert) {
    await this.open();
    await this.pasteSlowly();
    await fillIn(TEXT, "The reeds glow.");
    this.arrive();
    await settled();
    await click(POST);
    assert.strictEqual(this.saved[0].raw.trim(), "The reeds glow.");
  });

  test("a discarded draft takes a photograph on its way along", async function (assert) {
    this.draft = { overall_critique_text: "The reeds glow." };
    await this.open();
    await this.pasteSlowly();
    await click(`${WORKSPACE}__discard-draft`);
    await click(OK);
    this.arrive();
    await settled();
    assert.dom(TEXT).hasValue("");
  });

  test("correcting a critique keeps a voice note out of its text", async function (assert) {
    pretender.get("/posts/3.json", () =>
      response({
        raw: "The reeds glow.\n\n![Voice critique|audio](upload://voice.m4a)\n\nProcessing example based on the original image:\n\n![processing example](upload://mine.jpeg)",
      })
    );
    await this.open({
      editingPost: { id: 3, npn_processing_example: { upload_id: 8 } },
    });
    assert.dom(TEXT).hasValue("The reeds glow.");
  });

  test("correcting a critique keeps the photographs in its text", async function (assert) {
    const EXAMPLE = "![processing example](upload://mine.jpeg)";
    pretender.get("/posts/3.json", () =>
      response({
        raw: `Processing example based on the original image:\n\n${EXAMPLE}\n\nThe reeds glow.\n\n${MARKDOWN}\n\nLike this.`,
      })
    );
    await this.open({
      topic: {
        ...TOPIC,
        npn_critique_reply: { ...METADATA, processing_examples_allowed: true },
      },
      editingPost: { id: 3, npn_processing_example: { upload_id: 8 } },
    });
    assert
      .dom(TEXT)
      .hasValue(`The reeds glow.\n\n${MARKDOWN}\n\nLike this.`);
  });
});
