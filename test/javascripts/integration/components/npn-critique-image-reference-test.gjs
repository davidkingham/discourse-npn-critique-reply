import { tracked } from "@glimmer/tracking";
import {
  click,
  find,
  render,
  settled,
  triggerKeyEvent,
  waitFor,
  waitUntil,
} from "@ember/test-helpers";
import { module, test } from "qunit";
import { setupRenderingTest } from "discourse/tests/helpers/component-test";
import NpnCritiqueImageReference from "discourse/plugins/discourse-npn-critique-reply/discourse/components/npn-critique-image-reference";

const IMAGE = ".npn-critique-image-reference__img";
const LARGE_VIEW = ".pswp";

const visualMode = tracked(null);
const pointerRecording = tracked(null);

async function renderReference() {
  await render(
    <template>
      <NpnCritiqueImageReference
        @imageUrl="/images/d-logo-sketch.png"
        @pointerRecording={{pointerRecording.value}}
        @visualMode={{visualMode.value}}
      />
    </template>
  );
  // The test page keeps it off screen, where a lazy image never loads.
  find(".npn-critique-image-reference__img").loading = "eager";
  await waitFor(".npn-critique-image-reference.is-enlargeable");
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
    });

    test("a press opens the photograph when no tool is chosen", async function (assert) {
      await renderReference();

      await click(IMAGE);
      await waitFor(`${LARGE_VIEW}--open`, { rootElement: document });

      // What the workspace around it would hear.
      let heard = 0;
      const listener = () => heard++;
      document.documentElement.addEventListener("keydown", listener, true);
      await triggerKeyEvent(
        document.querySelector(LARGE_VIEW),
        "keydown",
        "Escape"
      );
      await closed();
      document.documentElement.removeEventListener("keydown", listener, true);

      assert.strictEqual(
        heard,
        0,
        "Escape closes the large view and stops there"
      );
      assert.dom(IMAGE).isFocused("focus returns to the photograph");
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
