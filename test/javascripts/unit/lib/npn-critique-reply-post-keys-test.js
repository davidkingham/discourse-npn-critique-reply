import { setupTest } from "ember-qunit";
import { module, test } from "qunit";
import PostKeys from "discourse/plugins/discourse-npn-critique-reply/discourse/lib/npn-critique-reply-post-keys";

const keyOf = (version) => version.split(".")[0];

module("Unit | Lib | npn critique | post keys", function (hooks) {
  setupTest(hooks);

  test("every press has its own key, and names the ones before", function (assert) {
    const keys = new PostKeys();
    assert.deepEqual(keys.pressed, []);
    const first = keys.press("Reeds.");
    const second = keys.press("Reeds and ice.");

    assert.strictEqual(first.keys.length, 1);
    assert.deepEqual(second.keys.slice(0, 1), first.keys);
    assert.strictEqual(new Set(second.keys).size, 2);
    assert.deepEqual(keys.pressed, second.keys);
    assert.true(/^[a-zA-Z0-9-]{16,40}$/.test(first.keys[0]), "as the server");
    assert.notDeepEqual(new PostKeys().press("Reeds.").keys, first.keys);
  });

  test("a draft belongs to the press that sent its words", function (assert) {
    const keys = new PostKeys();
    const before = keys.save("Reeds.");
    const [first] = keys.press("Reeds.").keys;
    const same = keys.save("Reeds.");
    const more = keys.save("Reeds and ice.");

    assert.strictEqual(keyOf(before.version), first);
    assert.strictEqual(keyOf(same.version), first);
    assert.notStrictEqual(keyOf(more.version), first);
    assert.deepEqual(more.keys, [first, keyOf(more.version)]);
    assert.strictEqual(
      new Set([before, same, more].map((save) => save.version)).size,
      3
    );
    assert.true(keys.isUnchangedSince(first, "Reeds."));
    assert.false(keys.isUnchangedSince(first, "Reeds and ice."));
    assert.false(keys.isUnchangedSince("another", "Reeds."));
  });

  test("after an update, the post may hold other words than the press", function (assert) {
    const keys = new PostKeys();
    const [first] = keys.press("Reeds.").keys;
    keys.replacePressed();
    assert.false(keys.isUnchangedSince(first, "Reeds."));
    assert.notStrictEqual(keyOf(keys.save("Reeds.").version), first);
    assert.deepEqual(keys.pressed, [first]);
  });

  test("a restored draft brings the keys of its words", function (assert) {
    const keys = new PostKeys();
    assert.false("version" in keys.posted, "there was no draft");

    const opened = { version: "earlier.2", keys: ["earlier"] };
    keys.openedWith(opened);
    assert.deepEqual(keys.press("Reeds.").draft, opened);
    assert.strictEqual(keys.posted.version, "earlier.2");
    assert.strictEqual(keys.save("Reeds and ice.").keys[0], "earlier");

    const older = new PostKeys();
    older.openedWith({ overall_critique_text: "Reeds." });
    assert.strictEqual(older.posted.version, "", "a draft without a version");
  });
});
