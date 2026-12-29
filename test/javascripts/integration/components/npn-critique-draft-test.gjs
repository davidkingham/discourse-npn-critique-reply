import { getOwner } from "@ember/owner";
import {
  click,
  fillIn,
  find,
  render,
  select,
  settled,
  triggerKeyEvent,
  waitFor,
  waitUntil,
} from "@ember/test-helpers";
import { module, test } from "qunit";
import ModalContainer from "discourse/components/modal-container";
import DialogHolder from "discourse/dialog-holder/components/dialog-holder";
import { setupRenderingTest } from "discourse/tests/helpers/component-test";
import pretender, { response } from "discourse/tests/helpers/create-pretender";
import { i18n } from "discourse-i18n";
import NpnCritiqueReplyModal from "discourse/plugins/discourse-npn-critique-reply/discourse/components/modal/npn-critique-reply-modal";

const WORKSPACE = ".npn-critique-reply-modal";
const TEXT = `${WORKSPACE} textarea`;
const LAYOUT = `${WORKSPACE}__layout`;
const POST = `${WORKSPACE}__post`;
const NOTICE = `${WORKSPACE}__draft-notice`;
const IMAGE = ".npn-critique-image-reference__img";
const LOADING = `${WORKSPACE}__loading`;
const IMAGE_TOOLS = `${WORKSPACE}__left-pane`;
const RICH_TEXT = `${WORKSPACE} .ProseMirror`;
const MINIMIZE = `${WORKSPACE}__minimize`;
const ERROR = `${WORKSPACE}__inline-message.--error`;
const TRY_AGAIN = `${WORKSPACE}__load-work`;
const START_FRESH = `${WORKSPACE}__start-fresh`;
const CLOSE = `${WORKSPACE} .modal-close`;
const QUESTION = ".dialog-body";
const YES = ".dialog-footer .btn-danger";
const STAY = ".dialog-footer .btn-default";
const URL = "/npn-critique-reply/topics/1/draft.json";
const VIEW_URL = "/npn-critique-reply/topics/1/draft/view.json";

