import { module, test } from "qunit";
import { richEditorLoads } from "discourse/plugins/discourse-npn-critique-reply/discourse/lib/npn-critique-reply-rich-editor";

const never = () => new Promise(() => {});

module("Unit | Lib | npn critique | rich editor", function () {
  test("waits for the editor's code", async function (assert) {
    await richEditorLoads(async () => assert.step("loaded"), 10);
    assert.verifySteps(["loaded"]);
  });

  test("gives up when the code is lost", async function (assert) {
    const lost = new TypeError("Importing a module script failed.");
    await assert.rejects(
      richEditorLoads(() => Promise.reject(lost), 10000),
      /Importing a module script failed/
    );
  });

  test("gives up when nothing comes", async function (assert) {
    await assert.rejects(richEditorLoads(never, 10), /didn't answer/);
  });
});
