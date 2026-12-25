import { getOwner } from "@ember/owner";
import {
  click,
  fillIn,
  find,
  render,
  settled,
  triggerKeyEvent,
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

  module("in the rich editor", function (innerHooks) {
    const RICH_TEXT = `${WORKSPACE} .ProseMirror`;
    const PILLS = `${WORKSPACE}__image-picker-pill`;
    const OVERALL = `${TABS}:first-child`;
    const NOTES = `${TABS}:last-child`;

    innerHooks.beforeEach(function () {
      Object.assign(getOwner(this).lookup("service:site-settings"), {
        rich_editor: true,
        npn_critique_reply_rich_editor_experiment: true,
        authorized_extensions: "*",
      });
      getOwner(this).lookup("service:current-user").set("user_option", {
        composition_mode: 1,
      });
      this.draft = {
        schema_version: 2,
        selected_image_version_key: "original",
        overall_critique_text: "There is 1 thing I love.",
        image_notes_by_image: { 0: "A quiet frame." },
      };
      // The rich editor gives up on a picture after 30 seconds, in every test
      // that is running by then.
      this.clock = sinon.useFakeTimers({
        toFake: ["setTimeout", "clearTimeout", "Date"],
        shouldAdvanceTime: true,
      });

      // The rich editor reads the pictures of a pasted page like this.
      const { fetch } = window;
      sinon.stub(window, "fetch").callsFake((address, ...options) =>
        String(address).startsWith("data:")
          ? Promise.resolve(this.reading).then(
              () => new Response(new Blob([address], { type: "image/png" }))
            )
          : fetch(address, ...options)
      );
      // The uploads that wait for an answer, by what is in the file.
      this.uploads = new Map();
      pretender.post("/uploads.json", async ({ requestBody }) => {
        const contents = await requestBody.get("file").text();
        return new Promise((resolve) => this.uploads.set(contents, resolve));
      });

      this.openRich = async (model) => {
        await this.open(model);
        await waitFor(RICH_TEXT, { timeout: 5000 });
      };
      this.send = (dataTransfer) =>
        find(RICH_TEXT).lastElementChild.dispatchEvent(
          new ClipboardEvent("paste", {
            bubbles: true,
            cancelable: true,
            clipboardData: dataTransfer,
          })
        );
      const dataAddress = (name) =>
        name.startsWith("data:")
          ? name
          : `data:image/png;base64,${btoa(name)}`;
      // A copied page that has the name of each picture before it.
      this.pastePage = (...names) => {
        const page = names.map(
          (name) => `<p>${name}: <img src="${dataAddress(name)}"></p>`
        );
        const dataTransfer = new DataTransfer();
        dataTransfer.setData("text/html", page.join(""));
        dataTransfer.setData("text/plain", names.join(" "));
        this.send(dataTransfer);
      };
      this.pasteSlowPage = async (...names) => {
        this.pastePage(...names);
        await waitUntil(() =>
          names.every((name) => this.uploads.has(dataAddress(name)))
        );
      };
      this.answer = async (name, answer) => {
        const upload = {
          ...UPLOAD,
          url: `${PHOTO}?${name}`,
          short_url: `upload://${name}.png`,
        };
        this.uploads.get(dataAddress(name))(answer ?? response(upload));
        await new Promise((resolve) => setTimeout(resolve, 50));
      };
      this.refuse = (name) =>
        this.answer(name, response(422, { errors: ["Too large."] }));
      this.write = (words) => {
        find(RICH_TEXT).focus();
        document.execCommand("insertText", false, words);
      };
      this.undo = () =>
        triggerKeyEvent(RICH_TEXT, "keydown", "Z", { ctrlKey: true });
      this.post = async () => {
        await click(POST);
        await this.untilDone(ERROR);
        return this.saved.at(-1)?.raw;
      };
    });

    innerHooks.afterEach(async function () {
      // A timer that is left on this clock would never come.
      await settled();
      this.clock.restore();
    });

    test("a photograph with brackets in its name", async function (assert) {
      await this.openRich();
      const name = "reeds (1).jpg";
      const dataTransfer = new DataTransfer();
      dataTransfer.items.add(createFile(name, "image/jpeg"));
      this.send(dataTransfer);
      await waitUntil(() => this.uploads.size);
      await click(NOTES);
      const [arrive] = this.uploads.values();
      arrive(response({ ...UPLOAD, original_filename: name }));
      await settled();
      assert.true(
        (await this.post()).includes(
          "![reeds (1)|690x460](upload://reeds.jpeg)"
        )
      );
    });

    test("pictures of a pasted page arrive in another order, behind another text", async function (assert) {
      await this.openRich();
      await this.pasteSlowPage("reeds", "pond", "mist");
      await click(NOTES);
      for (const name of ["mist", "reeds", "pond"]) {
        await this.answer(name);
      }
      const raw = await this.post();
      assert.true(raw.includes("reeds: ![image](upload://reeds.png)"));
      assert.true(raw.includes("pond: ![image](upload://pond.png)"));
      assert.true(raw.includes("mist: ![image](upload://mist.png)"));
    });

    test("a picture of a pasted page arrives after the critic went there and back", async function (assert) {
      await this.openRich();
      await this.pasteSlowPage("reeds", "pond");
      await click(NOTES);
      await click(OVERALL);
      await waitFor(RICH_TEXT);
      this.write("Look");
      await this.answer("pond");
      this.write("There");
      await this.answer("reeds");
      const raw = await this.post();
      assert.true(raw.includes("reeds: ![image](upload://reeds.png)"));
      assert.true(raw.includes("pond: ![image](upload://pond.png)"));
      assert.true(raw.includes("LookThere"), "the cursor stayed");
    });

    test("a picture of a pasted page stays with the notes of its image", async function (assert) {
      const photograph = (index) => ({ index, url: PHOTO });
      this.draft = {
        ...this.draft,
        active_writing_context: "image",
        image_notes_by_image: { 0: "Notes one.", 1: "Notes two." },
      };
      await this.openRich({
        metadata: {
          ...METADATA,
          submission_images: [photograph(0), photograph(1)],
        },
      });
      await this.pasteSlowPage("reeds");
      await click(`${PILLS}:nth-of-type(3)`);
      assert.dom(RICH_TEXT).hasText("Notes two.");
      await click(`${PILLS}:nth-of-type(2)`);
      await click(`${PILLS}:nth-of-type(3)`);
      await this.answer("reeds");
      assert.dom(RICH_TEXT).hasText("Notes two.");
      const [one, two] = (await this.post()).split("Notes two.");
      assert.true(one.includes("reeds: ![image](upload://reeds.png)"));
      assert.false(two.includes("reeds"));
    });

    test("pictures of a pasted page take longer than the rich editor waits", async function (assert) {
      await this.openRich();
      await this.pasteSlowPage("reeds", "pond");
      find(POST).click();
      await waitFor(STATUS);
      await this.clock.tickAsync(31000);
      await this.answer("pond");
      await this.answer("reeds");
      await this.untilDone(ERROR);
      const { raw } = this.saved[0];
      assert.true(raw.includes("reeds: ![image](upload://reeds.png)"));
      assert.true(raw.includes("pond: ![image](upload://pond.png)"));
    });

    test("one picture of a pasted page fails while another is slow", async function (assert) {
      await this.openRich();
      await this.pasteSlowPage("reeds", "pond");
      await click(NOTES);
      find(POST).click();
      await waitFor(STATUS);
      await this.refuse("reeds");
      await this.clock.tickAsync(31000);
      await this.answer("pond");
      await this.untilDone(ERROR);
      assert.dom(QUESTION).includesText("Too large.");
      assert.dom(ERROR).includesText("hasn't been posted");
      assert.deepEqual(this.saved, []);

      await click(OK);
      const raw = await this.post();
      assert.true(raw.includes("reeds: [Upload failed]"));
      assert.true(raw.includes("pond: ![image](upload://pond.png)"));
    });

    test("a picture of a pasted page fails in the text on screen", async function (assert) {
      await this.openRich();
      await this.pasteSlowPage("reeds", "pond");
      await this.refuse("reeds");
      assert.dom(RICH_TEXT).includesText("reeds: [Upload failed]");
      await this.answer("pond");
      await click(OK);
      const raw = await this.post();
      assert.true(raw.includes("reeds: \\[Upload failed\\]"));
      assert.true(raw.includes("pond: ![image](upload://pond.png)"));
    });

    test("a deleted picture of a pasted page stays away until undo", async function (assert) {
      await this.openRich();
      await this.pasteSlowPage("reeds");
      await this.clock.tickAsync(1000);
      find(RICH_TEXT).focus();
      document.execCommand("selectAll");
      this.write("The reeds glow.");
      await this.answer("reeds");
      assert.dom(`${RICH_TEXT} img[data-orig-src]`).doesNotExist();
      assert.dom(RICH_TEXT).hasText("The reeds glow.");

      await this.undo();
      assert
        .dom(`${RICH_TEXT} img[data-orig-src="upload://reeds.png"]`)
        .exists({ count: 1 });
      assert.true(
        (await this.post()).includes("reeds: ![image](upload://reeds.png)")
      );
    });

    test("one undo takes a pasted page away with its pictures", async function (assert) {
      await this.openRich();
      find(RICH_TEXT).focus();
      document.execCommand("selectAll");
      // The rich editor hears of the selection a moment later.
      await new Promise((resolve) => setTimeout(resolve, 50));
      await this.pasteSlowPage("reeds", "pond");
      // The editor's undo takes all changes within half a second together.
      await new Promise((resolve) => setTimeout(resolve, 600));
      await this.answer("reeds");
      assert.dom(RICH_TEXT).doesNotIncludeText("I love");
      await this.undo();
      assert.dom(RICH_TEXT).hasText("There is 1 thing I love.");
      await this.answer("pond");
      assert.false((await this.post()).includes("upload://"));
    });

    test("the critic goes to another image before a picture is read", async function (assert) {
      this.draft = { ...this.draft, active_writing_context: "image" };
      await this.openRich({
        metadata: {
          ...METADATA,
          submission_images: [0, 1].map((index) => ({ index, url: PHOTO })),
        },
      });
      let read;
      this.reading = new Promise((resolve) => (read = resolve));
      this.pastePage("reeds");
      await click(`${PILLS}:nth-of-type(3)`);
      read();
      await waitFor(QUESTION);
      await click(OK);
      assert.true((await this.post()).includes("reeds: [Upload failed]"));
    });

    test("a picture that the rich editor can't read", async function (assert) {
      await this.openRich();
      this.reading = new Promise(() => {});
      this.pastePage("reeds");
      await this.post();
      assert.dom(QUESTION).includesText("error uploading image");
      assert.dom(ERROR).includesText("hasn't been posted");
      assert.deepEqual(this.saved, []);
      await click(OK);
      assert.true((await this.post()).includes("reeds: [Upload failed]"));
    });

    test("the critic comes back to a picture that can't be read", async function (assert) {
      await this.openRich();
      this.reading = new Promise(() => {});
      this.pastePage("reeds");
      await click(NOTES);
      await click(OK);
      await click(OVERALL);
      await waitFor(RICH_TEXT);
      this.write("Look. ");
      const raw = await this.post();
      assert.true(raw.includes("Upload failed"));
      assert.false(raw.includes("image"));
    });

    test("words of the critic's own that say [image]", async function (assert) {
      this.draft.overall_critique_text = "I love `[image]` and [image].";
      await this.openRich();
      this.write("Look. ");
      await this.pasteSlowPage("reeds");
      await click(NOTES);
      await this.answer("reeds");
      const raw = await this.post();
      assert.true(raw.includes("`[image]` and \\[image\\]."));
      assert.true(raw.includes("reeds: ![image](upload://reeds.png)"));
    });

    test("no connection when a page is pasted", async function (assert) {
      await this.openRich();
      getOwner(this).lookup("service:session").csrfToken = null;
      let isOffline = true;
      pretender.get("/session/csrf", () =>
        isOffline ? response(503, {}) : response({ csrf: "token" })
      );
      this.pastePage("reeds");
      await waitFor(QUESTION);
      isOffline = false;
      await click(OK);
      assert.dom(RICH_TEXT).includesText("reeds: [Upload failed]");
      assert.false((await this.post()).includes("upload://"));
    });

    test("a picture with brackets in its own data", async function (assert) {
      await this.openRich();
      const drawing = "data:image/svg+xml,%3Csvg fill='rgb(9,9,9)'/%3E";
      this.pastePage(drawing);
      await waitFor(QUESTION);
      await click(OK);
      assert.dom(RICH_TEXT).includesText("[Upload failed]");
      assert.false((await this.post()).includes("upload://"));
    });

    test("the critic leaves a pasted page before its pictures are read", async function (assert) {
      await this.openRich();
      let read;
      this.reading = new Promise((resolve) => (read = resolve));
      this.pastePage("reeds", "pond");
      await click(NOTES);
      read();
      await waitFor(QUESTION);
      assert.dom(QUESTION).includesText("error uploading image");
      await click(OK);
      const raw = await this.post();
      assert.true(raw.includes("reeds: [Upload failed]"));
      assert.true(raw.includes("pond: [Upload failed]"));
      assert.strictEqual(this.uploads.size, 0);
    });

    test("a picture on its way that the critic gave words with brackets", async function (assert) {
      await this.openRich();
      await this.pasteSlowPage("reeds");
      await click(`${WORKSPACE}__format-toggle`);
      await click(`${WORKSPACE} .composer-toggle-switch`);
      await waitFor(TEXT);
      const text = find(TEXT).value.replace("![image]", "![reeds [left]]");
      await fillIn(TEXT, text);
      await click(`${WORKSPACE}__cancel`);
      assert.false(this.drafts.at(-1).overall_critique_text.includes("!["));
      await click(NO);
      await this.refuse("reeds");
      await click(OK);
      assert.true(find(TEXT).value.endsWith("reeds: [Upload failed]"));
    });

    test("the draft has no trace of a picture on its way", async function (assert) {
      await this.openRich();
      await this.pasteSlowPage("reeds");
      await click(`${WORKSPACE}__cancel`);
      const { overall_critique_text } = this.drafts.at(-1);
      assert.true(overall_critique_text.includes("reeds:"));
      assert.false(overall_critique_text.includes("!["));
      await click(NO);
      await this.answer("reeds");
    });

    test("too many pictures on a pasted page", async function (assert) {
      await this.openRich();
      this.pastePage("reeds", "pond", "mist", "frost", "ice", "snow");
      await waitFor(QUESTION);
      await click(OK);
      assert.dom(RICH_TEXT).includesText("reeds: [Upload failed]");
      assert.dom(RICH_TEXT).includesText("snow: [Upload failed]");
      assert.strictEqual(this.uploads.size, 0, "none of them was sent");
      assert.false((await this.post()).includes("upload://"));
    });
  });
});
