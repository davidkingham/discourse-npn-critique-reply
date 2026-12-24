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

  # A browser zoomed in to 150% has a window about this low.
  context "when the window is short" do
    let(:start) { ".npn-critique-reply-invitation-panel__start" }
    let(:fullscreen) { ".npn-critique-reply-modal--fullscreen" }
    let(:toggle) { ".npn-critique-reply-modal__fullscreen-toggle" }

    before { SiteSetting.npn_critique_reply_docked_experiment = true }

    def expect_docked
      expect_workspace
      expect(page).to have_no_css(fullscreen)
    end

    it "fills the window until the critic docks it" do
      visit topic.url
      resize_window(width: 911, height: 433) do
        find(start).click
        expect(page).to have_css(fullscreen)
        expect(page).to have_css("#{toggle}[aria-pressed='true']")

        find(toggle).click
        expect_docked
        expect(page).to have_css("#{toggle}[aria-pressed='false']:focus")
        resize_window(height: 500) { expect_docked }

        find(toggle).click
        expect(page).to have_css(fullscreen)
      end
      expect(page).to have_css(fullscreen)
    end

    it "follows the window while the critic hasn't chosen" do
      visit topic.url
      find(start).click
      expect_docked
      resize_window(width: 911, height: 433) { expect(page).to have_css(fullscreen) }
      expect_docked
    end

    it "keeps a height that the critic has set" do
      visit topic.url
      page.execute_script("localStorage.setItem('npn-critique-reply.docked-height', '300')")
      visit topic.url
      resize_window(width: 911, height: 433) do
        find(start).click
        expect_docked
        find(toggle).click
        expect(page).to have_css(fullscreen)
      end
    end

    # A hidden handle would lose the keyboard's place, and Tab finds no way
    # back into the workspace from there.
    it "keeps the keyboard's place on the handle" do
      visit topic.url
      find(start).click
      expect(page).to have_css("#{toggle}:focus")
      handle = find(".npn-critique-reply-modal__resizer")
      handle.execute_script("this.focus()")
      resize_window(width: 911, height: 433) do
        expect(page).to have_css(fullscreen)
        expect(page).to have_css(".npn-critique-reply-modal__resizer:focus")
      end
    end

    it "lets the photograph shrink to fit in one column" do
      topic.upsert_custom_fields("npn_original_primary_image_upload_id" => upload.id)
      visit topic.url
      find(start).click
      photo = find(".npn-critique-image-reference__img")
      resize_window(width: 683, height: 325) do
        try_until_success do
          expect(photo.evaluate_script("getComputedStyle(this).maxHeight")).to eq("200px")
        end
      end
    end
  end

  context "when the photograph is hidden" do
    let(:start) { ".topic-footer-main-buttons .npn-critique-reply-start" }
    let(:editor) { ".npn-critique-reply-modal .d-editor-input" }
    let(:edit) { "#post_2 .post-action-menu__npn-edit-critique" }

    before do
      critic.user_option.update!(composition_mode: UserOption.composition_mode_types[:markdown])
    end

    def hide_photo = photo.hide!(PostActionType.types[:inappropriate])

    # What Discourse does when a topic changes under an open page.
    def reload_topic
      page.execute_script(<<~JS)
        const topic = Discourse.lookup("controller:topic").model;
        topic.reload().then(() => document.body.classList.add("topic-reloaded"));
      JS
      expect(page).to have_css("body.topic-reloaded")
    end

    def more_actions = find("#post_2 .show-more-actions").click

    # A note on the second photograph and one on a revision of the first.
    def critique_with_notes
      second, revision =
        [[40, 30], [30, 40]].map do |width, height|
          Fabricate(:image_upload, user: photographer, width:, height:)
        end
      topic.custom_fields.merge!(
        "npn_submission_type" => "image_critique",
        "npn_submission_schema_version" => 1,
        "npn_original_primary_image_upload_id" => upload.id,
        "npn_original_primary_image_url" => upload.url,
        "npn_original_image_upload_ids" => [upload.id, second.id],
        "npn_revision_images" => [
          { "revision_number" => 1, "upload_id" => revision.id, "image_url" => revision.url },
        ],
      )
      topic.save_custom_fields
      critique = Fabricate(:post, topic:, user: critic, raw: <<~MD)
        The light holds my eye.

        ## Visual Notes for Revision 1

        [1] The warmer sky helps.

        ![marks](#{revision.short_url})

        ## Visual Notes for Image 2

        [2] This edge is bright.

        ![marks](#{second.short_url})
      MD
      sources =
        [
          [revision, "revision_1", "[1] The warmer sky helps."],
          [second, "image_1", "[2] This edge is bright."],
        ].map.with_index do |(image, key, notes), index|
          {
            "image_index" => index,
            "source" => {
              "image_version_key" => key,
              "source_upload_id" => image.id,
            },
            "visual_output" => {
              "upload_id" => image.id,
              "short_url" => image.short_url,
            },
            "notes" => notes,
          }
        end
      critique.custom_fields["npn_visual_notes"] = {
        "schema_version" => 2,
        "overall_critique_text" => "The light holds my eye.",
        "source" => sources[0]["source"],
        "visual_output" => sources[0]["visual_output"],
        "sources" => sources,
        "annotations" =>
          [[1, 0, 20, 30], [2, 1, 70, 60]].map do |number, image_index, x_pct, y_pct|
            { "id" => "pin-#{number}", "kind" => "pin", number:, image_index:, x_pct:, y_pct: }
          end,
      }
      critique.save_custom_fields
      critique
    end

    def saved_notes(critique)
      data = Post.find(critique.id).custom_fields["npn_visual_notes"]
      [
        data["sources"].map { |s| [s.dig("source", "image_version_key"), s["notes"]] },
        data["annotations"].map { |a| a.values_at("number", "image_index", "x_pct", "y_pct") },
      ]
    end

    it "keeps a draft until the photograph is shown again" do
      visit topic.url
      find(start).click
      find(editor).fill_in(with: "The reeds glow.")
      expect(page).to have_css(".npn-critique-reply-modal__draft-status--saved")
      hide_photo

      visit topic.url
      expect(page).to have_css(".npn-critique-draft-waits")
      expect(page).to have_no_css(".npn-critique-reply-start")
      expect(page).to have_no_css(".npn-critique-reply-invitation-panel__start")

      photo.reload.unhide!
      visit topic.url
      expect(page).to have_no_css(".npn-critique-draft-waits")
      find(start).click
      expect(page).to have_field(with: "The reeds glow.")
    end

    it "keeps the marks and notes of a posted critique" do
      critique = critique_with_notes
      before = saved_notes(critique)

      visit topic.url
      more_actions
      expect(page).to have_css(edit)
      hide_photo
      reload_topic
      expect(page).to have_no_css(edit)

      visit topic.url
      more_actions
      expect(page).to have_no_css(edit)
      find("#post_2 .post-action-menu__edit").click
      find("#reply-control .d-editor-input").fill_in(
        with: critique.raw.sub("The light", "The low light"),
      )
      find("#reply-control .save-or-cancel .create").click
      expect(page).to have_css("#post_2 .cooked", text: "The low light holds my eye.")
      expect(saved_notes(critique)).to eq(before)

      photo.reload.unhide!
      visit topic.url
      more_actions
      find(edit).click
      expect(page).to have_field(with: "The low light holds my eye.")
      expect(page).to have_no_css(".npn-critique-reply-modal__draft-notice")
    end

    it "keeps them when the workspace was open already" do
      critique = critique_with_notes
      before = saved_notes(critique)

      visit topic.url
      more_actions
      find(edit).click
      expect(page).to have_field(with: "The light holds my eye.")
      hide_photo
      reload_topic
      find(editor).fill_in(with: "The low light holds my eye.")
      find(".npn-critique-reply-modal__post").click

      expect(page).to have_css("#post_2 .cooked", text: "The low light holds my eye.")
      expect(saved_notes(critique)).to eq(before)
    end

    it "keeps the words when the topic closed under an open workspace" do
      visit topic.url
      find(start).click
      find(editor).fill_in(with: "The reeds glow.")
      expect(page).to have_css(".npn-critique-reply-modal__draft-status--saved")
      PostDestroyer.new(photographer, photo).destroy

      find(editor).fill_in(with: "The reeds glow at dawn.")
      find(".npn-critique-reply-modal__post").click
      expect(page).to have_css(
        ".npn-critique-reply-modal",
        text: I18n.t("npn_critique_reply.errors.topic_closed"),
      )
      expect(page).to have_field(with: "The reeds glow at dawn.")
      try_until_success do
        draft = DiscourseNpnCritiqueReply::DraftStore.fetch(user_id: critic.id, topic_id: topic.id)
        expect(draft["critique_text"]).to eq("The reeds glow at dawn.")
      end
    end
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
