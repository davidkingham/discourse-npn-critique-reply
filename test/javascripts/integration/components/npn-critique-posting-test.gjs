import { getOwner } from "@ember/owner";
import {
  click,
  fillIn,
  find,
  render,
  settled,
  triggerEvent,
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
import { i18n } from "discourse-i18n";
import NpnCritiqueReplyModal from "discourse/plugins/discourse-npn-critique-reply/discourse/components/modal/npn-critique-reply-modal";

const WORKSPACE = ".npn-critique-reply-modal";
const TEXT = `${WORKSPACE} textarea`;
const POST = `${WORKSPACE}__post`;
const ERROR = `${WORKSPACE}__inline-message.--error`;
const STATUS = `${WORKSPACE}__inline-message.--status`;
const LAYOUT = `${WORKSPACE}__layout`;
const NOTICE = `${WORKSPACE}__draft-notice`;
const TRY_AGAIN = `${WORKSPACE}__load-work`;
const WITHOUT_VISUAL_NOTES = `${WORKSPACE}__fallback-action`;
const PHOTOGRAPHS = `${WORKSPACE}__image-picker button`;
const RECORDER = ".npn-critique-voice-recorder";
const EXAMPLE = "#npn-critique-reply-processing-example-input";
const EXAMPLE_ERROR = `${WORKSPACE}__processing-example-error`;
const EXAMPLE_RETRY = `${WORKSPACE}__processing-example-retry`;
const EXAMPLE_REMOVE = `${WORKSPACE}__processing-example-remove-kept`;
const QUESTION = ".dialog-body";
const YES = ".dialog-footer .btn-danger";
const NO = ".dialog-footer .btn-default";
const YES_DISCARD = ".dialog-footer .btn-primary";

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
    this.chooseExample = () =>
      triggerEvent(EXAMPLE, "change", {
        files: [new File(["pixels"], "mine.jpg", { type: "image/jpeg" })],
      });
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

  test("the topic has no draft any more once it is posted", async function (assert) {
    let answer;
    pretender.delete(
      "/npn-critique-reply/topics/1/draft.json",
      () => new Promise((resolve) => (answer = resolve))
    );
    const topic = { ...TOPIC, npn_critique_reply_has_draft: true };
    this.draft = { overall_critique_text: "The reeds glow." };
    await this.open({ topic });
    assert.true(topic.npn_critique_reply_has_draft);
    find(POST).click();
    await waitUntil(() => answer);
    assert.false(topic.npn_critique_reply_has_draft);

    // Another draft, before the forum answers.
    topic.npn_critique_reply_has_draft = true;
    answer(response({ success: true }));
    await settled();
    assert.true(topic.npn_critique_reply_has_draft);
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
    assert.dom(`${RECORDER} audio`).exists("the take is still here");

    await click(POST);
    assert.deepEqual(this.saved, [], "nor by the next press");
    pretender.post("/uploads.json", () =>
      response({ id: 7, url: "/uploads/take.webm", short_url: "upload://take" })
    );
    find(POST).click();
    await this.untilDone(ERROR);
    assert.true(this.saved[0].raw.includes("upload://take"));
  });

  test("a take that couldn't be uploaded can be sent again, or removed", async function (assert) {
    const works = () =>
      response({ id: 7, url: "/uploads/take.webm", short_url: "upload://take" });
    const retry = `${RECORDER}__retry`;
    await this.open();
    await fillIn(TEXT, "The reeds glow.");

    // Again, and then it is an ordinary recording.
    pretender.post("/uploads.json", serverError);
    await this.record();
    await click(`${RECORDER}__stop`);
    await click(retry);
    assert.dom(`${RECORDER}__error`).exists("it failed once more");
    pretender.post("/uploads.json", works);
    await click(retry);
    assert.dom(retry).doesNotExist();
    assert.dom(`${RECORDER}__error`).doesNotExist();
    assert.dom(`${RECORDER}__rerecord`).exists();

    // The recording from before is back when a later one is removed.
    pretender.post("/uploads.json", serverError);
    await click(`${RECORDER}__rerecord`);
    await click(await waitFor(`${RECORDER}__stop`));
    assert.dom(retry).exists();
    await click(`${RECORDER}__remove`);
    assert.dom(retry).doesNotExist();
    assert.dom(`${RECORDER}__error`).doesNotExist();
    assert.dom(`${RECORDER}__rerecord`).exists();

    find(POST).click();
    await this.untilDone(ERROR);
    assert.true(this.saved[0].raw.includes("upload://take"));
  });

  test("a take that couldn't be uploaded goes with the draft", async function (assert) {
    pretender.post("/uploads.json", serverError);
    this.draft = { overall_critique_text: "The reeds glow." };
    await this.open();
    await this.record();
    await click(`${RECORDER}__stop`);
    await click(`${WORKSPACE}__cancel`);
    assert.dom(QUESTION).exists("closing asks about it");
    await click(NO);

    await click(`${WORKSPACE}__discard-draft`);
    await click(YES_DISCARD);
    assert.dom(`${RECORDER} audio`).doesNotExist();
    assert.dom(`${RECORDER}__record`).exists();
  });

  test("posting while the example uploads includes it", async function (assert) {
    let arrive;
    pretender.post(
      "/uploads.json",
      () => new Promise((resolve) => (arrive = resolve))
    );
    await this.open();
    await fillIn(TEXT, "The reeds glow.");
    this.chooseExample();
    await waitUntil(() => arrive);
    find(POST).click();
    await waitFor(STATUS);
    assert.deepEqual(this.saved, [], "the critique waits");

    arrive(response({ url: "/uploads/mine.jpg", short_url: "upload://mine" }));
    await this.untilDone(ERROR);
    assert.dom(WORKSPACE).doesNotExist();
    assert.strictEqual(this.saved.length, 1);
    assert.true(this.saved[0].raw.includes("upload://mine"));
  });

  test("an example that can't be uploaded holds the critique back", async function (assert) {
    let arrive;
    pretender.post(
      "/uploads.json",
      () => new Promise((resolve) => (arrive = resolve))
    );
    await this.open();
    await fillIn(TEXT, "The reeds glow.");
    this.chooseExample();
    await waitUntil(() => arrive);
    find(POST).click();
    await waitFor(STATUS);
    arrive(response(422, { errors: ["Too large."] }));
    await this.untilDone(ERROR);

    assert.dom(ERROR).includesText("hasn't been posted");
    assert.dom(STATUS).doesNotExist();
    assert.deepEqual(this.saved, []);
    assert.dom(TEXT).isEnabled().hasValue("The reeds glow.");
    assert.dom(EXAMPLE_ERROR).hasText("Too large.", "the forum says why");
    assert.dom(EXAMPLE_RETRY).doesNotExist("it would be refused again");

    await click(POST);
    assert.strictEqual(this.saved.length, 1, "the critic has been told");
  });

  test("an example that got no answer stays until it is sent or removed", async function (assert) {
    const works = () =>
      response({ url: "/uploads/mine.jpg", short_url: "upload://mine" });
    pretender.post("/uploads.json", serverError);
    await this.open();
    await fillIn(TEXT, "The reeds glow.");
    await this.chooseExample();
    assert.dom(EXAMPLE_ERROR).exists();
    find(POST).click();
    await this.untilDone(ERROR);
    assert.dom(ERROR).includesText("try again, or remove the example");
    assert.deepEqual(this.saved, [], "nothing goes out without it");

    await click(EXAMPLE_REMOVE);
    assert.dom(EXAMPLE_RETRY).doesNotExist();
    assert.dom(EXAMPLE_ERROR).doesNotExist();
    assert.dom(ERROR).doesNotExist();

    await this.chooseExample();
    pretender.post("/uploads.json", works);
    await click(EXAMPLE_RETRY);
    assert.dom(EXAMPLE_RETRY).doesNotExist();
    assert.dom(EXAMPLE_ERROR).doesNotExist();

    // Post tries again as well.
    pretender.post("/uploads.json", serverError);
    await this.chooseExample();
    pretender.post("/uploads.json", () =>
      response({ url: "/uploads/newer.jpg", short_url: "upload://newer" })
    );
    find(POST).click();
    await this.untilDone(ERROR);
    assert.true(this.saved[0].raw.includes("upload://newer"));
  });

  test("a discarded draft takes the example on its way along", async function (assert) {
    let arrive;
    pretender.post(
      "/uploads.json",
      () => new Promise((resolve) => (arrive = resolve))
    );
    this.draft = { overall_critique_text: "The reeds glow." };
    await this.open();
    this.chooseExample();
    await waitUntil(() => arrive);
    find(`${WORKSPACE}__discard-draft`).click();
    (await waitFor(YES_DISCARD)).click();
    await waitUntil(() => find(TEXT).value === "");
    arrive(response({ url: "/uploads/mine.jpg", short_url: "upload://mine" }));
    await settled();

    await fillIn(TEXT, "Another critique.");
    await click(POST);
    assert.false(this.saved[0].raw.includes("upload://mine"));
  });

  test("a failure from Preview shows its message", async function (assert) {
    pretender.post("/npn-critique-reply/topics/1/replies", () =>
      response(422, { errors: ["Slow down."] })
    );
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

  // The connection drops while the critique is on its way.
  module("an answer that gets lost", function (nested) {
    nested.beforeEach(function () {
      this.presses = [];
      this.asked = [];
      this.deleted = [];
      // What the forum knows, as [status, answer] for each question.
      this.answers = [];
      this.posted = null;
      this.answerPress = serverError;

      pretender.post("/npn-critique-reply/topics/1/replies", (request) => {
        const press = JSON.parse(request.requestBody);
        this.presses.push(press);
        this.posted ??= {
          id: 3,
          post_number: 2,
          url: "/t/reeds/1/2",
          key: press.keys.at(-1),
          text_digest: "sent",
        };
        return this.answerPress();
      });
      pretender.post(
        "/npn-critique-reply/topics/1/replies/settle",
        async (request) => {
          this.asked.push(new URLSearchParams(request.requestBody).getAll("keys[]"));
          return (this.answers.shift() ?? serverError)();
        }
      );
      pretender.delete("/npn-critique-reply/topics/1/draft.json", (request) => {
        this.deleted.push(new URLSearchParams(request.requestBody));
        return response({ success: true, kept: false });
      });
      this.isPosted = () => response({ post: this.posted });
      this.isNotPosted = () => response({ post: null });
      this.write = async (text) => {
        await this.open();
        await fillIn(TEXT, text);
      };
      this.message = (key) =>
        waitUntil(
          () =>
            find(ERROR)?.textContent.includes(
              i18n(`npn_critique_reply.modal.${key}`)
            ),
          { timeout: 5000, timeoutMessage: `no ${key}` }
        );
      this.closed = () => waitUntil(() => !find(WORKSPACE), { timeout: 5000 });
    });

    test("takes the critic to the critique when it was posted", async function (assert) {
      this.answers = [serverError, this.isPosted];
      await this.write("The reeds glow.");
      find(POST).click();
      await this.closed();
      await settled();

      assert.true(DiscourseURL.routeTo.calledOnceWith("/t/reeds/1/2"));
      assert.strictEqual(this.presses.length, 1);
      const [{ keys }] = this.presses;
      assert.deepEqual(this.asked, [keys, keys]);
      assert.strictEqual(this.deleted[0].getAll("keys[]")[0], keys[0]);
    });

    test("says so when it wasn't posted, and keeps the words", async function (assert) {
      this.answers = [this.isNotPosted];
      await this.write("The reeds glow.");
      find(POST).click();
      await this.message("not_posted");
      await settled();

      assert.true(DiscourseURL.routeTo.notCalled);
      assert.dom(TEXT).isEnabled().hasValue("The reeds glow.");
      assert.deepEqual(this.deleted, []);

      this.answerPress = () => response({ post: this.posted });
      await click(POST);
      assert.dom(WORKSPACE).doesNotExist();
      const [first, second] = this.presses;
      assert.deepEqual(second.keys.slice(0, -1), first.keys);
    });

    test("claims nothing while the forum doesn't answer", async function (assert) {
      const nonsense = () => response({});
      this.answers = Array(30).fill(nonsense);
      await this.write("The reeds glow.");
      find(POST).click();
      await waitUntil(() => this.asked.length > 1);
      assert.dom(TEXT).isDisabled("no words are written that wouldn't go out");
      await this.message("post_unknown");
      await settled();

      assert.dom(TEXT).isEnabled().hasValue("The reeds glow.");
      assert.dom(POST).isEnabled();
      this.answers = [this.isPosted];
      await this.closed();
      assert.true(DiscourseURL.routeTo.calledOnceWith("/t/reeds/1/2"));
    });

    test("doesn't leave when there are more words by now", async function (assert) {
      await this.write("The reeds glow.");
      find(POST).click();
      await this.message("post_unknown");
      await settled();
      await fillIn(TEXT, "The reeds glow softly.");
      this.answers = [this.isPosted];
      await this.message("already_posted");
      await settled();

      assert.true(DiscourseURL.routeTo.notCalled);
      assert.dom(TEXT).hasValue("The reeds glow softly.");
      assert
        .dom(POST)
        .hasText(i18n("npn_critique_reply.modal.update_critique"));

      await click(POST);
      assert.dom(WORKSPACE).doesNotExist();
      assert.strictEqual(this.presses.length, 1, "it isn't posted again");
      const [update] = this.saved;
      assert.true(update.raw.includes("The reeds glow softly."));
      assert.strictEqual(update.text_digest, "sent");
      assert.strictEqual(update.keys[0], this.presses[0].keys[0]);
    });

    test("doesn't leave in the middle of a take", async function (assert) {
      await this.write("The reeds glow.");
      find(POST).click();
      await this.message("post_unknown");
      await settled();
      await this.record();
      this.answers = [this.isPosted];
      await this.message("already_posted");
      assert.dom(`${RECORDER}__stop`).exists();
    });

    test("another press ends the search and finds the critique", async function (assert) {
      await this.write("The reeds glow.");
      find(POST).click();
      await this.message("post_unknown");
      await settled();

      await fillIn(TEXT, "The reeds glow softly.");
      this.answerPress = () =>
        response(409, { errors: ["Already there."], post: this.posted });
      await click(POST);
      await this.message("already_posted");
      const asked = this.asked.length;
      await new Promise((resolve) => setTimeout(resolve, 60));
      assert.strictEqual(this.asked.length, asked);
      assert.dom(TEXT).hasValue("The reeds glow softly.");
    });

    test("a press without the visual notes isn't taken for one with them", async function (assert) {
      pretender.post("/uploads.json", serverError);
      this.draft = {
        schema_version: 2,
        version: "the-draft-key.2",
        keys: ["the-draft-key"],
        overall_critique_text: "The reeds glow.",
        annotations_by_image: { 0: [PIN] },
      };
      await this.open();
      find(POST).click();
      await this.untilDone(WITHOUT_VISUAL_NOTES);
      find(WITHOUT_VISUAL_NOTES).click();
      await this.message("post_unknown");
      await settled();
      assert.deepEqual(this.presses[0].draft, {
        version: "the-draft-key.2",
        keys: ["the-draft-key"],
      });

      pretender.post("/uploads.json", () =>
        response({ id: 7, url: "/uploads/notes.jpg", short_url: "upload://n" })
      );
      this.answerPress = () =>
        response(409, { errors: ["Already there."], post: this.posted });
      find(POST).click();
      await this.message("already_posted");
      assert.dom(WORKSPACE).exists("the notes aren't in the post");
    });

    test("another press that fails doesn't end the search", async function (assert) {
      await this.write("The reeds glow.");
      find(POST).click();
      await this.message("post_unknown");
      await settled();
      this.answerPress = () => response(429, { errors: ["Slow down."] });
      await click(POST);
      assert.dom(ERROR).includesText("Slow down.");
      assert
        .dom(ERROR)
        .includesText(i18n("npn_critique_reply.modal.post_unknown"));

      this.answers = [this.isNotPosted];
      const unknown = i18n("npn_critique_reply.modal.post_unknown");
      await waitUntil(() => !find(ERROR).textContent.includes(unknown));
      assert.dom(ERROR).includesText("Slow down.");

      this.answerPress = serverError;
      find(POST).click();
      await this.message("post_unknown");
      await settled();
      this.answerPress = () => response(429, { errors: ["Slow down."] });
      await click(POST);
      this.answers = [this.isPosted];
      await this.closed();
      assert.true(DiscourseURL.routeTo.calledOnceWith("/t/reeds/1/2"));
    });

    for (const [how, button] of [
      ["minimizing", `${WORKSPACE}__minimize`],
      ["closing", ".modal-close"],
    ]) {
      test(`${how} while it isn't known finds the critique as well`, async function (assert) {
        pretender.put("/npn-critique-reply/topics/1/draft.json", () =>
          response({ draft: { posted: this.posted } })
        );
        this.draft = { overall_critique_text: "The reeds glow." };
        await this.open();
        find(POST).click();
        await this.message("post_unknown");
        await settled();
        await click(button);
        await this.closed();
        assert.strictEqual(this.deleted.length, 1);
        assert.false(
          getOwner(this).lookup("service:npn-critique-workspace").active,
          "there is no draft to resume"
        );
      });
    }

    test("discarding ends the search and takes the message along", async function (assert) {
      this.draft = {
        schema_version: 2,
        overall_critique_text: "The reeds glow.",
      };
      await this.open();
      find(POST).click();
      await this.message("post_unknown");
      await settled();
      getOwner(this)
        .lookup("service:dialog")
        .confirm = ({ didConfirm }) => didConfirm();
      await click(`${WORKSPACE}__discard-draft`);
      assert.dom(ERROR).doesNotExist();
      assert.dom(TEXT).hasValue("");
      const asked = this.asked.length;
      await new Promise((resolve) => setTimeout(resolve, 60));
      assert.strictEqual(this.asked.length, asked);

      await fillIn(TEXT, "Another critique.");
      this.answerPress = () => response({ post: this.posted });
      await click(POST);
      const [first, second] = this.presses;
      assert.false(second.keys.includes(first.keys[0]));
    });

    test("words that are being discarded can't be posted", async function (assert) {
      this.draft = {
        schema_version: 2,
        overall_critique_text: "The reeds glow.",
      };
      await this.open();
      let deleted;
      pretender.delete(
        "/npn-critique-reply/topics/1/draft.json",
        () => new Promise((resolve) => (deleted = resolve))
      );
      getOwner(this)
        .lookup("service:dialog")
        .confirm = ({ didConfirm }) => didConfirm();
      find(`${WORKSPACE}__discard-draft`).click();
      await waitUntil(() => deleted);
      find(POST).click();
      deleted(response({ success: true, kept: false }));
      await settled();
      assert.strictEqual(this.presses.length, 0);
      assert.dom(TEXT).isEnabled().hasValue("");
    });

    test("doesn't leave when an update may have replaced the words", async function (assert) {
      pretender.put("/npn-critique-reply/posts/3/critique", serverError);
      await this.write("The reeds glow.");
      find(POST).click();
      await this.message("post_unknown");
      await settled();
      await fillIn(TEXT, "The reeds glow softly.");
      this.answers = [this.isPosted];
      await this.message("already_posted");
      await click(POST);
      await this.message("update_unknown");

      let draft;
      pretender.put("/npn-critique-reply/topics/1/draft.json", (request) => {
        draft = JSON.parse(request.requestBody).draft;
        return response({ draft });
      });
      await fillIn(TEXT, "The reeds glow.");
      await waitUntil(() => draft, { timeout: 5000 });
      assert.false(draft.version.startsWith(this.presses[0].keys[0]));
    });

    test("an update says that it may be lost", async function (assert) {
      pretender.put("/npn-critique-reply/posts/3/critique", serverError);
      await this.open({
        editingPost: {
          id: 3,
          raw: "The reeds glow.",
          npn_visual_notes: {
            schema_version: 2,
            overall_critique_text: "The reeds glow.",
          },
        },
      });
      await fillIn(TEXT, "The reeds glow softly.");
      await click(POST);
      await this.message("update_unknown");
      assert.deepEqual(this.asked, []);
      assert.dom(TEXT).isEnabled().hasValue("The reeds glow softly.");
    });
  });
});
