import { getOwner } from "@ember/owner";
import {
  click,
  fillIn,
  render,
  settled,
  waitFor,
} from "@ember/test-helpers";
import { module, test } from "qunit";
import ModalContainer from "discourse/components/modal-container";
import DialogHolder from "discourse/dialog-holder/components/dialog-holder";
import { setupRenderingTest } from "discourse/tests/helpers/component-test";
import pretender, { response } from "discourse/tests/helpers/create-pretender";
import NpnCritiqueReplyModal from "discourse/plugins/discourse-npn-critique-reply/discourse/components/modal/npn-critique-reply-modal";

const WORKSPACE = ".npn-critique-reply-modal";
const TEXT = `${WORKSPACE} textarea`;
const LAYOUT = `${WORKSPACE}__layout`;
const POST = `${WORKSPACE}__post`;
const NOTICE = `${WORKSPACE}__draft-notice`;
const TRY_AGAIN = `${WORKSPACE}__load-draft`;
const START_FRESH = `${WORKSPACE}__start-fresh`;
const CLOSE = `${WORKSPACE} .modal-close`;
const QUESTION = ".dialog-body";
const YES = ".dialog-footer .btn-danger";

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
    const url = "/npn-critique-reply/topics/1/draft.json";
    pretender.get(url, (request) =>
      this.failure
        ? this.failure(request)
        : response({ draft: this.draft })
    );
    pretender.put(url, (request) => {
      this.saved.push(JSON.parse(request.requestBody).draft);
      return response({ success: true });
    });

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
    assert.dom(LAYOUT).hasAttribute("inert", "", "nothing can be written yet");
    assert.dom(POST).isDisabled();
    await click(CLOSE);
    assert.dom(QUESTION).doesNotExist();
    assert.dom(WORKSPACE).doesNotExist("there is nothing to lose");

    await this.open();
    this.failure = loseConnection;
    await click(TRY_AGAIN);
    assert.dom(NOTICE).exists("no connection");
    assert.dom(TRY_AGAIN).isEnabled();
    assert.deepEqual(this.saved, [], "nothing was saved over the old draft");

    this.failure = null;
    await click(TRY_AGAIN);
    assert.dom(NOTICE).doesNotExist();
    assert.dom(TEXT).hasValue("The reeds glow.");
    assert.dom(LAYOUT).doesNotHaveAttribute("inert");
    assert.dom(POST).isEnabled();

    await fillIn(TEXT, "The reeds glow softly.");
    await click(CLOSE);
    assert.strictEqual(
      this.saved.at(-1).overall_critique_text,
      "The reeds glow softly."
    );
  });

  test("starting fresh replaces the old draft with the first save", async function (assert) {
    this.failure = serverError;
    await this.open();
    await click(START_FRESH);
    assert.dom(NOTICE).doesNotExist();
    assert.dom(TEXT).hasValue("");
    await click(CLOSE);
    assert.deepEqual(this.saved, [], "an empty start changes nothing");

    await this.open();
    await click(START_FRESH);
    await fillIn(TEXT, "Quiet water.");
    await click(CLOSE);
    assert.strictEqual(
      this.saved.at(-1).overall_critique_text,
      "Quiet water."
    );
  });

  test("a reply moved over from the composer waits for the draft", async function (assert) {
    this.failure = serverError;
    await this.open({ initialText: "Quiet water." });
    await click(CLOSE);
    assert.dom(QUESTION).exists("closing would lose it");
    await click(YES);
    assert.dom(WORKSPACE).doesNotExist();

    await this.open({ initialText: "Quiet water." });
    this.failure = null;
    await click(TRY_AGAIN);
    assert.dom(TEXT).hasValue(/^The reeds glow\.\s+Quiet water\.\s*$/);
  });

  test("a draft that comes late replaces nothing", async function (assert) {
    let answer;
    pretender.get(
      "/npn-critique-reply/topics/1/draft.json",
      () => new Promise((resolve) => (answer = resolve))
    );

    this.show();
    await waitFor(LAYOUT);
    assert.dom(LAYOUT).hasAttribute("inert", "", "nothing can be written yet");
    assert.dom(POST).isDisabled();
    getOwner(this)
      .lookup("service:npn-critique-workspace")
      .insertQuote("> Mist.", 1);

    await waitFor(NOTICE, { timeout: 7000 });
    assert.dom(TRY_AGAIN).isEnabled("waiting isn't the only way on");

    answer(response({ draft: OLD_DRAFT }));
    await settled();
    assert.dom(NOTICE).doesNotExist("a late answer still counts");
    assert
      .dom(TEXT)
      .hasValue(/^The reeds glow\.\s+> Mist\.\s*$/, "the quote joins it");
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
  });
});
