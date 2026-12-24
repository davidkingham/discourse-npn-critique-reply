import { setupTest } from "ember-qunit";
import { module, test } from "qunit";
import sinon from "sinon";
import { setLogoffCallback } from "discourse/lib/ajax";
import pretender from "discourse/tests/helpers/create-pretender";
import {
  postCritique,
  updateCritique,
} from "discourse/plugins/discourse-npn-critique-reply/discourse/lib/npn-critique-reply-api";
import {
  loadDraft,
  saveDraft,
} from "discourse/plugins/discourse-npn-critique-reply/discourse/lib/npn-critique-reply-drafts";
import { uploadProcessingExampleFile } from "discourse/plugins/discourse-npn-critique-reply/discourse/lib/npn-critique-reply-processing-example";
import { SILENCE_MS } from "discourse/plugins/discourse-npn-critique-reply/discourse/lib/npn-critique-reply-silence";
import { uploadVisualNotesBlob } from "discourse/plugins/discourse-npn-critique-reply/discourse/lib/npn-critique-reply-visual-notes";

// What the browser reports when a request never gets through.
function loseConnection(request) {
  setTimeout(() => request.abort());
  return new Promise(() => {});
}

module("Unit | Lib | npn critique | lost connection", function (hooks) {
  setupTest(hooks);

  test("every save and upload ends with an error", async function (assert) {
    for (const method of ["post", "put"]) {
      pretender[method]("/npn-critique-reply/*path", loseConnection);
    }
    pretender.post("/uploads.json", loseConnection);

    const file = new File(["pixels"], "reeds.jpg", { type: "image/jpeg" });
    for (const [name, send] of Object.entries({
      "a new critique": () => postCritique(1, "The reeds glow."),
      "an edit": () => updateCritique(3, "The reeds glow."),
      "a draft": () => saveDraft(1, {}),
      "a processing example": () =>
        uploadProcessingExampleFile(file, "reeds.jpg"),
      "a marked-up image or a voice note": () =>
        uploadVisualNotesBlob(file, "reeds.jpg"),
    })) {
      await assert.rejects(send(), undefined, name);
    }
  });

  test("a save or upload that goes silent ends too", async function (assert) {
    const silence = () => new Promise(() => {});
    pretender.put("/npn-critique-reply/*path", silence);
    pretender.post("/uploads.json", silence);
    const clock = sinon.useFakeTimers({
      toFake: ["setTimeout", "clearTimeout", "Date"],
    });
    try {
      for (const [name, send] of Object.entries({
        "a draft": () => saveDraft(1, {}),
        "an upload": () => uploadVisualNotesBlob(new Blob(["pixels"]), "a.jpg"),
      })) {
        const sent = send();
        let ended = false;
        sent.catch(() => {}).finally(() => (ended = true));
        await clock.tickAsync(SILENCE_MS - 1000);
        assert.false(ended, `${name} waits first`);
        await clock.tickAsync(2000);
        await assert.rejects(sent, undefined, name);
      }
    } finally {
      clock.restore();
    }
  });

  test("nothing is uploaded or loaded for a member who is signed out", async function (assert) {
    const signedOut = () => [403, { "Discourse-Logged-Out": "1" }, "[]"];
    pretender.post("/uploads.json", signedOut);
    pretender.get("/npn-critique-reply/*path", signedOut);
    setLogoffCallback(() => {});

    const file = new File(["pixels"], "reeds.jpg", { type: "image/jpeg" });
    for (const [name, send] of Object.entries({
      "a processing example": () =>
        uploadProcessingExampleFile(file, "reeds.jpg"),
      "a marked-up image or a voice note": () =>
        uploadVisualNotesBlob(file, "reeds.jpg"),
      "a draft": () => loadDraft(1),
    })) {
      await assert.rejects(send(), undefined, name);
    }
    setLogoffCallback(null);
  });
});
