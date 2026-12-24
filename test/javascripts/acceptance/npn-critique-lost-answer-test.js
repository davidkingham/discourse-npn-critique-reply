import { click, fillIn, visit, waitFor } from "@ember/test-helpers";
import { test } from "qunit";
import { cloneJSON } from "discourse/lib/object";
import topicFixtures from "discourse/tests/fixtures/topic";
import { acceptance } from "discourse/tests/helpers/qunit-helpers";
import { i18n } from "discourse-i18n";
import { forgetLostAnswers } from "discourse/plugins/discourse-npn-critique-reply/discourse/lib/npn-critique-reply-lost-answer";

const TEXT = "#reply-control .d-editor-input";
const SAVE = "#reply-control button.create";
const MESSAGE = ".dialog-body";
const OK = ".dialog-footer .btn-primary";
const WORDS = "I walked to the old bridge and back.";

const words = (key) => i18n(`npn_critique_reply.lost_answer.${key}`);

// What the browser reports when a request never gets through.
function loseConnection(request) {
  setTimeout(() => request.abort());
  return new Promise(() => {});
}

acceptance("NPN critique reply | an answer that is lost", function (needs) {
  needs.user();
  needs.settings({ npn_critique_reply_enabled: true });

  let answer;
  let sent;
  let mine;
  let raw;
  let look;

  needs.hooks.beforeEach(() => {
    answer = loseConnection;
    sent = [];
    mine = [];
    raw = null;
    look = null;
    forgetLostAnswers();
  });

  needs.pretender((server, helper) => {
    server.post("/posts", (request) => {
      sent.push(JSON.parse(request.requestBody).raw);
      return answer(request);
    });
    server.put("/posts/:id", (request) => {
      sent.push(helper.parsePostData(request.requestBody).post);
      return answer(request);
    });
    server.get("/posts/:id.json", ({ params }) =>
      helper.response({ id: Number(params.id), raw })
    );
    server.get("/t/280/999999.json", ({ queryParams }) => {
      sent.push(`looked for ${queryParams.username_filters}`);
      if (look) {
        return look();
      }
      const topic = cloneJSON(topicFixtures["/t/280/1.json"]);
      topic.post_stream.posts = mine;
      return helper.response(topic);
    });
  });

  const post = (text, created_at = new Date().toISOString()) => ({
    id: 9001,
    username: "eviltrout",
    raw: text,
    created_at,
  });

  async function reply() {
    await visit("/t/internationalization-localization/280");
    await click("#post_1 .post-controls .reply");
    await fillIn(TEXT, WORDS);
    await click(SAVE);
    await waitFor(MESSAGE);
  }

  test("a reply comes back with its words", async function (assert) {
    await reply();
    assert.dom(MESSAGE).includesText("The forum didn't answer");
    await click(OK);
    assert.dom("#reply-control").hasClass("open");
    assert.dom(TEXT).hasValue(WORDS);
    assert.dom("#post_1").exists();
    assert.dom(".topic-post.staged").doesNotExist();
  });

  test("a reply that was posted isn't posted again", async function (assert) {
    await reply();
    await click(OK);
    mine = [post(`${WORDS}\n`)];

    await click(SAVE);
    assert.dom(MESSAGE).hasText(words("already_posted"));
    await click(OK);
    await click(SAVE);
    assert.dom(MESSAGE).hasText(words("already_posted"), "and still isn't");
    await click(OK);
    assert.dom(TEXT).hasValue(WORDS);
    assert.deepEqual(sent, [WORDS, ...Array(2).fill("looked for eviltrout")]);
  });

  test("changed words go out once the member knows", async function (assert) {
    await reply();
    await click(OK);
    mine = [post(WORDS)];
    await fillIn(TEXT, `${WORDS} Twice.`);

    await click(SAVE);
    assert.dom(MESSAGE).hasText(words("already_posted_changed"));
    await click(OK);
    await click(SAVE);
    assert.strictEqual(sent.at(-1), `${WORDS} Twice.`);
  });

  test("a reply that wasn't posted goes out again", async function (assert) {
    // The same words from another day aren't this reply.
    mine = [post(WORDS, "2020-01-01T10:00:00.000Z"), post("Other words.")];
    await reply();
    await click(OK);
    await click(SAVE);
    assert.deepEqual(sent, [WORDS, "looked for eviltrout", WORDS]);
  });

  test("the same words from a few minutes ago aren't this reply", async function (assert) {
    const minutesAgo = (minutes) =>
      new Date(Date.now() - minutes * 60000).toISOString();
    mine = [post(WORDS, minutesAgo(6))];
    await reply();
    await click(OK);
    await click(SAVE);
    assert.deepEqual(sent, [WORDS, "looked for eviltrout", WORDS]);
  });

  test("nothing is sent while the forum can't say", async function (assert) {
    await reply();
    await click(OK);
    look = () => [502, { "Content-Type": "text/html" }, "<html></html>"];
    await click(SAVE);
    assert.dom(MESSAGE).includesText("The forum didn't answer");
    await click(OK);
    look = null;
    mine = [post(WORDS)];
    await click(SAVE);
    assert.dom(MESSAGE).hasText(words("already_posted"));
    assert.deepEqual(sent, [WORDS, ...Array(2).fill("looked for eviltrout")]);
  });

  test("the forum's own refusal shows as ever", async function (assert) {
    answer = () => [422, {}, { errors: ["Body is too short"] }];
    await reply();
    assert.dom(MESSAGE).includesText("Body is too short");
    await click(OK);
    await click(SAVE);
    assert.deepEqual(sent, [WORDS, WORDS], "nothing to look for");
  });

  test("an edit comes back, and isn't taken for somebody else's", async function (assert) {
    await visit("/t/internationalization-localization/280");
    await click("#post_1 .show-more-actions");
    await click("#post_1 .edit");
    await fillIn(TEXT, WORDS);
    await click(SAVE);
    await waitFor(MESSAGE);
    assert.dom(MESSAGE).hasText(words("edit"));
    await click(OK);
    assert.dom(TEXT).hasValue(WORDS);

    // Somebody else has changed the post.
    raw = "Other words.";
    await click(SAVE);
    await click(await waitFor(OK));
    raw = WORDS;
    await click(SAVE);
    const [first, second, third] = sent.map((edit) => edit.original_text);
    assert.notStrictEqual(first, WORDS);
    assert.strictEqual(second, first, "the forum can still refuse it");
    assert.strictEqual(third, WORDS);
  });
});
