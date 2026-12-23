# frozen_string_literal: true

# On a phone, Discourse's new composer slides the text up over the fields above
# it while someone types. The photographer's request is such a field, and the
# text also covered the title bar, with the only buttons to minimize and close.
describe "NPN critique reply | the plain reply box on a phone", mobile: true do
  fab!(:critic) { Fabricate(:user, trust_level: TrustLevel[2]) }
  fab!(:photographer) { Fabricate(:user, trust_level: TrustLevel[2]) }
  fab!(:category)
  fab!(:topic) { Fabricate(:topic, category:, user: photographer) }
  fab!(:photo) { Fabricate(:post, topic:, user: photographer) }

  let(:composer) { PageObjects::Components::Composer.new }

  before do
    SiteSetting.enable_composer_redesign = true
    SiteSetting.npn_critique_reply_enabled = true
    SiteSetting.npn_critique_reply_enabled_category_ids = category.id.to_s
    topic.custom_fields["npn_critique_style"] = "standard"
    topic.save_custom_fields
    sign_in(critic)
  end

  def start_typing
    visit topic.url
    find("#post_1 .post-controls .reply").click
    expect(page).to have_css("#reply-control .npn-composer-request-hint")
    composer.fill_content("The light on the ridge holds my eye.")
    expect(page).to have_css("#reply-control .d-editor-textarea-wrapper.in-focus")
  end

  def edge(selector, side)
    page.evaluate_script(
      "document.querySelector('#reply-control #{selector}').getBoundingClientRect().#{side}",
    )
  end

  it "keeps the title bar in view and lets the critic minimize while typing" do
    start_typing

    # The text slides over the request, and stops there.
    try_until_success do
      expect(edge(".d-editor-textarea-wrapper", "top")).to be_within(1).of(
        edge(".reply-to", "bottom"),
      )
    end

    composer.minimize
    expect(composer).to be_minimized
  end

  it "lets the critic close it while typing" do
    start_typing
    find("#reply-control .toggle-save-and-close").click
    expect(page).to have_no_css("#reply-control.open")
  end
end
