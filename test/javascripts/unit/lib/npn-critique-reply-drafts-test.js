import { setupTest } from "ember-qunit";
import { module, test } from "qunit";
import pretender, { response } from "discourse/tests/helpers/create-pretender";
import {
  deleteDraft,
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
});