const PHOTO = "/images/d-logo-sketch.png";
const METADATA = {
  image_versions: {
    default_key: "original",
    versions: [{ key: "original", kind: "original", url: PHOTO }],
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
const serverError = () => response(500, {});
const OLD_DRAFT = { overall_critique_text: "The reeds glow." };

// What the browser reports when a request never gets through.
function loseConnection(request) {
  setTimeout(() => request.abort());
  return new Promise(() => {});
}

module("Integration | Component | npn critique | draft", function (hooks) {
  setupRenderingTest(hooks);

  hooks.beforeEach(function () {
    Object.assign(getOwner(this).lookup("service:site-settings"), {
      npn_critique_reply_enabled: true,
      npn_critique_reply_enabled_category_ids: "",
      npn_critique_reply_visual_notes_enabled: true,
      npn_critique_reply_server_drafts_enabled: true,
    });

    this.failure = null;
    this.draft = OLD_DRAFT;
    this.saved = [];
    pretender.get(URL, (request) =>
      this.failure
        ? this.failure(request)
        : response({ draft: this.draft })
    );
    pretender.put(URL, (request) => {
      this.saved.push(JSON.parse(request.requestBody).draft);
      return response({ success: true });
    });

    // The check for a saved draft gets no answer until this is called.
    this.holdAnswer = () => {
      let answer;
      this.failure = () => new Promise((resolve) => (answer = resolve));
      return () => {
        this.failure = null;
        answer(response({ draft: this.draft }));
      };
    };

    this.show = async (model) => {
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
    };
    this.open = async (model) => {
      await this.show(model);
      await settled();
    };
  });

  test("a draft that can't be loaded is kept, and can be loaded again", async function (assert) {
    this.failure = serverError;
    await this.open();
    assert.dom(NOTICE).exists("the critic is told");
    assert.dom(IMAGE_TOOLS).hasAttribute("inert");
    assert.dom(POST).isDisabled();
    await click(CLOSE);
    assert.dom(QUESTION).doesNotExist();
    assert.dom(WORKSPACE).doesNotExist("there is nothing to lose");

    await this.open();
    this.failure = loseConnection;
    await click(TRY_AGAIN);
    assert.dom(NOTICE).exists("no connection");
    assert.dom(TRY_AGAIN).isEnabled();

    await fillIn(TEXT, "Quiet water.");
    await click(CLOSE);
    assert.dom(QUESTION).exists("new words can't be saved before that");
    await click(STAY);
    assert.deepEqual(this.saved, [], "nothing was saved over the old draft");

    const image = find(IMAGE);
    const editor = find(TEXT);
    this.failure = null;
    await click(TRY_AGAIN);
    assert.dom(NOTICE).doesNotExist();
    assert.notStrictEqual(find(IMAGE), image, "the photograph loads again too");
    assert.strictEqual(find(TEXT), editor, "the editor in use stays");
    assert.dom(TEXT).hasValue("The reeds glow.\n\nQuiet water.").isFocused();
    assert.dom(IMAGE_TOOLS).doesNotHaveAttribute("inert");
    assert.dom(POST).isEnabled();

    await click(CLOSE);
    assert.dom(QUESTION).doesNotExist();
    assert.strictEqual(
      this.saved.at(-1).overall_critique_text,
      "The reeds glow.\n\nQuiet water."
    );
  });

  test("starting fresh replaces the old draft with the first save", async function (assert) {
    this.failure = serverError;
    await this.open();
    await click(START_FRESH);
    assert.dom(NOTICE).doesNotExist();
    assert.dom(TEXT).hasValue("").isFocused();
    await click(CLOSE);
    assert.deepEqual(this.saved, [], "an empty start changes nothing");

    await this.open();
    await fillIn(TEXT, "Quiet water.");
    await click(START_FRESH);
    assert.dom(TEXT).hasValue("Quiet water.", "what is written stays");
    await click(CLOSE);
    assert.strictEqual(
      this.saved.at(-1).overall_critique_text,
      "Quiet water."
    );
  });

  test("reads aloud the saves that a critic needs to hear of", async function (assert) {
    let answer = () => response({ success: true });
    pretender.put(URL, () => answer());
    // One that is taken up again: its saves are no less news.
    await this.open();

    let before = 0;
    const heard = () =>
      getOwner(this)
        .lookup("service:a11y")
        .announcementHistory.slice(before)
        .map(({ text }) => text);
    const words = (status) =>
      i18n(`npn_critique_reply.modal.drafts.status_${status}`);
    const write = async (text, status) => {
      before += heard().length;
      await fillIn(TEXT, text);
      window.dispatchEvent(new Event("pagehide"));
      await waitFor(`${WORKSPACE}__draft-status--${status}`);
      await settled();
      assert.dom(`${WORKSPACE}__draft-status`).hasText(words(status), text);
    };

    await write("Reeds.", "saved");
    assert.deepEqual(heard(), [words("saved")], "the first one");
    await write("Reeds and ice.", "saved");
    assert.deepEqual(heard(), [], "not the ones after it");
    answer = serverError;
    await write("Reeds and frost.", "error");
    assert.deepEqual(heard(), [words("error")], "one that fails");
    await write("Reeds and fog.", "error");
    assert.deepEqual(heard(), [], "but not again while it goes on");
    answer = () => response({ success: true });
    await write("Reeds and snow.", "saved");
    assert.deepEqual(heard(), [words("saved")], "that it works again");

    before += heard().length;
    await fillIn(TEXT, "Reeds and hail.");
    await click(CLOSE);
    assert.dom(WORKSPACE).doesNotExist();
    assert.strictEqual(heard()[0], words("saving"), "one they wait for");
  });

  test("the topic knows whether there is a draft", async function (assert) {
    const noDraft = { ...TOPIC, npn_critique_reply_has_draft: false };
    const topic = { ...noDraft };
    const shown = { ...noDraft };
    const another = { ...noDraft, id: 2 };
    const topicController = { model: shown };
    const owner = getOwner(this);
    owner.unregister("controller:topic");
    owner.register("controller:topic", topicController, { instantiate: false });

    this.draft = null;
    topic.npn_critique_reply_has_draft = true;
    await this.open({ topic });
    assert.false(topic.npn_critique_reply_has_draft, "there is none any more");
    await fillIn(TEXT, "Quiet water.");
    await waitUntil(() => shown.npn_critique_reply_has_draft, {
      timeout: 5000,
    });
    assert.true(topic.npn_critique_reply_has_draft, "it was saved");
    topicController.model = { ...noDraft };
    await fillIn(TEXT, "Quiet water below.");
    await click(CLOSE);
    assert.true(
      topicController.model.npn_critique_reply_has_draft,
      "saved again, after core loaded the topic from before the draft"
    );

    this.draft = OLD_DRAFT;
    topicController.model = another;
    const older = { ...noDraft };
    await this.open({ topic: older });
    assert.true(older.npn_critique_reply_has_draft, "saved in another tab");
    assert.false(another.npn_critique_reply_has_draft, "another photograph");
  });

  test("a reply moved over from the composer joins the draft", async function (assert) {
    this.failure = serverError;
    await this.open({ initialText: "Quiet water." });
    assert.dom(TEXT).hasValue("Quiet water.\n");
    await click(CLOSE);
    assert.dom(QUESTION).exists("closing would lose it");
    await click(YES);
    assert.dom(WORKSPACE).doesNotExist();

    await this.open({ initialText: "Quiet water." });
    this.failure = null;
    await click(TRY_AGAIN);
    assert.dom(TEXT).hasValue("The reeds glow.\n\nQuiet water.\n");
  });

  test("a draft that comes late goes in front of what is written meanwhile", async function (assert) {
    const answer = this.holdAnswer();
    this.show();
    await waitFor(TEXT);
    assert.dom(LOADING).doesNotExist("nothing flashes");
    assert.dom(TEXT).isEnabled();
    assert.dom(LAYOUT).doesNotHaveAttribute("inert");
    assert.dom(IMAGE_TOOLS).hasAttribute("inert");
    assert.dom(POST).isDisabled();

    const editor = find(TEXT);
    editor.focus();
    editor.value = "Quiet water";
    editor.setSelectionRange(5, 5);
    editor.dispatchEvent(new Event("input"));
    await waitFor(LOADING);

    answer();
    await settled();
    assert.dom(LOADING).doesNotExist();
    assert.dom(TEXT).hasValue("The reeds glow.\n\nQuiet water").isFocused();
    assert.strictEqual(
      editor.value.slice(editor.selectionStart),
      " water",
      "the caret stays where it was"
    );

    await click(CLOSE);
    assert.strictEqual(
      this.saved.at(-1).overall_critique_text,
      "The reeds glow.\n\nQuiet water",
      "and both are saved"
    );
  });

  test("a late draft in the rich editor", async function (assert) {
    const siteSettings = getOwner(this).lookup("service:site-settings");
    siteSettings.rich_editor = true;
    siteSettings.npn_critique_reply_rich_editor_experiment = true;
    getOwner(this).lookup("service:current-user").set("user_option", {
      composition_mode: 1,
    });
    const answer = this.holdAnswer();
    this.show();
    await waitFor(RICH_TEXT, { timeout: 5000 });

    find(RICH_TEXT).focus();
    document.execCommand("insertText", false, "Quiet water");
    await waitUntil(() => find(RICH_TEXT).innerText.includes("Quiet water"));

    answer();
    await settled();
    assert.dom(`${RICH_TEXT} p:nth-of-type(1)`).hasText("The reeds glow.");
    assert.dom(`${RICH_TEXT} p:nth-of-type(2)`).hasText("Quiet water");

    document.execCommand("insertText", false, " below");
    for (let i = 0; i < 4; i++) {
      await triggerKeyEvent(RICH_TEXT, "keydown", "Z", { ctrlKey: true });
    }
    assert
      .dom(RICH_TEXT)
      .includesText("The reeds glow.", "undo leaves the draft alone")
      .doesNotIncludeText("Quiet");

    await click(CLOSE);
    assert.strictEqual(
      this.saved.at(-1).overall_critique_text.trim(),
      "The reeds glow."
    );
  });

  test("the notes on an image stay when a code block gets a language", async function (assert) {
    const siteSettings = getOwner(this).lookup("service:site-settings");
    siteSettings.rich_editor = true;
    siteSettings.npn_critique_reply_rich_editor_experiment = true;
    getOwner(this).lookup("service:current-user").set("user_option", {
      composition_mode: 1,
    });
    this.draft = {
      schema_version: 2,
      overall_critique_text: "The reeds glow.",
      active_writing_context: "image",
      selected_image_index: 0,
      image_notes_by_image: { 0: "Quiet water.\n\n```\nreeds\n```" },
    };
    await this.open();
    await waitFor(`${RICH_TEXT} select`, { timeout: 5000 });
    await select(`${RICH_TEXT} select`, "ruby");
    assert.dom(RICH_TEXT).includesText("Quiet water.");

    await click(CLOSE);
    const { image_notes_by_image, overall_critique_text } = this.saved.at(-1);
    assert.strictEqual(
      image_notes_by_image[0].trim(),
      "Quiet water.\n\n```ruby\nreeds\n```"
    );
    assert.strictEqual(overall_critique_text, "The reeds glow.");
  });

  test("a check that hangs offers a way on, and its answer still counts", async function (assert) {
    const answer = this.holdAnswer();
    this.show();
    await waitFor(LAYOUT);
    getOwner(this)
      .lookup("service:npn-critique-workspace")
      .insertQuote("> Mist.", 1);

    await waitFor(NOTICE, { timeout: 7000 });
    assert.dom(TRY_AGAIN).isEnabled("waiting isn't the only way on");

    answer();
    await settled();
    assert.dom(NOTICE).doesNotExist("a late answer still counts");
    assert
      .dom(TEXT)
      .hasValue(/^The reeds glow\.\s+> Mist\.\s*$/, "the quote joins it");
  });

  test("minimizing while the draft is on its way", async function (assert) {
    const workspace = getOwner(this).lookup("service:npn-critique-workspace");
    let answer = this.holdAnswer();
    this.show();
    await waitFor(TEXT);
    find(MINIMIZE).click();
    await waitUntil(() => !find(WORKSPACE));
    assert.true(workspace.showDock, "the bar stays");
    assert.deepEqual(this.saved, []);
    answer();

    workspace.clear();
    answer = this.holdAnswer();
    this.show();
    await waitFor(TEXT);
    fillIn(TEXT, "Quiet water.");
    await waitFor(LOADING);
    find(MINIMIZE).click();
    answer();
    await settled();
    assert.dom(WORKSPACE).doesNotExist();
    assert.true(workspace.showDock);
    assert.strictEqual(
      this.saved.at(-1).overall_critique_text,
      "The reeds glow.\n\nQuiet water.",
      "new words go with it"
    );

    workspace.clear();
    this.failure = serverError;
    await this.open();
    await fillIn(TEXT, "Quiet water.");
    await click(MINIMIZE);
    assert.dom(ERROR).exists("words that can't be saved keep it open");
    assert.dom(TEXT).hasValue("Quiet water.");
    assert.false(workspace.showDock);
  });

  test("a save that is slower than the post doesn't bring the draft back", async function (assert) {
    this.draft = null;
    const calls = [];
    let finishSave;
    pretender.put(URL, () => {
      calls.push("save");
      return new Promise((resolve) => (finishSave = resolve));
    });
    pretender.delete(URL, () => {
      calls.push("delete");
      return response({ success: true });
    });
    pretender.post("/npn-critique-reply/topics/1/replies", () =>
      response({ post: { post_number: 2 } })
    );
    await this.open();
    fillIn(TEXT, "Quiet water.");
    await waitUntil(() => finishSave, { timeout: 4000 });
    find(POST).click();
    await waitUntil(() => !find(WORKSPACE), { timeout: 4000 });
    assert.deepEqual(calls, ["save", "delete"]);

    finishSave(response({ success: true }));
    await settled();
    assert.deepEqual(calls, ["save", "delete", "delete"]);
  });

  test("only the marks on a version that is gone are dropped", async function (assert) {
    const pin = (number, image_index) => ({
      id: `p${number}`,
      kind: "pin",
      number,
      x_pct: 40,
      y_pct: 40,
      image_index,
    });
    this.draft = {
      ...OLD_DRAFT,
      version: "a.1",
      selected_image_version_key: "revision_9",
      image_notes_by_image: { 0: "Soft light.", 1: "Strong line." },
      annotations: [pin(1, 0), pin(2, 1)],
      annotations_by_image: { 0: [pin(1, 0)], 1: [pin(2, 1)] },
      image_transform: { rotation: 90 },
      image_transforms_by_image: { 0: { rotation: 90 } },
    };

    await this.open();
    assert.dom(NOTICE).exists();
    assert.dom(TEXT).hasValue("The reeds glow.");

    await fillIn(TEXT, "The reeds glow softly.");
    await click(CLOSE);
    const saved = this.saved.at(-1);
    assert.deepEqual(saved.image_notes_by_image, {
      0: "Soft light.",
      1: "Strong line.",
    });
    assert.deepEqual(
      saved.annotations.map(({ number, image_index }) => [number, image_index]),
      [[2, 1]]
    );
    assert.strictEqual(saved.selected_image_version_key, "original");
    assert.strictEqual(
      saved.image_transform ?? null,
      null,
      "the rotation went with the marks"
    );

    // The draft on the server still has the marks, and the version that they
    // belong to.
    const views = [];
    pretender.put(VIEW_URL, ({ requestBody }) => {
      views.push(JSON.parse(requestBody).view);
      return response({ success: "OK" });
    });
    const saves = this.saved.length;
    await this.open();
    await click(`${WORKSPACE}__image-picker-pill:nth-of-type(3)`);
    await click(CLOSE);
    assert.strictEqual(this.saved.length, saves);
    assert.strictEqual(views[0].selected_image_index, 1);
    assert.false("selected_image_version_key" in views[0]);
  });
});
