import { module, test } from "qunit";
import { readVoiceCritique } from "discourse/plugins/discourse-npn-critique-reply/discourse/lib/npn-critique-reply-voice-note";

const EMBED = "![Voice critique|audio](upload://first.m4a)";
const REPLACED = "![Voice critique|audio](upload://second.m4a)";
const IMAGE = "![reeds|690x460](upload://reeds.jpeg)";

const versions = [
  { key: "original", kind: "original", label: "Original", url: "/up/a.jpg" },
  { key: "revision_1", kind: "revision", label: "Revision 1", url: "/up/b.jpg" },
  { key: "revision_2", kind: "revision", label: "Revision 2", url: "/up/c.jpg" },
];
const payload = {
  upload: { short_url: "upload://first.m4a", url: "/up/first.m4a" },
  duration_ms: 4000,
  timeline: { points: [0, 10, 10, 90, 20, 20], presses: [] },
  image_index: 0,
  stage_image_url: "https://cdn.example.com/up/b.jpg",
};
const read = (raw, more = {}) =>
  readVoiceCritique({ raw, payload, versions, ...more });

module("Unit | Lib | npn critique | read a voice critique", function () {
  test("words and recording come apart", function (assert) {
    const { text, voiceNote } = read(`The reeds glow.\n\n${EMBED}`);
    assert.strictEqual(text, "The reeds glow.");
    assert.strictEqual(voiceNote.shortUrl, "upload://first.m4a");
    assert.strictEqual(voiceNote.durationSeconds, 4);
    assert.deepEqual(voiceNote.timeline.points, payload.timeline.points);

    assert.strictEqual(read(EMBED).text, "", "only a recording");
  });

  test("the post wins over what is stored", function (assert) {
    assert.strictEqual(
      read("The reeds glow.").voiceNote,
      null,
      "a recording that was taken out"
    );

    const quoted = `[quote="Heron"]\n${REPLACED}\n[/quote]\n\nI agree.`;
    const { text, voiceNote } = read(quoted);
    assert.strictEqual(voiceNote, null, "somebody else's isn't the critic's");
    assert.strictEqual(text, quoted);
  });

  test("everything else stays in the text", function (assert) {
    assert.strictEqual(
      read(`The reeds glow.\n\n${EMBED}\n\n${IMAGE}\n\nLook here.`).text,
      `The reeds glow.\n\n${IMAGE}\n\nLook here.`
    );

    const { text, voiceNote } = read(`${REPLACED}\n\n${EMBED}`);
    assert.strictEqual(text, REPLACED);
    assert.strictEqual(voiceNote.shortUrl, "upload://first.m4a");
  });

  test("the version of the photograph", function (assert) {
    const revised = read(`Regarding Revision 2:\n\nWarmer.\n\n${EMBED}`);
    assert.strictEqual(revised.text, "Warmer.");
    assert.strictEqual(revised.versionKey, "revision_2");

    assert.strictEqual(
      read(EMBED).versionKey,
      "revision_1",
      "the one that the pointer moves over"
    );

    const plain = { payload: { upload: payload.upload } };
    assert.strictEqual(read(EMBED, plain).versionKey, "original");
    assert.strictEqual(read(EMBED, { versions: [] }).versionKey, null);
  });
});
