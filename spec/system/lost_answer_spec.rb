# frozen_string_literal: true

# Discourse's reply box waits for good when the connection drops before the
# forum has answered.
describe "NPN critique reply | a reply whose answer is lost" do
  fab!(:member) { Fabricate(:user, trust_level: TrustLevel[2]) }
  fab!(:topic)
  fab!(:post) { Fabricate(:post, topic:) }

  let(:composer) { PageObjects::Components::Composer.new }
  let(:dialog) { PageObjects::Components::Dialog.new }
  let(:cdp) { PageObjects::CDP.new }

  before do
    SiteSetting.npn_critique_reply_enabled = true
    sign_in(member)
  end

  def message(key)
    I18n.t("js.npn_critique_reply.lost_answer.#{key}")
  end

  it "stays in the box, and is posted once" do
    visit topic.url
    find("#post_1 .post-controls .reply").click
    composer.fill_content("I walked to the old bridge and back.")

    cdp.with_network_disconnected do
      composer.submit
      expect(dialog).to have_content(message("not_sent"))
      dialog.click_ok
    end
    expect(composer).to have_content("I walked to the old bridge and back.")
    expect(topic.posts.where(user: member)).to be_empty

    composer.submit
    expect(page).to have_css("#post_2")
    expect(composer).to be_closed
    expect(topic.posts.where(user: member).count).to eq(1)
  end
end
