import { trustHTML } from "@ember/template";
import {
  click,
  find,
  render,
  triggerKeyEvent,
  waitFor,
  waitUntil,
} from "@ember/test-helpers";
import { module, test } from "qunit";
import { setupRenderingTest } from "discourse/tests/helpers/component-test";
import { decorateCriticueReplyAnnotations } from "discourse/plugins/discourse-npn-critique-reply/discourse/lib/npn-critique-reply-annotation-badges";
import { decorateVoiceWalkthrough } from "discourse/plugins/discourse-npn-critique-reply/discourse/lib/npn-critique-reply-voice-walkthrough";

const FIRST = { short_url: "upload://firstPicture.png" };
const SECOND = { short_url: "upload://secondPicture.png" };

const picture = (base62, src) =>
  `<p><div class="lightbox-wrapper"><a class="lightbox" href="${src}" data-target-width="100" data-target-height="100"><img src="${src}" data-base62-sha1="${base62}"></a></div></p>`;

const PICTURES =
  picture("firstPicture", "/images/d-logo-sketch.png?first") +
  picture("secondPicture", "/images/d-logo-sketch.png?second");

const pin = (number, extra) => ({ kind: "pin", number, ...extra });

const badge = (label) => `.npn-annotation-badge[data-label="${label}"]`;

async function renderPost(html, post) {
  const cooked = trustHTML(html);
  await render(
    <template>
      <div class="cooked">{{cooked}}</div>
    </template>
  );
  decorateCriticueReplyAnnotations(find(".cooked"), { model: post });
  decorateVoiceWalkthrough(find(".cooked"), { model: post });
}

async function openPicture() {
  await waitFor(".pswp--open", { rootElement: document });
  const src = document.querySelector(
    ".pswp__item[aria-hidden='false'] .pswp__img"
  )?.src;
  document.querySelector(".pswp__button--close").click();
  await waitUntil(() => !document.querySelector(".pswp"));
  return src?.split("?")[1];
}

module("Integration | Lib | npn annotation badges", function (hooks) {
  setupRenderingTest(hooks);

  test("a marker opens the marked-up picture it refers to", async function (assert) {
    await renderPost(`${PICTURES}<p>[1], [A1] and [Crop]. Then [2].</p>`, {
      npn_visual_notes: {
        visual_output: FIRST,
        sources: [
          { image_index: 0, visual_output: FIRST },
          { image_index: 2, visual_output: SECOND },
        ],
        annotations: [
          pin(1),
          { kind: "area_note", label: "A1" },
          { kind: "crop" },
          pin(2, { image_index: 2 }),
        ],
      },
    });

    for (const [label, expected] of [
      ["1", "first"],
      ["A1", "first"],
      ["Crop", "first"],
      ["2", "second"],
    ]) {
      await click(badge(label));
      assert.strictEqual(await openPicture(), expected, `press on ${label}`);
    }
  });

  test("the keyboard can open it", async function (assert) {
    await renderPost(`${PICTURES}<p>[1]</p>`, {
      npn_visual_notes: { visual_output: FIRST, annotations: [pin(1)] },
    });

    assert.dom(badge("1")).hasAttribute("role", "button");
    assert.dom(badge("1")).hasAttribute("tabindex", "0");
    assert
      .dom(badge("1"))
      .hasAttribute("title", "See 1 on the marked-up image");

    for (const key of ["Enter", " "]) {
      await triggerKeyEvent(badge("1"), "keydown", key);
      assert.strictEqual(await openPicture(), "first");
    }
  });

  test("a marker with no marked-up picture stays plain", async function (assert) {
    await renderPost(`${PICTURES}<p>[1], [2] and [A9]</p>`, {
      npn_visual_notes: {
        sources: [
          { image_index: 0, visual_output: null },
          { image_index: 1, visual_output: SECOND },
        ],
        annotations: [pin(1), pin(2, { image_index: 1 })],
      },
    });

    assert.dom(badge("2")).hasAttribute("role", "button");
    for (const label of ["1", "A9"]) {
      assert.dom(badge(label)).exists();
      assert.dom(badge(label)).doesNotHaveAttribute("role");
      assert.dom(badge(label)).doesNotHaveAttribute("tabindex");
    }
  });

  test("a marker with a moment in the voice note still jumps there", async function (assert) {
    await renderPost(
      `${PICTURES}<audio src="/note.m4a"></audio><p>[1] and [2]</p>`,
      {
        npn_visual_notes: {
          visual_output: FIRST,
          annotations: [
            pin(1, { x_pct: 50, y_pct: 50 }),
            pin(2, { x_pct: 5, y_pct: 5 }),
          ],
        },
        npn_voice_note: {
          stage_image_url: "/images/d-logo-sketch.png",
          duration_ms: 9000,
          timeline: {
            points: [0, 500, 500, 4000, 500, 500],
            presses: [1000],
          },
        },
      }
    );
    find("audio").play = () => Promise.resolve();

    assert.dom(badge("1")).hasAttribute("title", /^Hear the critic/);
    await click(badge("1"));
    assert.dom(".pswp", document.body).doesNotExist();

    await click(badge("2"));
    assert.strictEqual(await openPicture(), "first");
  });
});
