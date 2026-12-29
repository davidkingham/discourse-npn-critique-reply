import { tracked } from "@glimmer/tracking";
import { getOwner } from "@ember/owner";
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
import ModalContainer from "discourse/components/modal-container";
import { setupRenderingTest } from "discourse/tests/helpers/component-test";
import pretender, { response } from "discourse/tests/helpers/create-pretender";
import NpnCritiqueReplyModal from "discourse/plugins/discourse-npn-critique-reply/discourse/components/modal/npn-critique-reply-modal";
import NpnCritiqueProcessingExampleImage from "discourse/plugins/discourse-npn-critique-reply/discourse/components/npn-critique-processing-example-image";

const WORKSPACE = ".npn-critique-reply-modal";
const EXAMPLE_BOX = `${WORKSPACE}__processing-example-large`;
const EXAMPLE = `${EXAMPLE_BOX}-img`;
const PHOTOGRAPH = ".npn-critique-image-reference__img";
const LARGE_VIEW = ".pswp";

const PHOTOGRAPH_URL = "/images/d-logo-sketch.png";
const EXAMPLE_URL = "/images/d-logo-sketch-small.png";

const METADATA = {
  image_versions: {
    default_key: "original",
    versions: [{ key: "original", kind: "original", url: PHOTOGRAPH_URL }],
  },
};

const TOPIC = {
  id: 1,
  user_id: 2,
  title: "Frosted reeds",
  npn_critique_reply: METADATA,
  details: { can_create_post: true },
};

const POST = {
  id: 3,
  raw: "The reeds glow.",
  npn_processing_example: { example_upload: { url: EXAMPLE_URL } },
};

// The images and the large view's code come from the test server. On a busy
// machine that can take longer than the second that a wait gets by default.
const PATIENTLY = { timeout: 10000 };

// The path of the image that the large view shows.
async function openedImage() {
  await waitFor(`${LARGE_VIEW}--open`, {
    rootElement: document,
    ...PATIENTLY,
  });
  const image = document.querySelector(
    `${LARGE_VIEW}__img:not([class*=placeholder])`
  );
  return new URL(image.src).pathname;
}

async function close() {
  await triggerKeyEvent(
    document.querySelector(LARGE_VIEW),
    "keydown",
    "Escape"
  );
  await waitUntil(() => !document.querySelector(LARGE_VIEW), PATIENTLY);
}

module(
  "Integration | Component | npn-critique-processing-example-image",
  function (hooks) {
    setupRenderingTest(hooks);

    test("each large image in the workspace opens itself", async function (assert) {
      Object.assign(getOwner(this).lookup("service:site-settings"), {
        npn_critique_reply_enabled: true,
        npn_critique_reply_enabled_category_ids: "",
        npn_critique_reply_processing_examples_enabled: true,
        npn_critique_reply_visual_notes_enabled: true,
        npn_critique_reply_server_drafts_enabled: false,
      });

      pretender.get("/posts/3.json", () => response(POST));

      await render(<template><ModalContainer /></template>);
      getOwner(this)
        .lookup("service:modal")
        .show(NpnCritiqueReplyModal, {
          model: { topic: TOPIC, metadata: METADATA, editingPost: POST },
        });
      await settled();
      await waitFor(`${EXAMPLE_BOX}.is-enlargeable`, PATIENTLY);

      await click(EXAMPLE);
      assert.strictEqual(await openedImage(), EXAMPLE_URL);

      await close();
      assert.dom(WORKSPACE).exists("Escape closes only the large view");
      assert.dom(EXAMPLE).isFocused("focus returns to the example");

      await click(EXAMPLE_BOX);
      assert.strictEqual(
        await openedImage(),
        EXAMPLE_URL,
        "so does the empty space beside it"
      );
      await close();

      const [photograph] = document.querySelectorAll(
        `${WORKSPACE}__large-image-view button`
      );
      await click(photograph);
      // The test page keeps it off screen, where a lazy image never loads.
      find(PHOTOGRAPH).loading = "eager";
      await waitFor(
        ".npn-critique-image-reference.is-enlargeable",
        PATIENTLY
      );

      await click(PHOTOGRAPH);
      assert.strictEqual(await openedImage(), PHOTOGRAPH_URL);
      await close();
    });

    test("the keyboard opens it, and a recording voice note keeps presses", async function (assert) {
      const recording = tracked(null);
      await render(
        <template>
          <NpnCritiqueProcessingExampleImage
            @alt="A darker sky"
            @imageUrl={{EXAMPLE_URL}}
            @pointerRecording={{recording.value}}
          />
        </template>
      );
      await waitFor(`${EXAMPLE_BOX}.is-enlargeable`, PATIENTLY);

      assert.dom(EXAMPLE).hasAttribute("role", "button");
      assert.dom(EXAMPLE).hasAttribute("tabindex", "0");
      assert
        .dom(EXAMPLE)
        .hasAttribute("aria-label", "View full size: A darker sky");

      for (const key of ["Enter", " "]) {
        await triggerKeyEvent(EXAMPLE, "keydown", key);
        await openedImage();
        await close();
      }

      recording.value = {};
      await settled();
      await click(EXAMPLE);
      await click(EXAMPLE_BOX);

      assert.dom(EXAMPLE).doesNotHaveAttribute("role");
      assert.dom(LARGE_VIEW, document.body).doesNotExist();
    });
  }
);
