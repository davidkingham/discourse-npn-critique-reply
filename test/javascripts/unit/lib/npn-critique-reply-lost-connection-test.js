import { setupTest } from "ember-qunit";
import { module, test } from "qunit";
import pretender from "discourse/tests/helpers/create-pretender";
import {
  postCritique,
  updateCritique,
} from "discourse/plugins/discourse-npn-critique-reply/discourse/lib/npn-critique-reply-api";
import { saveDraft } from "discourse/plugins/discourse-npn-critique-reply/discourse/lib/npn-critique-reply-drafts";
import { uploadProcessingExampleFile } from "discourse/plugins/discourse-npn-critique-reply/discourse/lib/npn-critique-reply-processing-example";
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
});
