import { waitUntil } from "@ember/test-helpers";
import { setupTest } from "ember-qunit";
import { module, test } from "qunit";
import sinon from "sinon";
import { setLogoffCallback } from "discourse/lib/ajax";
import Session from "discourse/models/session";
import pretender, { response } from "discourse/tests/helpers/create-pretender";
import {
  deleteDraft,
  DRAFT_STATUS,
  DraftAutosaver,
  loadDraft,
  saveDraft,
} from "discourse/plugins/discourse-npn-critique-reply/discourse/lib/npn-critique-reply-drafts";

module("Unit | Lib | npn critique | drafts", function (hooks) {
  setupTest(hooks);

  test("a deleted draft stays deleted, and a new one stays", async function (assert) {
    const server = {};
    const slow = [];
    const url = "/npn-critique-reply/topics/:id/draft.json";
    pretender.get(url, ({ params }) =>
      response({ draft: server[params.id] ?? null })
    );
    pretender.put(url, async ({ params, requestBody }) => {
      const { draft } = JSON.parse(requestBody);
      if (draft.slow) {
        await new Promise((arrive) => slow.push(arrive));
      }
      server[params.id] = draft;
      return response({ draft });
    });
    pretender.delete(url, ({ params }) => {
      delete server[params.id];
      return response({ success: true });
    });

    const saves = [
      saveDraft(1, { slow: true, text: "Old." }),
      saveDraft(1, { slow: true, text: "Older." }),
    ];
    await deleteDraft(1);

    const loaded = loadDraft(1);
    const saved = saveDraft(1, { text: "New." });
    await saveDraft(2, { text: "Another topic." });
    assert.deepEqual(
      server,
      { 2: { text: "Another topic." } },
      "only this topic waits"
    );

    slow.forEach((arrive) => arrive());
    await Promise.all(saves);
    assert.notStrictEqual((await loaded)?.text, "Old.");
    await saved;
    assert.deepEqual(server[1], { text: "New." });
  });

  test("a draft isn't loaded while it is being discarded", async function (assert) {
    const url = "/npn-critique-reply/topics/1/draft.json";
    let draft = { text: "Old." };
    let answer;
    pretender.get(url, () => response({ draft }));
    pretender.delete(url, () => new Promise((resolve) => (answer = resolve)));
    const answerWith = async (...args) => {
      await waitUntil(() => answer);
      answer(response(...args));
      answer = null;
    };

    const refused = deleteDraft(1).catch(() => "refused");
    const kept = loadDraft(1);
    await answerWith(500, {});
    assert.strictEqual(await refused, "refused");
    assert.deepEqual(await kept, { text: "Old." }, "it is still there");

    const discarded = deleteDraft(1);
    const loaded = loadDraft(1);
    await new Promise((resolve) => setTimeout(resolve, 30));
    draft = null;
    await answerWith({ success: true });
    await discarded;
    assert.strictEqual(await loaded, null);
  });

  test("another draft than the posted one stays", async function (assert) {
    const asked = [];
    pretender.delete("/npn-critique-reply/topics/1/draft.json", (request) => {
      asked.push(request.requestBody);
      return response({ success: true, kept: true });
    });
    assert.true(await deleteDraft(1, { keys: ["a", "b"], version: "" }));
    assert.deepEqual(asked, ["keys%5B%5D=a&keys%5B%5D=b&version="]);
  });
});

