import { module, test } from "qunit";
import { isOwnPhotograph } from "discourse/plugins/discourse-npn-critique-reply/discourse/lib/npn-critique-reply-eligibility";

module("Unit | Lib | npn-critique-reply-eligibility", function () {
  test("isOwnPhotograph", function (assert) {
    const currentUser = { id: 7 };

    assert.true(isOwnPhotograph({ topic: { user_id: 7 }, currentUser }));
    assert.false(isOwnPhotograph({ topic: { user_id: 8 }, currentUser }));
    assert.true(
      isOwnPhotograph({
        topic: { details: { created_by: { id: 7 } } },
        currentUser,
      }),
      "a topic that only names its author in the details"
    );
    assert.false(isOwnPhotograph({ topic: { user_id: 7 } }), "a guest");
    assert.false(isOwnPhotograph({ topic: {} }), "nobody is nobody's author");
    assert.false(isOwnPhotograph());
  });
});
