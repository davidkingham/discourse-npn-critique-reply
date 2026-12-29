import { getOwner } from "@ember/owner";
import { setupTest } from "ember-qunit";
import { module, test } from "qunit";
import sinon from "sinon";
import { watchComposerRequests } from "discourse/plugins/discourse-npn-critique-reply/discourse/lib/npn-critique-reply-lost-answer";
import { i18n } from "discourse-i18n";

// The parts of Discourse that this leans on. Without one of them, a request goes
// on as Discourse sends it.
module("Unit | Lib | npn critique | lost answer", function (hooks) {
  setupTest(hooks);

  hooks.beforeEach(function () {
    this.composer = getOwner(this).lookup("service:composer");
    getOwner(this).lookup(
      "service:site-settings"
    ).npn_critique_reply_enabled = true;
    watchComposerRequests((prefilter) => (this.prefilter = prefilter));

    this.touches = (type, url, composeState = "saving") => {
      this.composer.set("model", { composeState });
      const error = () => {};
      const options = { type, url, error, xhr: () => new XMLHttpRequest() };
      this.prefilter(options, options, { abort() {} });
      return options.error !== error;
    };
  });

  hooks.afterEach(function () {
    this.composer.set("model", null);
  });

  test("only what the reply box sends to save", function (assert) {
    for (const [type, url] of [
      ["POST", "/posts"],
      ["PUT", "/posts/12"],
      ["PUT", "/t/the-old-bridge/280"],
      ["PUT", "/t/280/tags"],
      ["GET", "/session/csrf"],
    ]) {
      assert.true(this.touches(type, url), `${type} ${url}`);
      assert.false(this.touches(type, url, "open"), `${type} ${url} otherwise`);
    }
    for (const [type, url] of [
      ["GET", "/posts/12"],
      ["POST", "/posts/12/flag"],
      ["PUT", "/posts/12/wiki"],
      ["PUT", "/t/280/status"],
      ["POST", "/drafts.json"],
      ["POST", "/uploads.json"],
      ["GET", "https://example.com/session/csrf-x"],
    ]) {
      assert.false(this.touches(type, url), `${type} ${url}`);
    }
  });

  test("a box that is closed says so with the next one", function (assert) {
    const answered = (whileWaiting) => {
      this.composer.set("model", { composeState: "saving" });
      const error = sinon.spy();
      const options = { type: "POST", url: "/posts", error };
      this.prefilter(options, options, {});
      whileWaiting();
      options.error({ readyState: 0, status: 0 });
      return error.firstCall.args[0].responseJSON.message;
    };
    const words = (key) => i18n(`npn_critique_reply.lost_answer.${key}`);
    assert.strictEqual(
      answered(() => {}),
      words("not_sent")
    );
    assert.strictEqual(
      answered(() => this.composer.set("model", null)),
      words("closed")
    );
    assert.strictEqual(
      answered(() => this.composer.set("model", { composeState: "open" })),
      words("closed"),
      "another one is open"
    );
  });

  test("nothing when Discourse has changed", function (assert) {
    this.composer.set("model", null);
    const options = { type: "POST", url: "/posts" };
    this.prefilter(options, options, {});
    assert.deepEqual(options, { type: "POST", url: "/posts" });

    sinon.stub(getOwner(this), "lookup").throws(new Error("gone"));
    this.prefilter(options, options, {});
    assert.deepEqual(options, { type: "POST", url: "/posts" });

    watchComposerRequests(null);
    assert.true(true, "no jQuery is no error");
  });
});
