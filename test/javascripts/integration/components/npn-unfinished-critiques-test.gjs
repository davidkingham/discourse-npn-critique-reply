import { getOwner } from "@ember/owner";
import { click, render, settled } from "@ember/test-helpers";
import { module, test } from "qunit";
import sinon from "sinon";
import DialogHolder from "discourse/dialog-holder/components/dialog-holder";
import DiscourseURL from "discourse/lib/url";
import { setDefaultHomepage } from "discourse/lib/utilities";
import { setupRenderingTest } from "discourse/tests/helpers/component-test";
import pretender, { response } from "discourse/tests/helpers/create-pretender";
import { publishToMessageBus } from "discourse/tests/helpers/qunit-helpers";
import NpnUnfinishedCritiquesLine from "discourse/plugins/discourse-npn-critique-reply/discourse/components/npn-unfinished-critiques-line";
import NpnUnfinishedCritiquesList from "discourse/plugins/discourse-npn-critique-reply/discourse/components/npn-unfinished-critiques-list";

const LINE = ".npn-unfinished-critiques-line";
const LIST = ".npn-unfinished-critiques";

const [REEDS, RIDGE, FOG] = ["Frosted reeds", "The far ridge", "Low fog"].map(
  (title, index) => ({
    topic_id: index + 1,
    title,
    url: `/t/photograph/${index + 1}`,
    saved_at: "2026-12-20T18:00:00Z",
    kept_until: "2027-01-19T18:00:00Z",
  })
);

module(
  "Integration | Component | npn critique | unfinished critiques",
  function (hooks) {
    setupRenderingTest(hooks);

    hooks.beforeEach(function () {
      setDefaultHomepage("latest");
      const router = getOwner(this).lookup("service:router");
      this.at = (route) => sinon.stub(router, "currentRouteName").value(route);
      this.show = async (list) => {
        this.currentUser.npn_unfinished_critiques = {
          message_bus_last_id: 0,
          list,
        };
        await render(
          <template>
            <NpnUnfinishedCritiquesLine />
            <NpnUnfinishedCritiquesList />
            <DialogHolder />
          </template>
        );
      };
      this.publish = (list) =>
        publishToMessageBus(
          `/npn-unfinished-critiques/${this.currentUser.id}`,
          { list }
        );
      this.routeTo = sinon.stub(DiscourseURL, "routeTo");
    });

    test("one on Home", async function (assert) {
      this.at("discovery.latest");
      await this.show([REEDS]);

      assert.dom(LINE).hasText("Resume your critique of “Frosted reeds”");
      assert.dom(`${LINE} a`).exists({ count: 1 });
      assert.dom(LIST).doesNotExist();

      await click(`${LINE}__resume`);
      assert.true(this.routeTo.calledOnceWithExactly(REEDS.url));
    });

    test("several on Home", async function (assert) {
      this.at("discovery.latest");
      await this.show([RIDGE, REEDS, FOG]);

      assert.dom(`${LINE}__resume`).hasText(/The far ridge/);
      assert
        .dom(`${LINE}__more`)
        .hasText("2 more")
        .hasAria("label", "2 more unfinished critiques")
        .hasAttribute("href", `${this.currentUser.path}/activity/drafts`);
    });

    test("only on Home", async function (assert) {
      this.at("discovery.categories");
      await this.show([REEDS]);
      assert.dom(LINE).doesNotExist();
    });

    test("nothing to finish", async function (assert) {
      this.at("discovery.latest");
      await this.show([]);
      assert.dom(LINE).doesNotExist();

      await this.publish([REEDS]);
      assert.dom(LINE).exists("started in another tab");

      await this.publish([]);
      assert.dom(LINE).doesNotExist("posted there");
    });

    test("the Drafts page", async function (assert) {
      this.at("userActivity.drafts");
      await this.show([RIDGE, { ...REEDS, kept_until: null }]);

      assert.dom(LINE).doesNotExist();
      assert.dom(`${LIST} li`).exists({ count: 2 });
      assert
        .dom(`${LIST} li:first-child ${LIST}__critique`)
        .hasText("The far ridge Saved Dec 20, 2026, kept until Jan 19, 2027");
      assert
        .dom(`${LIST} li:last-child ${LIST}__critique`)
        .hasText("Frosted reeds Saved Dec 20, 2026");

      assert
        .dom(`${LIST} li:first-child ${LIST}__resume`)
        .hasAria("label", "Resume your critique of “The far ridge”");
      assert
        .dom(`${LIST} li:first-child ${LIST}__remove`)
        .hasAria("label", "Remove your critique of “The far ridge”");

      await click(`${LIST} li:last-child ${LIST}__resume`);
      assert.true(this.routeTo.calledOnceWithExactly(REEDS.url));
    });

    test("removing one on the Drafts page", async function (assert) {
      const removed = [];
      pretender.delete("/npn-critique-reply/topics/:id/draft.json", (request) => {
        removed.push(request.params.id);
        return response({ success: true, kept: false });
      });
      this.at("userActivity.drafts");
      await this.show([RIDGE, REEDS]);

      await click(`${LIST} li:first-child ${LIST}__remove`);
      assert.deepEqual(removed, [], "it asks first");
      await click(".dialog-footer .btn-danger");
      assert.deepEqual(removed, ["2"]);

      this.publish([REEDS]);
      await settled();
      assert.dom(`${LIST} li`).exists({ count: 1 });
    });
  }
);
