import { module, test } from "qunit";
import { parseVoiceNoteFromRaw } from "discourse/plugins/discourse-npn-critique-reply/discourse/lib/npn-critique-reply-voice-note";

const QUOTED = `[quote="Heron"]
[quote="Moss"]
The reeds glow.
[/quote]

![Voice critique|audio](upload://herons.m4a)
[/quote]`;

module("Unit | Lib | npn critique | find a posted voice note", function () {
  test("a recording in a quote is somebody else's", function (assert) {
    assert.strictEqual(parseVoiceNoteFromRaw(`${QUOTED}\n\nI agree.`), null);
  });

  test("the critic's own stands outside the quotes", function (assert) {
    const own = "![Voice critique|audio](upload://own.m4a)";
    assert.strictEqual(
      parseVoiceNoteFromRaw(`${QUOTED}\n\nI agree.\n\n${own}\n\n${QUOTED}`)
        .shortUrl,
      "upload://own.m4a"
    );
  });
});
