import { module, test } from "qunit";
import sinon from "sinon";
import {
  SILENCE_MS,
  whenSilent,
} from "discourse/plugins/discourse-npn-critique-reply/discourse/lib/npn-critique-reply-silence";

module("Unit | Lib | npn critique | silence", function (hooks) {
  hooks.beforeEach(function () {
    this.clock = sinon.useFakeTimers({
      toFake: ["setTimeout", "clearTimeout", "Date"],
    });
    this.xhr = new EventTarget();
    this.xhr.upload = new EventTarget();
    this.stop = sinon.spy();
    whenSilent(this.xhr, this.stop);
  });

  hooks.afterEach(function () {
    this.clock.restore();
  });

  test("a slow request that is getting there isn't stopped", function (assert) {
    for (const target of [this.xhr.upload, this.xhr]) {
      for (let i = 0; i < 20; i++) {
        this.clock.tick(SILENCE_MS - 1);
        target.dispatchEvent(new Event("progress"));
      }
    }
    this.xhr.upload.dispatchEvent(new Event("load"));
    this.clock.tick(SILENCE_MS - 1);
    this.xhr.dispatchEvent(new Event("loadend"));
    this.clock.tick(SILENCE_MS * 2);
    assert.false(this.stop.called);
  });

  test("a silent one is, once", function (assert) {
    this.clock.tick(SILENCE_MS * 3);
    assert.true(this.stop.calledOnce);
  });

  test("a file that is on its way has longer", function (assert) {
    const waits = (type, loaded, seconds) => {
      this.stop.resetHistory();
      this.xhr.upload.dispatchEvent(new ProgressEvent(type, { loaded }));
      this.clock.tick(SILENCE_MS + (seconds - 1) * 1000);
      assert.false(this.stop.called);
      this.clock.tick(1000);
      assert.true(this.stop.calledOnce);
    };
    waits("progress", 400 * 1000, 30);
    waits("load", 400 * 1000, 100);
    waits("load", 10 * 1000 * 1000, 250);
  });

  test("a page that slept waits again first", function (assert) {
    this.clock.setSystemTime(SILENCE_MS * 5);
    this.clock.tick(SILENCE_MS);
    assert.false(this.stop.called);
    this.clock.tick(SILENCE_MS);
    assert.true(this.stop.calledOnce);
  });
});
