import { tracked } from "@glimmer/tracking";
import {
  find,
  render,
  settled,
  triggerEvent,
  waitFor,
} from "@ember/test-helpers";
import { module, test } from "qunit";
import { setupRenderingTest } from "discourse/tests/helpers/component-test";
import NpnCritiqueImageReference from "discourse/plugins/discourse-npn-critique-reply/discourse/components/npn-critique-image-reference";

const CANVAS = ".npn-critique-image-reference .konvajs-content";

const visualMode = tracked(null);
const areaShapeMode = tracked("oval");
const aspectRatio = tracked("free");
const marks = [];
const addMark = (...numbers) => marks.push(numbers);
const addPath = (points) => marks.push(points);

// To the nearest ten percent: the test page is small, and a mouse event only
// has whole pixels.
const ten = (value) => Math.round(value / 10) * 10;
const rounded = (value) =>
  Array.isArray(value)
    ? value.map(rounded)
    : typeof value === "number"
      ? ten(value)
      : [ten(value.xPct), ten(value.yPct)];

// All that is drawn on the photograph, a half-finished stroke too.
const drawn = () => window.Konva.stages.at(-1).toJSON();

// The mouse, at a place in percent of the photograph. Beyond its edges the
// events go to the page.
function mouse(type, [x, y], options = { buttons: 1 }) {
  const { left, top, width, height } = find(CANVAS).getBoundingClientRect();
  const inside = x >= 0 && x <= 100 && y >= 0 && y <= 100;
  return triggerEvent(inside ? CANVAS : document.body, type, {
    clientX: left + (width * x) / 100,
    clientY: top + (height * y) / 100,
    ...options,
  });
}

async function draw(...places) {
  await mouse("mousedown", places[0]);
  for (const place of places) {
    await mouse("mousemove", place);
  }
  await mouse("mouseup", places.at(-1), { buttons: 0 });
}

