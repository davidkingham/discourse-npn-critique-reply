# frozen_string_literal: true

# A member started a critique, left, and comes back later.
describe "NPN critique reply | an unfinished critique" do
  fab!(:member) { Fabricate(:user, trust_level: TrustLevel[2]) }
  fab!(:other) { Fabricate(:user, trust_level: TrustLevel[2]) }
  fab!(:category)
  fab!(:reeds) { photograph("Frosted reeds at dawn") }
  fab!(:ridge) { photograph("The far ridge at dusk") }

  let(:line) { ".npn-unfinished-critiques-line" }
  let(:list) { ".npn-unfinished-critiques" }

  before do
    SiteSetting.npn_critique_reply_enabled = true
    SiteSetting.npn_critique_reply_enabled_category_ids = category.id.to_s
    member.user_option.update!(composition_mode: UserOption.composition_mode_types[:markdown])
  end

  def photograph(title)
    topic = Fabricate(:topic, category:, title:)
    Fabricate(:post, topic:, user: topic.user)
    topic
  end

  def start_critique(topic, words, user: member, at: Time.zone.now)
    DiscourseNpnCritiqueReply::DraftStore.save(
      user_id: user.id,
      topic_id: topic.id,
      payload:
        DiscourseNpnCritiqueReply::DraftNormalizer.normalize(
          { "overall_critique_text" => words },
          topic_id: topic.id,
          user_id: user.id,
        ).merge("updated_at" => at.utc.iso8601),
    )
  end

  def expect_workspace_with(words)
    expect(page).to have_field(type: "textarea", with: /#{words}/)
  end

  it "is one press away on Home, until it is posted" do
    start_critique(reeds, "The frost leads me in.")
    sign_in(member)
    visit "/"

    find("#{line}__resume", text: "Frosted reeds at dawn").click
    expect_workspace_with("The frost leads me in.")
    expect(page).to have_current_path(reeds.relative_url)

    find(".npn-critique-reply-modal__post").click
    expect(page).to have_css("#post_2 .cooked", text: "The frost leads me in.")
    find(".title a").click
    expect(page).to have_css(".topic-list")
    expect(page).to have_no_css(line)
  end

  it "shows up on Home after leaving the workspace, without a reload" do
    sign_in(member)
    visit reeds.relative_url
    find(".npn-critique-reply-invitation-panel__start").click
    find(".npn-critique-reply-modal textarea").send_keys("The frost")
    find(".npn-critique-reply-modal .modal-close").click
    expect(page).to have_no_css(".npn-critique-reply-modal")
    find(".title a").click

    find("#{line}__resume").click
    expect_workspace_with("The frost")
    # The workspace opens for that press alone.
    find(".npn-critique-reply-modal .modal-close").click
    find(".title a").click
    expect(page).to have_css(line)
    find(".topic-list a.title", text: "Frosted reeds at dawn").click
    expect(page).to have_css(".npn-critique-reply-invitation-panel__start", text: "Resume")
    expect(page).to have_no_css(".npn-critique-reply-modal")
  end

  it "is listed with the others on the Drafts page" do
    start_critique(reeds, "The frost leads me in.", at: 2.days.ago)
    start_critique(ridge, "The ridge holds the light.", at: 1.day.ago)
    sign_in(member)
    visit "/"

    expect(page).to have_css("#{line}__resume", text: "The far ridge at dusk")
    find("#{line}__more", text: "1 more").click
    expect(page).to have_css("#{list} li", count: 2)
    expect(page).to have_no_css(".empty-state__container, .post-list__empty-text")

    within("#{list} li", text: "The far ridge at dusk") { find("#{list}__remove").click }
    find(".dialog-footer .btn-danger").click
    expect(page).to have_css("#{list} li", count: 1)

    find("#{list}__resume").click
    expect_workspace_with("The frost leads me in.")

    find(".npn-critique-reply-modal__discard-draft").click
    find(".dialog-footer .btn-primary").click
    find(".npn-critique-reply-modal .modal-close").click
    visit "/my/activity/drafts"
    expect(page).to have_css(".empty-state__container")
    expect(page).to have_no_css(list)
  end

  it "leads to the photograph alone when the draft is gone by then" do
    start_critique(reeds, "The frost leads me in.")
    sign_in(member)
    visit "/"
    expect(page).to have_css(line)
    DiscourseNpnCritiqueReply::DraftStore.delete(user_id: member.id, topic_id: reeds.id)

    find("#{line}__resume").click
    expect(page).to have_css(".npn-critique-reply-invitation-panel__start", text: "Start")
    expect(page).to have_no_css(".npn-critique-reply-modal")
  end

  it "stays with the member who started it" do
    start_critique(reeds, "The frost leads me in.")
    sign_in(other)
    visit "/"
    expect(page).to have_css(".topic-list")
    expect(page).to have_no_css(line)
  end
end
