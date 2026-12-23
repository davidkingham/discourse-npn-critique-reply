import { tracked } from "@glimmer/tracking";
import {
  click,
  find,
  render,
  settled,
  triggerEvent,
  triggerKeyEvent,
  waitFor,
  waitUntil,
} from "@ember/test-helpers";
import { module, test } from "qunit";
import { setupRenderingTest } from "discourse/tests/helpers/component-test";
import NpnCritiqueImageReference from "discourse/plugins/discourse-npn-critique-reply/discourse/components/npn-critique-image-reference";

const IMAGE = ".npn-critique-image-reference__img";
const FRAME = ".npn-critique-image-reference__frame";
const CANVAS = ".npn-critique-image-reference .konvajs-content";
const LARGE_VIEW = ".pswp";

const visualMode = tracked(null);
const pointerRecording = tracked(null);
const menuOpen = tracked(false);
const pressed = [];
const addPin = () => pressed.push("pin");
const addPathPoint = () => pressed.push("point");

async function renderReference() {
  await render(
    <template>
      <NpnCritiqueImageReference
        @eyePathCreating={{true}}
        @eyePathInteractionMode="points"
        @imageUrl="/images/d-logo-sketch.png"
        @menuOpen={{menuOpen.value}}
        @onAddEyePathPoint={{addPathPoint}}
        @onImageClick={{addPin}}
        @pointerRecording={{pointerRecording.value}}
        @visualMode={{visualMode.value}}
      />
    </template>
  );
  // The test page keeps it off screen, where a lazy image never loads.
  find(".npn-critique-image-reference__img").loading = "eager";
  await waitFor(".npn-critique-image-reference.is-enlargeable");
}

// One tap, with what a phone's browser sends for it: the touch, and then the
// mouse events of a click unless the page has dealt with the touch.
async function tap(selector) {
  const target = find(selector);
  const { left, top, width, height } = target.getBoundingClientRect();
  const at = { clientX: left + width / 2, clientY: top + height / 2 };
  const touch = new Touch({ identifier: 1, target, ...at });
  const options = { bubbles: true, cancelable: true, changedTouches: [touch] };

  target.dispatchEvent(
    new TouchEvent("touchstart", { ...options, touches: [touch] })
  );
  if (target.dispatchEvent(new TouchEvent("touchend", options))) {
    for (const type of ["mousedown", "mouseup", "click"]) {
      await triggerEvent(target, type, at);
    }
  }
  await settled();
}

// A press that starts on one thing and ends beside the photograph. The browser
// then sends the click to the box around both.
async function pressEndingBeside(start, meanwhile) {
  await triggerEvent(start, "pointerdown");
  meanwhile?.();
  await settled();
  await triggerEvent(FRAME, "click");
}

async function closed() {
  await waitUntil(() => !document.querySelector(LARGE_VIEW));
}

module(
  "Integration | Component | npn-critique-image-reference | larger view",
  function (hooks) {
    setupRenderingTest(hooks);

    hooks.beforeEach(function () {
      visualMode.value = null;
      pointerRecording.value = null;
      menuOpen.value = false;
      pressed.length = 0;
    });

    test("a press opens the photograph when no tool is chosen", async function (assert) {
      await renderReference();

      await click(IMAGE);
      await waitFor(`${LARGE_VIEW}--open`, { rootElement: document });

      await triggerKeyEvent(
        document.querySelector(LARGE_VIEW),
        "keydown",
        "Escape"
      );
      await closed();
      assert.dom(IMAGE).isFocused("focus returns to the photograph");
    });

    test("the empty space beside the photograph opens it too", async function (assert) {
      await renderReference();

      await pressEndingBeside(FRAME);
      await waitFor(`${LARGE_VIEW}--open`, { rootElement: document });
      window.pswp.close();
      await closed();

      const stays = (message) =>
        assert.dom(LARGE_VIEW, document.body).doesNotExist(message);

      await pressEndingBeside(IMAGE);
      stays("a stroke that started on the photograph");

      visualMode.value = "crop_suggestion";
      await settled();
      await pressEndingBeside(FRAME);
      stays("a tool is chosen");
      await pressEndingBeside(IMAGE, () => (visualMode.value = null));
      stays("a stroke that put its tool away");

      pointerRecording.value = {};
      await settled();
      await pressEndingBeside(FRAME);
      stays("a voice note is recording");
      pointerRecording.value = null;

      menuOpen.value = true;
      await settled();
      await pressEndingBeside(FRAME, () => (menuOpen.value = false));
      stays("the press closed a menu");
    });

    test("the keyboard can open it", async function (assert) {
      await renderReference();

      assert.dom(IMAGE).hasAttribute("role", "button");
      assert.dom(IMAGE).hasAttribute("tabindex", "0");
      assert.dom(IMAGE).hasAttribute("aria-label", /^View full size: ./);

      for (const key of ["Enter", " "]) {
        await triggerKeyEvent(IMAGE, "keydown", key);
        await waitFor(`${LARGE_VIEW}--open`, { rootElement: document });
        await triggerKeyEvent(
          document.querySelector(LARGE_VIEW),
          "keydown",
          "Escape"
        );
        await closed();
      }
    });

    test("a chosen tool keeps every press", async function (assert) {
      await renderReference();

      for (const mode of [
        "numbered_notes",
        "crop_suggestion",
        "eye_path",
        "attention_pull",
        "direction_arrow",
        "relationship_arrow",
      ]) {
        visualMode.value = mode;
        await settled();
        await click(IMAGE);

        assert.dom(IMAGE).doesNotHaveAttribute("role", `${mode}: not a button`);
        assert
          .dom(LARGE_VIEW, document.body)
          .doesNotExist(`${mode}: the press is for the tool`);
      }
    });

    test("one tap on a phone is one press", async function (assert) {
      await renderReference();

      for (const [mode, expected] of [
        ["numbered_notes", "pin"],
        ["eye_path", "point"],
      ]) {
        visualMode.value = mode;
        await settled();
        await waitFor(".npn-critique-image-reference.is-konva-active");
        await tap(CANVAS);
        assert.deepEqual(pressed.splice(0), [expected], mode);
      }

      visualMode.value = null;
      await settled();
      await tap(IMAGE);
      await waitFor(`${LARGE_VIEW}--open`, { rootElement: document });
      assert.deepEqual(pressed, [], "without a tool it opens the photograph");
      window.pswp.close();
      await closed();
    });

    test("a double tap on the X closes only the large view", async function (assert) {
      await renderReference();
      await click(IMAGE);
      await waitFor(`${LARGE_VIEW}--open`, { rootElement: document });

      // What lies under the X once the view has started to close.
      const under = document.createElement("button");
      let reached = 0;
      under.addEventListener("click", () => reached++);
      find(".npn-critique-image-reference").append(under);
      const press = (target, detail) =>
        target.dispatchEvent(
          new MouseEvent("click", { bubbles: true, cancelable: true, detail })
        );

      press(document.querySelector(`${LARGE_VIEW}__button--close`), 1);
      press(under, 2);
      assert.strictEqual(reached, 0, "the second tap stops at the view");

      await closed();
      await new Promise((resolve) => setTimeout(resolve, 500));
      press(under, 1);
      assert.strictEqual(reached, 1, "a later press goes through");
    });

    test("presses stay with a voice note while it records", async function (assert) {
      await renderReference();

      pointerRecording.value = {};
      await settled();
      await click(IMAGE);

      assert.dom(IMAGE).doesNotHaveAttribute("role");
      assert.dom(LARGE_VIEW, document.body).doesNotExist();
    });
  }
);
