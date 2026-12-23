# frozen_string_literal: true

# On a phone the post's Reply button carries a name, so an opened row of post
# buttons is wider than the screen. Core lets that row slide sideways without
# showing it, which hides the last buttons.
describe "NPN critique reply | the row of post buttons on a phone", mobile: true do
  fab!(:reader) { Fabricate(:user, trust_level: TrustLevel[2]) }
  fab!(:photographer) { Fabricate(:user, trust_level: TrustLevel[2]) }
  fab!(:critic) { Fabricate(:user, name: "Bartholomew Featherstone", trust_level: TrustLevel[2]) }
  fab!(:topic) { Fabricate(:topic, user: photographer) }
  fab!(:photo) { Fabricate(:post, topic:, user: photographer) }
  fab!(:critique) { Fabricate(:post, topic:, user: critic) }
  fab!(:answers) do
    Fabricate
      .times(2, :post, topic:, user: photographer, reply_to_post_number: 2)
      .each { |answer| PostReply.create!(post: critique, reply: answer) }
  end

  before do
    critique.update!(reply_count: 2)
    PostActionCreator.like(photographer, critique)
    SiteSetting.prioritize_username_in_ux = false
    SiteSetting.npn_critique_reply_enabled = true
    sign_in(reader)
  end

  it "keeps every button in view after more are shown" do
    visit "#{topic.url}/2"
    find("#post_2 .show-more-actions").click

    expect(page).to have_css("#post_2 .npn-reply-to-name", text: "Reply to Bartholomew")
    expect(page).to have_css("#post_2 .post-action-menu__flag")

    row = "document.querySelector('#post_2 nav.post-controls')"
    expect(page.evaluate_script("#{row}.scrollWidth - #{row}.clientWidth")).to eq(0)
  end
end