module("Integration | Component | npn critique | strokes", function (hooks) {
  setupRenderingTest(hooks);

  hooks.beforeEach(async function () {
    visualMode.value = null;
    areaShapeMode.value = "oval";
    aspectRatio.value = "free";
    marks.length = 0;

    await render(
      <template>
        <NpnCritiqueImageReference
          @areaShapeMode={{areaShapeMode.value}}
          @cropAspectRatio={{aspectRatio.value}}
          @eyePathCreating={{true}}
          @eyePathInteractionMode="stroke"
          @imageUrl="/images/d-logo-sketch.png"
          @onAddAttentionPull={{addMark}}
          @onAddAttentionPullPath={{addPath}}
          @onAddCrop={{addMark}}
          @onAddDirectionArrow={{addMark}}
          @onAddRelationshipArrow={{addMark}}
          @onAddStrongArea={{addMark}}
          @onAddStrongAreaPath={{addPath}}
          @onCommitEyePath={{addPath}}
          @visualMode={{visualMode.value}}
        />
      </template>
    );
    // The test page keeps it off screen, where a lazy image never loads.
    find(".npn-critique-image-reference__img").loading = "eager";

    this.choose = async (mode) => {
      visualMode.value = mode;
      await settled();
      await waitFor(".npn-critique-image-reference.is-konva-active");
    };
  });

  test("a stroke that leaves the photograph ends at its edge", async function (assert) {
    for (const [mode, upLeft, downRight] of [
      ["crop_suggestion", [0, 0, 60, 70], [60, 70, 40, 30]],
      ["attention_pull", [0, 0, 60, 70], [60, 70, 40, 30]],
      ["strong_area", [0, 0, 60, 70], [60, 70, 40, 30]],
      ["direction_arrow", [60, 70, 0, 0], [60, 70, 100, 100]],
      ["relationship_arrow", [60, 70, 0, 0], [60, 70, 100, 100]],
    ]) {
      await this.choose(mode);
      const before = drawn();

      await draw([60, 70], [40, 40], [-30, -20]);
      assert.deepEqual(rounded(marks.splice(0)), [upLeft], `${mode}: up left`);

      await draw([60, 70], [80, 80], [130, 120]);
      assert.deepEqual(
        rounded(marks.splice(0)),
        [downRight],
        `${mode}: down right`
      );

      await mouse("mousemove", [50, 50], { buttons: 0 });
      assert.strictEqual(drawn(), before, `${mode}: nothing follows the mouse`);
    }
  });

  test("a drawn path that leaves the photograph ends at its edge", async function (assert) {
    areaShapeMode.value = "path";
    for (const mode of ["eye_path", "attention_pull", "strong_area"]) {
      await this.choose(mode);
      await draw([60, 80], [60, 20], [-30, 20], [-30, 60]);
      const paths = rounded(marks.splice(0));
      assert.strictEqual(paths.length, 1, `${mode}: one mark`);
      assert.deepEqual(
        [paths[0][0], paths[0].at(-1)],
        [
          [60, 80],
          [0, 60],
        ],
        mode
      );
    }
  });

  test("a crop with a fixed ratio stays in the photograph", async function (assert) {
    await this.choose("crop_suggestion");
    aspectRatio.value = "1:1";
    await settled();
    await draw([50, 50], [40, 40], [-200, 45]);

    const [[x, y, width, height]] = marks;
    const stage = find(CANVAS).getBoundingClientRect();
    assert.true(Math.min(x, y) >= 0, "inside the photograph");
    assert.strictEqual(
      Math.round(x + width),
      50,
      "it ends where the stroke began"
    );
    assert.true(
      Math.abs(width * stage.width - height * stage.height) < stage.width,
      "it is square"
    );
  });

  test("an outline can end where it began", async function (assert) {
    areaShapeMode.value = "path";
    for (const mode of ["attention_pull", "strong_area"]) {
      await this.choose(mode);
      await draw([20, 20], [80, 20], [80, 80], [20, 80], [20, 20]);
      assert.strictEqual(marks.splice(0).length, 1, `${mode}: one mark`);

      await draw([20, 20], [21, 20], [20, 20]);
      assert.deepEqual(marks, [], `${mode}: a tap adds nothing`);
    }
  });

  test("a release that the page doesn't hear", async function (assert) {
    await this.choose("direction_arrow");
    const before = drawn();
    // The browser tells of the mouse's return in more than one event.
    const comeBack = async (place) => {
      await mouse("pointermove", place, { buttons: 0 });
      await mouse("mousemove", place, { buttons: 0 });
    };

    await mouse("mousedown", [20, 20]);
    await mouse("mousemove", [70, 80]);
    await comeBack([40, 30]);
    assert.deepEqual(
      rounded(marks.splice(0)),
      [[20, 20, 70, 80]],
      "the stroke ends where it was last seen"
    );

    await mouse("mousedown", [20, 20], { button: 2, buttons: 2 });
    await comeBack([70, 80]);
    assert.deepEqual(marks, [], "a right click for the menu draws nothing");
    assert.strictEqual(drawn(), before, "nothing follows the mouse");
  });

  test("a touch that the system interrupts", async function (assert) {
    await this.choose("direction_arrow");
    const { left, top, width, height } = find(CANVAS).getBoundingClientRect();
    const touch = (type, x, y) => {
      const touches = [
        {
          identifier: 1,
          clientX: left + (width * x) / 100,
          clientY: top + (height * y) / 100,
        },
      ];
      return triggerEvent(CANVAS, type, { touches, changedTouches: touches });
    };

    await touch("touchstart", 20, 20);
    await touch("touchmove", 70, 80);
    // The next tap, on a button: browsers send a mouse event with it.
    await mouse("mousemove", [-30, 50], { buttons: 0 });
    assert.deepEqual(marks, [], "a tap elsewhere doesn't finish the stroke");

    await touch("touchend", 70, 80);
    assert.deepEqual(rounded(marks), [[20, 20, 70, 80]], "a release does");
  });
});
