# frozen_string_literal: true

# Opens the critique workspace from both places a member can start one. A core
# change that breaks it leaves the button dead or the window empty.
describe "NPN critique reply | the critique workspace opens" do
  fab!(:critic) { Fabricate(:user, trust_level: TrustLevel[2]) }
  fab!(:photographer) { Fabricate(:user, trust_level: TrustLevel[2]) }
  fab!(:category)
  fab!(:topic) { Fabricate(:topic, category:, user: photographer) }
  fab!(:upload) { Fabricate(:image_upload, user: photographer) }
  fab!(:photo) do
    Fabricate(
      :post,
      topic:,
      user: photographer,
      raw: "Does the light on the ridge hold your eye?\n\n![ridge](#{upload.short_url})",
    )
  end

  before do
    SiteSetting.npn_critique_reply_enabled = true
    SiteSetting.npn_critique_reply_enabled_category_ids = category.id.to_s
    sign_in(critic)
  end

  def expect_workspace
    expect(page).to have_css(".npn-critique-reply-modal__layout")
    expect(page).to have_css(".npn-critique-reply-modal__editor-wrap")
  end

  it "opens from the panel above the photo" do
    visit topic.url
    find(".npn-critique-reply-invitation-panel__start").click
    expect_workspace
  end

  it "opens from the button under the topic" do
    visit topic.url
    find(".topic-footer-main-buttons .npn-critique-reply-start").click
    expect_workspace
  end

  it "keeps the plain reply composer working" do
    visit topic.url
    find("#post_1 .post-controls .reply").click
    expect(page).to have_css("#reply-control.open .d-editor-input")
  end

  # The editor's own code is loaded on demand too.
  it "can be written in after it was opened without a connection" do
    critic.user_option.update!(composition_mode: UserOption.composition_mode_types[:rich])
    visit topic.url
    expect(page).to have_css(".npn-critique-reply-invitation-panel__start")

    PageObjects::CDP.new.with_network_disconnected do
      find(".npn-critique-reply-invitation-panel__start").click
      expect(page).to have_css(".npn-critique-reply-modal__load-work")
      expect(page).to have_no_css(".npn-critique-reply-modal .d-editor-input")
    end
    find(".npn-critique-reply-modal__load-work").click

    find(".npn-critique-reply-modal .d-editor-input").send_keys("The reeds glow.")
    expect(page).to have_css(".npn-critique-reply-modal .d-editor-input", text: "The reeds glow.")
    expect(page).to have_no_css(".npn-critique-reply-modal__load-work")
  end

  it "keeps a correction made with Discourse's own editor" do
    critic.user_option.update!(composition_mode: UserOption.composition_mode_types[:markdown])
    critique = Fabricate(:post, topic:, user: critic, raw: "The light holds my eye, not the ridge.")
    critique.custom_fields["npn_visual_notes"] = {
      "schema_version" => 2,
      "overall_critique_text" => critique.raw,
      "source" => {
        "image_version_key" => "original",
      },
      "annotations" => [],
    }
    critique.save_custom_fields
    editor = ".npn-critique-reply-modal .d-editor-input"

    visit topic.url
    find("#post_2 .post-controls .post-action-menu__edit").click
    find("#reply-control .d-editor-input").fill_in(with: "The ridge holds my eye.")
    find("#reply-control .save-or-cancel .create").click
    expect(page).to have_css("#post_2 .cooked", text: "The ridge holds my eye.")

    find("#post_2 .show-more-actions").click
    find("#post_2 .post-action-menu__npn-edit-critique").click
    expect(page).to have_field(with: "The ridge holds my eye.")
    expect(page).to have_no_css(".npn-critique-reply-modal__draft-notice")
    find(editor).fill_in(with: "The ridge holds my eye. So does the sky.")
    find(".npn-critique-reply-modal__post").click
    expect(page).to have_css("#post_2 .cooked", text: "So does the sky.")
    expect(critique.reload.raw).to eq("The ridge holds my eye. So does the sky.")
  end

  # Discourse warns about code that it will break, and stops a test at it.
  it "gives the visual tools to the chosen groups" do
    group = Fabricate(:group)
    SiteSetting.npn_critique_reply_visual_notes_enabled = true
    SiteSetting.npn_critique_reply_allowed_group_ids = group.id.to_s
    SiteSetting.npn_critique_reply_visual_notes_allowed_group_ids = group.id.to_s
    topic.upsert_custom_fields("npn_original_primary_image_upload_id" => upload.id)

    visit topic.url
    expect(page).to have_css("#post_1")
    expect(page).to have_no_css(".npn-critique-reply-invitation-panel__start")

    group.add(critic)
    visit topic.url
    find(".npn-critique-reply-invitation-panel__start").click
    expect(page).to have_css(".npn-critique-reply-modal__visual-notes-toolbar")
  end

  context "with a tall photo on a phone", mobile: true do
    fab!(:upload) { Fabricate(:image_upload, user: photographer, width: 600, height: 900) }

    before { topic.upsert_custom_fields("npn_original_primary_image_upload_id" => upload.id) }

    it "keeps the photo's shape" do
      visit topic.url
      find(".npn-critique-reply-invitation-panel__start").click
      photo = find(".npn-critique-image-reference__img")
      try_until_success { expect(photo.evaluate_script("this.naturalHeight")).to eq(900) }
      width, height = photo.evaluate_script("[this.clientWidth, this.clientHeight]")
      expect(width.to_f / height).to be_within(0.02).of(600.0 / 900)
    end

    it "keeps the help text clear of View Full Size" do
      SiteSetting.npn_critique_reply_visual_notes_enabled = true
      sign_in(Fabricate(:admin))
      visit topic.url
      find(".npn-critique-reply-invitation-panel__start").click
      button = find(".npn-critique-reply-modal__zoom-button")
      text = find(".npn-critique-reply-modal__optional-section-helper", match: :first)
      try_until_success do
        bottom = button.evaluate_script("this.getBoundingClientRect().bottom")
        expect(text.evaluate_script("this.getBoundingClientRect().top")).to be >= bottom
      end
    end
  end
end