module("Unit | Lib | npn critique | saving", function (hooks) {
  setupTest(hooks);

  hooks.beforeEach(function () {
    Session.currentProp("csrfToken", "a-token");
    this.fetch = sinon.spy(window, "fetch");
    this.draft = { overall_critique_text: "Reeds." };
    this.statuses = [];
    this.saves = [];
    // Each answer waits in `held` when the test wants to hold it back.
    this.held = null;
    this.answer = () => response({ draft: {} });

    pretender.put("/npn-critique-reply/topics/1/draft.json", (request) => {
      this.saves.push(JSON.parse(request.requestBody).draft);
      const answer = this.answer(request);
      return this.held
        ? new Promise((resolve) => this.held.push(() => resolve(answer)))
        : answer;
    });
    this.makeAutosaver = (options) =>
      new DraftAutosaver({
        topicId: 1,
        debounceMs: 10,
        buildPayload: () => ({ ...this.draft }),
        onStatus: (status) => this.statuses.push(status),
        ...options,
      });
    this.autosaver = this.makeAutosaver();
    this.stored = null;
    pretender.get("/npn-critique-reply/topics/1/draft.json", () =>
      response({ draft: this.stored })
    );
    this.write = (text) => (this.draft.overall_critique_text = text);
    this.texts = () => this.saves.map((draft) => draft.overall_critique_text);
    this.status = (status) =>
      waitUntil(() => this.statuses.at(-1) === status, {
        timeoutMessage: `never ${status}`,
      });
  });

  hooks.afterEach(function () {
    setLogoffCallback(null);
    this.autosaver.destroy();
  });

  test("goes out at once, and once, in a request that outlives the page", async function (assert) {
    this.autosaver.schedule();
    this.autosaver.saveAsPageGoes();
    this.autosaver.saveAsPageGoes();
    assert.true(this.fetch.calledOnce);
    const [, options] = this.fetch.firstCall.args;
    assert.true(options.keepalive);
    assert.strictEqual(options.headers["X-CSRF-Token"], "a-token");

    await this.status(DRAFT_STATUS.SAVED);
    await new Promise((resolve) => setTimeout(resolve, 30));
    assert.deepEqual(this.texts(), ["Reeds."]);

    this.write("Reeds and ice.");
    this.autosaver.saveAsPageGoes();
    await this.status(DRAFT_STATUS.SAVED);
    assert.deepEqual(
      this.texts(),
      ["Reeds.", "Reeds and ice."],
      "a page that comes back can leave again"
    );
  });

  test("a long draft goes without its copies, a longer one the ordinary way", async function (assert) {
    const text = "Reeds ".repeat(6000);
    Object.assign(this.draft, {
      overall_critique_text: text,
      critique_text: text,
      annotations_by_image: { 0: [{ id: "p1" }] },
      annotations: [{ id: "p1" }],
    });
    this.autosaver.saveAsPageGoes();
    await this.status(DRAFT_STATUS.SAVED);
    assert.true(this.fetch.calledOnce);
    assert.deepEqual(this.saves, [
      {
        overall_critique_text: text,
        annotations_by_image: { 0: [{ id: "p1" }] },
      },
    ]);

    this.write("Reeds ".repeat(11000));
    this.autosaver.saveAsPageGoes();
    await waitUntil(() => this.saves.length === 2);
    assert.true(this.fetch.calledOnce, "a browser would refuse it");
    assert.strictEqual(this.saves[1].critique_text, text, "nothing is left out");
    await this.status(DRAFT_STATUS.SAVED);
  });

  test("a page that is still there tries again when it fails", async function (assert) {
    pretender.get("/session/csrf", () => response({ csrf: "new-token" }));
    const tokens = [];
    this.answer = ({ requestHeaders }) => {
      tokens.push(requestHeaders["X-CSRF-Token"]);
      return tokens.length === 1
        ? response(403, ["BAD CSRF"])
        : response({ draft: {} });
    };
    this.autosaver.saveAsPageGoes();
    await this.status(DRAFT_STATUS.SAVED);
    assert.deepEqual(tokens, ["a-token", "new-token"]);
  });

  test("a save that failed goes out again when the browser is back online", async function (assert) {
    this.answer = () => response(502, {});
    await this.autosaver.flush();
    window.dispatchEvent(new Event("online"));
    await waitUntil(() => this.saves.length === 2);
    await new Promise((resolve) => setTimeout(resolve, 10));

    this.answer = () => response({ draft: {} });
    this.write("Reeds and ice.");
    window.dispatchEvent(new Event("online"));
    await this.status(DRAFT_STATUS.SAVED);
    assert.strictEqual(this.texts().at(-1), "Reeds and ice.");
    assert.deepEqual(
      this.statuses,
      [DRAFT_STATUS.SAVING, DRAFT_STATUS.ERROR, DRAFT_STATUS.SAVED],
      "the critic doesn't see every attempt"
    );

    window.dispatchEvent(new Event("online"));
    await new Promise((resolve) => setTimeout(resolve, 30));
    assert.strictEqual(this.saves.length, 3, "saved is saved");
  });

  test("it also goes out again by itself", async function (assert) {
    this.autosaver.destroy();
    this.autosaver = this.makeAutosaver({ againMs: 10 });
    this.answer = () => response(502, {});
    this.autosaver.flush();
    await waitUntil(() => this.saves.length === 3);

    this.answer = () => response({ draft: {} });
    await this.status(DRAFT_STATUS.SAVED);
    const saves = this.saves.length;
    await new Promise((resolve) => setTimeout(resolve, 100));
    assert.strictEqual(this.saves.length, saves);
  });

  test("it doesn't replace a draft that was saved elsewhere", async function (assert) {
    const goesOutAgain = async (version, stored) => {
      this.autosaver.destroy();
      this.autosaver = this.makeAutosaver({
        againMs: 10,
        version,
        stamp: () => ({ version: "mine.1" }),
      });
      this.answer = () => response(502, {});
      this.stored = stored && { version: stored };
      const before = this.saves.length;
      await this.autosaver.flush();
      await new Promise((resolve) => setTimeout(resolve, 60));
      return this.saves.length > before + 1;
    };
    assert.true(await goesOutAgain("a.1", "a.1"), "the one it opened with");
    assert.true(await goesOutAgain("a.1", "mine.1"), "its own");
    assert.true(await goesOutAgain("a.1", null), "none");
    assert.false(await goesOutAgain("a.1", "b.1"), "another one");
    assert.false(await goesOutAgain(null, "b.1"), "one where there was none");
    assert.true(await goesOutAgain(undefined, "b.1"), "one it couldn't load");
  });

  test("nor when the page is put away or closed, until the critic writes on", async function (assert) {
    const pause = () => new Promise((resolve) => setTimeout(resolve, 60));
    this.autosaver.destroy();
    this.autosaver = this.makeAutosaver({ againMs: 10, version: "a.1" });
    this.stored = { version: "b.1" };
    this.answer = () => response(502, {});
    await this.autosaver.flush();
    await pause();
    this.answer = () => response({ draft: {} });
    this.autosaver.saveAsPageGoes();
    await this.autosaver.flush();
    await pause();
    assert.deepEqual(this.texts(), ["Reeds."]);

    this.write("Reeds and ice.");
    this.autosaver.saveAsPageGoes();
    await this.status(DRAFT_STATUS.SAVED);
    assert.deepEqual(this.texts(), ["Reeds.", "Reeds and ice."]);
  });

  test("a page that comes back looks first when its last save failed", async function (assert) {
    this.autosaver.destroy();
    this.autosaver = this.makeAutosaver({ version: "a.1" });
    this.stored = { version: "b.1" };
    this.answer = () => response(502, {});
    this.autosaver.saveAsPageGoes();
    await this.status(DRAFT_STATUS.ERROR);
    await new Promise((resolve) => setTimeout(resolve, 60));
    assert.strictEqual(this.saves.length, 1);
  });

  test("a discarded draft doesn't go out again", async function (assert) {
    this.autosaver.destroy();
    this.autosaver = this.makeAutosaver({ againMs: 30 });
    this.answer = () => response(502, {});
    await this.autosaver.flush();
    this.autosaver.cancel();
    window.dispatchEvent(new Event("online"));
    await new Promise((resolve) => setTimeout(resolve, 60));
    assert.strictEqual(this.saves.length, 1);
  });

  test("nothing is saved for a member who is signed out", async function (assert) {
    const loggedOff = sinon.spy();
    setLogoffCallback(loggedOff);
    this.autosaver.destroy();
    this.autosaver = this.makeAutosaver({ againMs: 10 });
    this.answer = () => [403, { "Discourse-Logged-Out": "1" }, "[]"];
    await this.autosaver.flush();
    assert.true(loggedOff.called, "Discourse tells them");
    assert.strictEqual(this.statuses.at(-1), DRAFT_STATUS.ERROR);
    await new Promise((resolve) => setTimeout(resolve, 60));
    assert.strictEqual(this.saves.length, 1, "trying again is no use");
  });

  test("an older save that lands on top of it is replaced", async function (assert) {
    this.held = [];
    this.autosaver.flush();
    await waitUntil(() => this.held.length === 1);
    this.write("Reeds and ice.");
    this.autosaver.saveAsPageGoes();
    await waitUntil(() => this.held.length === 2);

    const [older, newer] = this.held;
    this.held = null;
    newer();
    await this.status(DRAFT_STATUS.SAVED);
    older();
    await waitUntil(() => this.saves.length === 3);
    assert.strictEqual(this.texts().at(-1), "Reeds and ice.");
    await this.status(DRAFT_STATUS.SAVED);
  });

  test("an older save that fails after it doesn't count", async function (assert) {
    this.held = [];
    this.answer = () => response(500, {});
    this.autosaver.flush();
    await waitUntil(() => this.held.length === 1);
    this.answer = () => response({ draft: {} });
    this.write("Reeds and ice.");
    this.autosaver.saveAsPageGoes();
    await waitUntil(() => this.held.length === 2);

    const [older, newer] = this.held;
    newer();
    await this.status(DRAFT_STATUS.SAVED);
    older();
    await new Promise((resolve) => setTimeout(resolve, 30));
    assert.strictEqual(this.statuses.at(-1), DRAFT_STATUS.SAVED);
    assert.strictEqual(this.saves.length, 2);
  });

  test("what is stored already isn't sent again", async function (assert) {
    this.autosaver.loaded({ ...this.draft });
    this.autosaver.schedule();
    await new Promise((resolve) => setTimeout(resolve, 30));
    await this.autosaver.flush();
    this.autosaver.saveAsPageGoes();
    assert.deepEqual(this.texts(), [], "loaded");
    assert.deepEqual(this.statuses, []);

    this.write("Reeds and ice.");
    await this.autosaver.flush();
    await this.autosaver.flush();
    assert.deepEqual(this.texts(), ["Reeds and ice."], "saved");

    this.autosaver.forget();
    await this.autosaver.flush();
    assert.strictEqual(this.saves.length, 2, "unless that isn't known");
  });

  test("a change of the view alone never sends the words", async function (assert) {
    const views = [];
    let status = 200;
    pretender.put(
      "/npn-critique-reply/topics/1/draft/view.json",
      ({ requestBody }) => {
        views.push(JSON.parse(requestBody));
        return response(status, { success: "OK" });
      }
    );
    const look = (index) => {
      this.draft.selected_image_index = index;
      return this.autosaver.flush();
    };
    this.draft.selected_image_index = 0;
    this.autosaver.loaded({ ...this.draft }, "a.1");

    await look(2);
    await this.autosaver.flush();
    assert.strictEqual(views.length, 1);
    assert.strictEqual(views[0].version, "a.1");
    assert.deepEqual(views[0].view, { selected_image_index: 2 });
    assert.deepEqual(this.saves, []);
    assert.deepEqual(this.statuses, [], "nothing to tell the critic");

    status = 500;
    await look(1);
    assert.strictEqual(views.length, 2);
    assert.deepEqual(this.saves, [], "nor when it fails");
    assert.deepEqual(this.statuses, []);

    this.answer = () => response({ draft: { version: "b.1" } });
    this.write("Reeds and ice.");
    await look(0);
    assert.deepEqual(this.texts(), ["Reeds and ice."]);
    assert.strictEqual(this.saves[0].selected_image_index, 0);

    status = 200;
    await look(2);
    assert.strictEqual(views.at(-1).version, "b.1", "the draft saved last");
    assert.strictEqual(this.saves.length, 1);

    this.autosaver.forget();
    await look(1);
    assert.strictEqual(views.length, 3);
    assert.strictEqual(
      this.saves.length,
      2,
      "all of it, when it isn't known what is stored"
    );
  });

  test("a change that is undone while its save is on the way", async function (assert) {
    this.autosaver.loaded({ ...this.draft });
    this.held = [];
    this.write("Reeds and ice.");
    this.autosaver.flush();
    await waitUntil(() => this.held.length === 1);

    this.write("Reeds.");
    this.autosaver.flush();
    await waitUntil(() => this.held.length === 2);
    const [older, newer] = this.held;
    this.held = null;
    newer();
    await this.status(DRAFT_STATUS.SAVED);
    await this.autosaver.flush();
    assert.deepEqual(
      this.texts(),
      ["Reeds and ice.", "Reeds.", "Reeds."],
      "the older save can still replace it"
    );
    older();
    await waitUntil(() => this.saves.length === 4);
    await this.status(DRAFT_STATUS.SAVED);
  });

  test("what may not be stored is sent again", async function (assert) {
    this.answer = () => response(500, {});
    await this.autosaver.flush();
    this.answer = () => response({ draft: { posted: { id: 3 } } });
    await this.autosaver.flush();
    this.answer = () => response({ draft: {} });
    await this.autosaver.flush();
    assert.strictEqual(this.saves.length, 3, "refused, and then posted");

    this.autosaver.cancel();
    await this.autosaver.flush();
    assert.strictEqual(this.saves.length, 4, "deleted");
  });

  test("an older save counts for nothing when a newer one gets lost", async function (assert) {
    this.held = [];
    this.autosaver.flush();
    await waitUntil(() => this.held.length === 1);
    const [older] = this.held;
    this.held = null;
    this.write("Reeds and ice.");
    this.answer = () => response(500, {});
    await this.autosaver.flush();

    this.write("Reeds.");
    this.answer = () => response({ draft: {} });
    older();
    await this.status(DRAFT_STATUS.SAVED);
    await this.autosaver.flush();
    assert.deepEqual(this.texts(), ["Reeds.", "Reeds and ice.", "Reeds."]);
  });

  test("what an earlier workspace sent can still replace a save", async function (assert) {
    const earlier = new DraftAutosaver({
      topicId: 1,
      buildPayload: () => ({ overall_critique_text: "Fog." }),
    });
    this.held = [];
    const saving = earlier.flush();
    await waitUntil(() => this.held.length === 1);
    const [arrive] = this.held;
    this.held = null;
    await this.autosaver.flush();
    await this.autosaver.flush();
    assert.deepEqual(this.texts(), ["Fog.", "Reeds.", "Reeds."], "a save");
    arrive();
    await saving;

    let discarded;
    pretender.delete(
      "/npn-critique-reply/topics/1/draft.json",
      () => new Promise((resolve) => (discarded = resolve))
    );
    const discard = deleteDraft(1);
    await waitUntil(() => discarded);
    this.write("Reeds and ice.");
    await this.autosaver.flush();
    await this.autosaver.flush();
    assert.strictEqual(this.saves.length, 5, "a discard");
    discarded(response({ success: true }));
    await discard;
    await this.autosaver.flush();
    await this.autosaver.flush();
    assert.strictEqual(this.saves.length, 6, "neither");
  });

  test("a draft deleted meanwhile stays deleted", async function (assert) {
    let deletes = 0;
    pretender.delete("/npn-critique-reply/topics/1/draft.json", () => {
      deletes++;
      return response({ success: true });
    });
    this.held = [];
    this.autosaver.saveAsPageGoes();
    await waitUntil(() => this.held.length === 1);
    this.autosaver.cancel();
    await deleteDraft(1);
    assert.strictEqual(deletes, 1);

    this.held.pop()();
    await waitUntil(() => deletes === 2, {
      timeoutMessage: "the save brings the draft back",
    });
    assert.strictEqual(deletes, 2);
  });
});
