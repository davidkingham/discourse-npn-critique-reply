import { getOwner } from "@ember/owner";
import {
  click,
  fillIn,
  find,
  focus,
  render,
  settled,
  triggerEvent,
  triggerKeyEvent,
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
import DModal from "discourse/ui-kit/d-modal";
import NpnCritiqueReplyModal from "discourse/plugins/discourse-npn-critique-reply/discourse/components/modal/npn-critique-reply-modal";

const WORKSPACE = ".npn-critique-reply-modal";
const TEXT = `${WORKSPACE} textarea`;
const QUESTION = ".dialog-body";
const DISCARD = ".dialog-footer .btn-danger";
const STAY = ".dialog-footer .btn-default";
const OK = ".dialog-footer .btn-primary";
const DISCARD_DRAFT = `${WORKSPACE}__discard-draft`;
const MINIMIZE = `${WORKSPACE}__minimize`;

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

// What the browser reports when a request never gets through.
function loseConnection(request) {
  setTimeout(() => request.abort());
  return new Promise(() => {});
}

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
    this.dialog = getOwner(this).lookup("service:dialog");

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
    pretender.get("/posts/3.json", () => response({ raw: "The reeds glow." }));
    this.edit = () => this.open({ editingPost: { id: 3 } });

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

  hooks.afterEach(() => delete window.pswp);

  test("an edit without changes closes without a question", async function (assert) {
    await this.edit();
    const transition = await this.changeRoute();
    assert.false(transition.isAborted, "a link is followed");

    await click(`${WORKSPACE} .modal-close`);
    assert.dom(QUESTION).doesNotExist();
    assert.dom(WORKSPACE).doesNotExist();
  });

  test("text that arrives late is not a change", async function (assert) {
    await this.edit();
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

  test("another message in place of the question", async function (assert) {
    await this.edit();
    await fillIn(TEXT, "The reeds glow softly.");
    await click(`${WORKSPACE} .modal-close`);

    this.dialog.alert("The site has a message.");
    await settled();
    assert.dom(QUESTION).hasText("The site has a message.");
    await click(OK);
    assert.dom(TEXT).hasValue("The reeds glow softly.", "it counts as staying");

    for (const [way, leave] of Object.entries({
      "the X": () => click(`${WORKSPACE} .modal-close`),
      Cancel: () => click(`${WORKSPACE}__cancel`),
      "a route change": () => this.changeRoute(),
    })) {
      await leave();
      assert.dom(QUESTION).exists(`${way} asks again`);
      await click(STAY);
    }

    // The focus is in the message, or nowhere when the message replaced a
    // question whose focused button is gone. Then the workspace gets the key.
    for (const replaces of [false, true]) {
      if (replaces) {
        await click(`${WORKSPACE} .modal-close`);
        await focus(STAY);
      }
      this.dialog.alert("The site has a message.");
      await settled();
      await triggerKeyEvent(document.activeElement, "keydown", "Escape");
      assert
        .dom(QUESTION)
        .doesNotExist("Escape closes a message, and only that");
      assert.dom(TEXT).hasValue("The reeds glow softly.");
    }
  });

  test("Escape closes the topic's large view first", async function (assert) {
    await this.edit();
    await fillIn(TEXT, "The reeds glow softly.");

    window.pswp = { close: sinon.spy(() => delete window.pswp) };
    const { close } = window.pswp;
    await triggerKeyEvent(document.body, "keydown", "Escape");
    assert.true(close.calledOnce, "the view goes");
    assert.dom(QUESTION).doesNotExist("nothing asks behind it");

    await triggerKeyEvent(document.body, "keydown", "Escape");
    assert.dom(QUESTION).exists("the next Escape is for the workspace");
  });

  test("staying returns to the page's own place in the history", async function (assert) {
    const at = (index, url = window.location.href) =>
      Object.defineProperty(window.navigation, "currentEntry", {
        configurable: true,
        value: { index, url },
      });
    const go = sinon.stub(window.history, "go");
    // The router hears of Back and Forward inside the browser's own event.
    const router = () => this.changeRoute();
    window.addEventListener("popstate", router);
    const arriveAt = async (index, url) => {
      at(index, url);
      await triggerEvent(window, "popstate");
    };

    try {
      at(5);
      await this.edit();
      await fillIn(TEXT, "The reeds glow softly.");

      for (const [way, index, steps] of [
        ["Back", 4, 1],
        ["Forward", 6, -1],
        ["two pages back", 3, 2],
      ]) {
        await arriveAt(index);
        assert.dom(QUESTION).exists(`${way} asks`);
        await click(STAY);
        assert.deepEqual(go.lastCall?.args, [steps], way);
        await arriveAt(5);
        assert.dom(QUESTION).doesNotExist("returning doesn't ask");
      }

      go.resetHistory();
      await arriveAt(4);
      await arriveAt(5);
      await click(STAY);
      assert.false(go.called, "Forward already led back while it asked");
    } finally {
      window.removeEventListener("popstate", router);
      delete window.navigation.currentEntry;
    }
  });

  test("staying in a private Safari window", async function (assert) {
    // It goes on naming the page that was loaded first.
    const named = { index: 1, url: "https://example.com/latest" };
    Object.defineProperty(window.navigation, "currentEntry", {
      configurable: true,
      value: named,
    });
    const go = sinon.stub(window.history, "go");
    const router = () => this.changeRoute();
    window.addEventListener("popstate", router);
    const topic = { ...TOPIC, url: "/t/frosted-reeds/1" };

    try {
      await this.open({ topic, editingPost: { id: 3 } });
      await fillIn(TEXT, "The reeds glow softly.");

      await triggerEvent(window, "popstate");
      await click(STAY);
      assert.deepEqual(go.lastCall?.args, [1], "Back to another page");
      await triggerEvent(window, "popstate");

      named.url = window.location.href;
      await triggerEvent(window, "popstate");
      await click(STAY);
      assert.deepEqual(go.args, [[1], [1]], "Back to the page it names");
      await triggerEvent(window, "popstate");

      named.url = "https://example.com/latest";
      topic.url = window.location.pathname;
      await triggerEvent(window, "popstate");
      await triggerEvent(window, "popstate");
      await click(STAY);
      assert.strictEqual(go.callCount, 2, "Back, and Forward again");
    } finally {
      window.removeEventListener("popstate", router);
      delete window.navigation.currentEntry;
    }
  });

  test("a save that loses its connection can be tried again", async function (assert) {
    pretender.put("/npn-critique-reply/posts/3/critique", loseConnection);
    await this.edit();
    await fillIn(TEXT, "The reeds glow softly.");
    await click(`${WORKSPACE}__post`);

    assert.dom(`${WORKSPACE}__inline-message.--error`).exists("a message says so");
    assert.dom(`${WORKSPACE}__post`).isEnabled();
    assert.dom(TEXT).isEnabled().hasValue("The reeds glow softly.");
  });

  test("a tap on the photograph closes the Rotate and Flip menus", async function (assert) {
    // The drawing tools are for staff and chosen groups.
    getOwner(this).lookup(
      "service:current-user"
    ).npn_critique_reply_can_use_visual_notes = true;
    await this.edit();

    for (const name of ["rotate", "flip"]) {
      const menu = `#npn-critique-reply-${name}-menu`;
      await click(`#npn-critique-reply-${name}-trigger`);
      // The menu starts to listen a frame after it opens.
      await new Promise(requestAnimationFrame);
      assert.dom(menu).exists();

      // All that a tap sends while a tool is chosen.
      await triggerEvent(".npn-critique-image-reference__img", "pointerup");
      assert.dom(menu).doesNotExist(name);
    }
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

  test("a new critique is saved as the page goes away", async function (assert) {
    const saved = [];
    const URL = "/npn-critique-reply/topics/1/draft.json";
    pretender.get(URL, () => response({ draft: null }));
    pretender.put(URL, ({ requestBody }) => {
      saved.push(JSON.parse(requestBody).draft.overall_critique_text);
      return response({ draft: {} });
    });
    const visibility = sinon.stub(document, "visibilityState");
    const show = (state) => {
      visibility.value(state);
      document.dispatchEvent(new Event("visibilitychange"));
    };
    const ways = {
      "closing the tab": () => window.dispatchEvent(new Event("pagehide")),
      "another app": () => show("hidden"),
      "a warning first": () => {
        const unload = new Event("beforeunload", { cancelable: true });
        window.dispatchEvent(unload);
        assert.true(unload.defaultPrevented, "the browser still asks");
      },
    };

    await this.open();
    Object.values(ways)
      .slice(0, 2)
      .forEach((leave) => leave());
    assert.deepEqual(saved, [], "an empty one isn't");

    for (const [way, leave] of Object.entries(ways)) {
      const text = `The reeds glow. ${way}`;
      // Not the helper: that waits until the timer has saved it.
      find(TEXT).value = text;
      find(TEXT).dispatchEvent(new Event("input"));
      leave();
      await waitUntil(() => saved.length, { timeout: 500 });
      assert.deepEqual(saved.splice(0), [text], way);
      await settled();

      show("visible");
      show("hidden");
      window.dispatchEvent(new Event("pagehide"));
      await settled();
      assert.deepEqual(saved, [], "and nothing goes over it once it is saved");
    }

    await click(`${WORKSPACE} .modal-close`);
    saved.length = 0;
    window.dispatchEvent(new Event("pagehide"));
    assert.deepEqual(saved, [], "a closed workspace doesn't listen");
  });

  test("an untouched critique leaves its draft alone", async function (assert) {
    const photograph = (index) => ({
      index,
      label: `Image ${index + 1}`,
      url: "/images/d-logo-sketch.png",
    });
    const metadata = {
      ...METADATA,
      submission_images: [photograph(0), photograph(1)],
    };
    const pin = {
      id: "p1",
      kind: "pin",
      number: 1,
      x_pct: 40,
      y_pct: 40,
      image_index: 1,
    };
    const URL = "/npn-critique-reply/topics/1/draft.json";
    const saved = [];
    const views = [];
    pretender.get(URL, () =>
      response({
        draft: {
          version: "a.1",
          overall_critique_text: "The reeds glow.\n\n* soft\n* quiet\n",
          image_notes_by_image: { 1: "Strong line. [1]" },
          annotations_by_image: { 1: [pin] },
          image_transform: { rotation: 180 },
          image_transforms_by_image: { 1: { rotation: 90 } },
        },
      })
    );
    pretender.put(URL, ({ requestBody }) => {
      saved.push(JSON.parse(requestBody).draft);
      return response({ draft: {} });
    });
    pretender.put(
      "/npn-critique-reply/topics/1/draft/view.json",
      ({ requestBody }) => {
        views.push(JSON.parse(requestBody));
        return response({ success: "OK" });
      }
    );
    const ways = {
      "the X": () => click(`${WORKSPACE} .modal-close`),
      Cancel: () => click(`${WORKSPACE}__cancel`),
      Minimize: () => click(MINIMIZE),
      "another modal": () => {
        this.modal.show(OtherModal);
        return settled();
      },
      "a route change": () => this.changeRoute(),
    };
    const open = () => this.open({ metadata });

    for (const [way, leave] of Object.entries(ways)) {
      await open();
      await leave();
      assert.deepEqual(saved, [], way);
      this.modal.close();
      await settled();
    }

    await open();
    await new Promise((resolve) => setTimeout(resolve, 1700));
    await click(`${WORKSPACE} .modal-close`);
    assert.deepEqual(saved, [], "staying open");
    assert.deepEqual(views, []);

    await open();
    await fillIn(TEXT, "The reeds glow softly.");
    await waitUntil(() => saved.length === 1, { timeout: 4000 });
    await settled();
    await click(`${WORKSPACE} .modal-close`);
    assert.strictEqual(saved.length, 1, "saved before");

    await open();
    await click(`${WORKSPACE}__image-picker-pill:nth-of-type(3)`);
    await click(`${WORKSPACE} .modal-close`);
    assert.strictEqual(saved.length, 1, "another photograph is on screen");
    assert.strictEqual(views.length, 1, "which is kept");
    assert.strictEqual(views[0].version, "a.1");
    assert.strictEqual(views[0].view.selected_image_index, 1);
    assert.false("overall_critique_text" in views[0].view);

    await open();
    await click(`${WORKSPACE}__image-picker-pill:nth-of-type(3)`);
    await fillIn(TEXT, "The reeds glow at dawn.");
    await click(`${WORKSPACE} .modal-close`);
    assert.strictEqual(views.length, 1, "with new words, all of it is saved");
    assert.strictEqual(saved.length, 2);
    assert.strictEqual(saved[1].selected_image_index, 1);
    assert.strictEqual(
      saved[1].overall_critique_text,
      "The reeds glow at dawn."
    );
    assert.deepEqual(saved[1].image_notes_by_image, { 1: "Strong line. [1]" });
    assert.strictEqual(saved[1].annotations.length, 1);
  });

  test("a discarded critique isn't there when it is opened at once", async function (assert) {
    const URL = "/npn-critique-reply/topics/1/draft.json";
    let draft = { overall_critique_text: "The reeds glow." };
    let finishDelete;
    pretender.get(URL, () => response({ draft }));
    pretender.delete(URL, () => {
      return new Promise((resolve) => {
        finishDelete = () => {
          draft = null;
          resolve(response({ success: true }));
        };
      });
    });

    await this.open();
    find(DISCARD_DRAFT).click();
    await waitFor(OK);
    find(OK).click();
    await waitUntil(() => finishDelete);
    find(`${WORKSPACE} .modal-close`).click();
    await waitUntil(() => !find(WORKSPACE));

    this.modal.show(NpnCritiqueReplyModal, {
      model: { topic: TOPIC, metadata: METADATA },
    });
    await waitFor(TEXT);
    finishDelete();
    await settled();
    assert.dom(TEXT).hasValue("");
  });

  test("a discarded critique isn't saved as the page goes away", async function (assert) {
    const calls = [];
    const URL = "/npn-critique-reply/topics/1/draft.json";
    let finishDelete;
    pretender.get(URL, () =>
      response({ draft: { overall_critique_text: "The reeds glow." } })
    );
    pretender.put(URL, () => {
      calls.push("save");
      return response({ draft: {} });
    });
    pretender.delete(URL, () => {
      calls.push("delete");
      return new Promise((resolve) => (finishDelete = resolve));
    });

    await this.open();
    find(TEXT).value = "The reeds glow softly.";
    find(TEXT).dispatchEvent(new Event("input"));
    find(DISCARD_DRAFT).click();
    await waitFor(OK);
    find(OK).click();
    await waitUntil(() => finishDelete);
    window.dispatchEvent(new Event("pagehide"));
    finishDelete(response({ success: true }));
    await settled();
    assert.deepEqual(calls, ["delete"]);

    find(TEXT).value = "Quiet water.";
    find(TEXT).dispatchEvent(new Event("input"));
    window.dispatchEvent(new Event("pagehide"));
    await waitUntil(() => calls.length === 2, { timeout: 500 });
    assert.deepEqual(calls, ["delete", "save"], "new words are");
    await settled();
  });

  test("a discarded critique isn't saved as the workspace closes", async function (assert) {
    const calls = [];
    const URL = "/npn-critique-reply/topics/1/draft.json";
    let finishDelete;
    pretender.get(URL, () =>
      response({ draft: { overall_critique_text: "The reeds glow." } })
    );
    pretender.put(URL, () => {
      calls.push("save");
      return response({ draft: {} });
    });
    pretender.delete(URL, () => {
      calls.push("delete");
      return new Promise((resolve) => (finishDelete = resolve));
    });

    await this.open();
    find(DISCARD_DRAFT).click();
    await waitFor(OK);
    find(OK).click();
    await waitUntil(() => finishDelete);
    find(`${WORKSPACE} .modal-close`).click();
    await waitUntil(() => !find(WORKSPACE));
    finishDelete(response({ success: true }));
    await settled();
    assert.deepEqual(calls, ["delete"]);
  });

  test("a new critique asks when its draft can't be saved", async function (assert) {
    let online = false;
    const saved = [];
    pretender.get("/npn-critique-reply/topics/1/draft.json", () =>
      response({ draft: null })
    );
    pretender.put("/npn-critique-reply/topics/1/draft.json", (request) => {
      if (!online) {
        return loseConnection(request);
      }
      saved.push(JSON.parse(request.requestBody).draft.critique_text);
      return response({ success: true });
    });

    await this.open();
    await click(`${WORKSPACE} .modal-close`);
    assert.dom(WORKSPACE).doesNotExist("an empty one just closes");

    await this.open();
    await fillIn(TEXT, "The reeds glow.");
    for (const [way, leave] of Object.entries({
      "the X": () => click(`${WORKSPACE} .modal-close`),
      Cancel: () => click(`${WORKSPACE}__cancel`),
      "a route change": () => this.changeRoute(),
    })) {
      await leave();
      assert.dom(QUESTION).exists(`${way} asks`);
      await click(STAY);
      assert.dom(TEXT).hasValue("The reeds glow.", `${way}: staying keeps it`);
      assert.dom(`${WORKSPACE}__inline-message.--error`).exists("and says why");
    }

    online = true;
    await fillIn(TEXT, "The reeds glow softly.");
    await click(`${WORKSPACE} .modal-close`);
    assert.dom(QUESTION).doesNotExist("back online, the draft keeps it");
    assert.dom(WORKSPACE).doesNotExist();
    assert.strictEqual(saved.at(-1), "The reeds glow softly.");

    online = false;
    await this.open();
    await fillIn(TEXT, "The reeds glow.");
    await click(`${WORKSPACE} .modal-close`);
    await click(DISCARD);
    assert.dom(WORKSPACE).doesNotExist("discarding closes it");
  });
});
