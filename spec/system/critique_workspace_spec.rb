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

  # The photograph has its final size as soon as it is there. Making it smaller
  # after that is a "ResizeObserver loop" to the browser.
  it "makes no error when the photograph arrives" do
    large = Fabricate(:image_upload, user: photographer, width: 1200, height: 900, color: "teal")
    topic.upsert_custom_fields("npn_original_primary_image_upload_id" => large.id)
    SiteSetting.npn_critique_reply_visual_notes_enabled = true
    sign_in(Fabricate(:admin))
    photograph = ".npn-critique-reply-modal .npn-critique-image-reference__img"

    resize_window(width: 1280, height: 700) do
      visit topic.url
      page.execute_script(<<~JS)
        window.browserErrors = [];
        window.addEventListener("error", ({ message }) => window.browserErrors.push(message));
      JS
      PageObjects::CDP
        .new
        .with_paused_request(/#{Regexp.escape(large.url)}/) do |request|
          find(".npn-critique-reply-invitation-panel__start").click
          request.wait
          expect(page).to have_css(".npn-critique-reply-modal__visual-notes-toolbar")
        end
      try_until_success do
        expect(find(photograph).evaluate_script("this.naturalHeight")).to eq(900)
      end
      # Without its cap it would be as wide as its column.
      expect(find(photograph).evaluate_script("this.clientHeight")).to be_between(200, 400)
      expect(page.evaluate_script("window.browserErrors")).to eq([])
    end
  end

  context "with a photograph on the clipboard" do
    let(:cdp) { PageObjects::CDP.new }
    let(:editor) { ".npn-critique-reply-modal .d-editor-input" }

    def open_and_paste(mode)
      critic.user_option.update!(composition_mode: UserOption.composition_mode_types[mode])
      visit topic.url
      find(".npn-critique-reply-invitation-panel__start").click
      find(editor).click
      page.send_keys("Like this.")
      cdp.allow_clipboard
      cdp.copy_test_image
      cdp.paste
    end

    def expect_photograph_in_critique
      find(".npn-critique-reply-modal__post").click
      expect(page).to have_no_css(".npn-critique-reply-modal")
      critique = topic.posts.last
      expect(critique.raw).to match(
        %r{\ALike this\.\s+!\[image\|\d+x\d+\]\(upload://\w+\.png\)\s*\z},
      )
      expect(page).to have_css("#post_2 .cooked img[src*='#{critique.uploads.sole.sha1}']")
    end

    it "takes it in the rich editor, and has it back in the draft" do
      open_and_paste(:rich)
      expect(page).to have_css("#{editor} img[src*='/uploads/']")
      find(".npn-critique-reply-modal__cancel").click
      expect(page).to have_no_css(".npn-critique-reply-modal")

      find(".npn-critique-reply-invitation-panel__start").click
      expect(page).to have_css("#{editor} img[src*='/uploads/']")
      expect_photograph_in_critique
    end

    it "takes it in the plain editor" do
      open_and_paste(:markdown)
      expect(page).to have_field(with: %r{!\[image\|\d+x\d+\]\(upload://})
      expect_photograph_in_critique
    end

    it "keeps the text when the photograph gets a description" do
      open_and_paste(:rich)
      find("#{editor} img[src*='/uploads/']").click
      find(".npn-critique-reply-modal .image-alt-text-input__display").click
      find(".image-alt-text-input__field:focus").fill_in(with: "Frosted reeds")
      find(".npn-critique-reply-modal .d-modal__title-text").click
      expect(page).to have_css("#{editor} img[alt='Frosted reeds']")
      expect(page).to have_css(editor, text: "Like this.")

      find(".npn-critique-reply-modal__post").click
      expect(page).to have_no_css(".npn-critique-reply-modal")
      expect(topic.posts.last.raw).to match(
        %r{\ALike this\.\s+!\[Frosted reeds\|\d+x\d+\]\(upload://\w+\.png\)\s*\z},
      )
    end

    it "keeps the text when a code block gets a language" do
      critic.user_option.update!(composition_mode: UserOption.composition_mode_types[:rich])
      visit topic.url
      find(".npn-critique-reply-invitation-panel__start").click
      find(editor).click
      page.send_keys("Like this.", :enter, "```", "reeds")
      find("#{editor} .code-language-select").select("ruby")
      find(".npn-critique-reply-modal__post").click
      expect(page).to have_no_css(".npn-critique-reply-modal")
      expect(topic.posts.last.raw).to eq("Like this.\n\n```ruby\nreeds\n```")
    end

    # Safari's engine can do this. Then the page never sees a file.
    context "when the browser puts the picture into the rich editor by itself" do
      def open_and_insert(address)
        critic.user_option.update!(composition_mode: UserOption.composition_mode_types[:rich])
        visit topic.url
        find(".npn-critique-reply-invitation-panel__start").click
        find(editor).click
        page.send_keys("Like this.")
        page.execute_script(<<~JS)
          const canvas = Object.assign(document.createElement("canvas"), { width: 60, height: 40 });
          canvas.toBlob((blob) => {
            const src = #{address};
            document.execCommand("insertHTML", false, `<img src="${src}">`);
          });
        JS
      end

      it "uploads it" do
        open_and_insert("URL.createObjectURL(blob)")
        expect(page).to have_css("#{editor} img[src*='/uploads/']")
        expect_photograph_in_critique
      end

      it "takes it out when it can't be read" do
        open_and_insert("`blob:${location.origin}/gone`")
        find(".dialog-body", text: "there was an error uploading")
        find(".dialog-footer .btn-primary").click
        expect(page).to have_no_css("#{editor} img:not(.ProseMirror-separator)")
        find(".npn-critique-reply-modal__post").click
        expect(page).to have_no_css(".npn-critique-reply-modal")
        expect(topic.posts.last.raw).to eq("Like this.")
      end
    end

    it "waits with the critique until it is uploaded" do
      cdp.with_paused_request(%r{/uploads\.json}) do |pasted|
        open_and_paste(:rich)
        pasted.wait
        find(".npn-critique-reply-modal__post").click
        expect(page).to have_css("[role=status]", text: "Uploading your photograph")
        expect(topic.posts.count).to eq(1)
      end
      expect(page).to have_no_css(".npn-critique-reply-modal")
      expect(topic.posts.last.raw).to match(/\ALike this\.\s+!\[image/)
    end
  end

  # Discourse loads the code of its rich editor on demand.
  context "when the rich editor's code is lost" do
    let(:start) { ".npn-critique-reply-invitation-panel__start" }
    let(:rich_editor) { ".npn-critique-reply-modal .ProseMirror" }
    let(:plain_editor) { ".npn-critique-reply-modal textarea.d-editor-input" }
    let(:note) { "[role=status] > .npn-critique-reply-modal__plain-editor-note" }
    let(:recording) { Fabricate(:upload, user: critic, extension: "m4a") }
    let(:words) { <<~MD.strip }
      The reeds *glow*.

      [quote="#{photographer.username}, post:1, topic:#{topic.id}"]
      Does the light on the ridge hold your eye?
      [/quote]

      It does, like [here](https://example.com/ridge):

      ![ridge|690x460](#{upload.short_url})
    MD

    before do
      SiteSetting.npn_critique_reply_voice_note_experiment = true
      critic.user_option.update!(composition_mode: UserOption.composition_mode_types[:rich])
    end

    def save_draft
      DiscourseNpnCritiqueReply::DraftStore.save(
        user_id: critic.id,
        topic_id: topic.id,
        payload:
          DiscourseNpnCritiqueReply::DraftNormalizer.normalize(
            {
              "overall_critique_text" => words,
              "voice_note" => {
                "upload" => {
                  "short_url" => recording.short_url,
                  "url" => recording.url,
                },
                "duration_ms" => 2000,
              },
            },
            topic_id: topic.id,
            user_id: critic.id,
          ),
      )
    end

    # Every script of Discourse's own that the open page still asks for. The
    # names of the files change with each build. While a route is set, the
    # browser doesn't take them from its cache either.
    def lose_scripts
      scripts = %r{/assets/js/}
      page.driver.with_browser_page do |browser_page|
        browser_page.route(scripts, ->(route, _request) { route.abort })
        yield
      ensure
        browser_page.unroute(scripts)
      end
    end

    it "opens a draft in the plain editor, and posts it" do
      save_draft
      visit topic.url
      expect(page).to have_css(start)

      lose_scripts do
        find(start).click
        expect(page).to have_css(note)
        expect(find(plain_editor).value).to eq(words)
        expect(page).to have_css(".npn-critique-voice-recorder__player")

        find(plain_editor).send_keys(%i[control end], " And the sky.")
        find(".npn-critique-reply-modal__post").click
        expect(page).to have_no_css(".npn-critique-reply-modal")
      end

      raw = topic.posts.find_by(user: critic).raw
      expect(raw).to start_with("#{words} And the sky.")
      expect(raw).to include(recording.short_url)
    end

    it "brings the rich editor back after a reload" do
      visit topic.url
      expect(page).to have_css(start)
      lose_scripts do
        find(start).click
        find(plain_editor).send_keys("The reeds *glow*.")
        expect(page).to have_css(".npn-critique-reply-modal__draft-status--saved")
      end

      visit topic.url
      find(start).click
      expect(page).to have_css("#{rich_editor} em", text: "glow")
      expect(page).to have_no_css(note)
      expect(critic.user_option.reload.composition_mode).to eq(
        UserOption.composition_mode_types[:rich],
      )
    end

    it "can be written in when it was opened without a connection" do
      visit topic.url
      expect(page).to have_css(start)

      lose_scripts do
        PageObjects::CDP.new.with_network_disconnected do
          find(start).click
          expect(page).to have_css(".npn-critique-reply-modal__load-work")
          find(plain_editor).send_keys("The reeds glow.")
        end
      end
      find(".npn-critique-reply-modal__load-work").click

      expect(page).to have_no_css(".npn-critique-reply-modal__load-work")
      expect(page).to have_css("#{plain_editor}:focus")
      expect(page).to have_field(with: "The reeds glow.")
    end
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
    edit = "#post_2 .post-action-menu__npn-edit-critique"
    cdp = PageObjects::CDP.new

    visit topic.url
    find("#post_2 .post-controls .post-action-menu__edit").click
    find("#reply-control .d-editor-input").fill_in(with: "The ridge holds my eye.")
    expect(page).to have_css("#reply-control .d-editor-preview", text: "The ridge holds my eye.")
    find("#post_2 .show-more-actions").click

    # The post takes the new words from the preview before the forum has them. A
    # click of the driver would wait for the held save.
    cdp.with_paused_request(%r{/posts/#{critique.id}$}) do |save|
      page.driver.with_browser_page do |browser_page|
        browser_page.evaluate(
          "document.querySelector('#reply-control .save-or-cancel .create').click()",
        )
      end
      save.wait
      expect(page).to have_css("#post_2 .cooked", text: "The ridge holds my eye.")
      expect(page).to have_css("#{edit}[disabled]")
      expect(critique.reload.raw).to eq("The light holds my eye, not the ridge.")
    end

    expect(page).to have_css("#{edit}:not([disabled])")
    find(edit).click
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

  context "when voice notes are on" do
    let(:start) { ".npn-critique-reply-invitation-panel__start" }
    let(:recorder) { ".npn-critique-voice-recorder" }
    let(:editor) { ".npn-critique-reply-modal .d-editor-input" }
    let(:show_more) { ".npn-critique-reply-modal__pinned-request-toggle" }
    # Three lines beside the photograph in a laptop's window.
    let(:request) { <<~TEXT }
      Does the light on the ridge hold your eye, or does the water pull it away? I tried a tighter
      crop and lost the feeling of the river running away from me. Is the blue too strong?
    TEXT

    before do
      SiteSetting.npn_critique_reply_docked_experiment = true
      SiteSetting.npn_critique_reply_voice_note_experiment = true
      SiteSetting.authorized_extensions = "jpg|png|webm|ogg|m4a|mp4"
      topic.upsert_custom_fields(
        "npn_original_primary_image_upload_id" => upload.id,
        "npn_critique_style" => "standard",
      )
    end

    # What the photographer asked for comes from another plugin.
    def open_with(request)
      visit topic.url
      expect(page).to have_css(start)
      page.execute_script(<<~JS, request)
        Discourse.lookup("controller:topic").model.set("npn_feedback_requested", arguments[0]);
        navigator.mediaDevices.getUserMedia = async () => {
          const context = new AudioContext();
          const tone = context.createOscillator();
          const microphone = context.createMediaStreamDestination();
          tone.connect(microphone);
          tone.start();
          return microphone.stream;
        };
      JS
      find(start).click
      expect(page).to have_css(".npn-critique-reply-modal__pinned-request-body", text: "ridge")
      expect(page).to have_css("#{recorder}__record")
    end

    # How much of the editor is above the bottom of its column.
    def editor_in_view
      find(".npn-critique-reply-modal__editor-wrap").evaluate_script(<<~JS)
        (() => {
          let column = this.parentElement;
          while (!/auto|scroll/.test(getComputedStyle(column).overflowY)) {
            column = column.parentElement;
          }
          return column.getBoundingClientRect().bottom - this.getBoundingClientRect().top;
        })()
      JS
    end

    # From just after Record until the recording is there.
    def record_with_keyboard
      expect(page).to have_css("#{recorder}__stop:focus")
      expect(page).to have_css("#{recorder}__live", text: "0:01")
      find("#{recorder}__stop").send_keys(:enter)
      expect(page).to have_css("#{recorder}__player:focus")
    end

    # A 1366x768 screen has a window about this high.
    it "shows where to write in a laptop's window" do
      resize_window(width: 1366, height: 650) do
        open_with(request)
        try_until_success { expect(editor_in_view).to be > 50 }
      end
    end

    it "shows as much of the request as the window has room for" do
      resize_window(width: 1366, height: 900) do
        open_with(request)
        expect(page).to have_no_css(show_more)

        resize_window(height: 650) do
          find(show_more).click
          expect(page).to have_css(
            show_more,
            text: I18n.t("js.npn_critique_reply.modal.pinned_feedback_show_less"),
          )
        end
        find(show_more).click
        expect(page).to have_no_css(show_more)
      end
    end

    it "keeps a recording while the workspace changes around it" do
      resize_window(width: 1366, height: 650) do
        open_with(request)
        find("#{recorder}__record").double_click
        expect(page).to have_css("#{recorder}__stop")
        expect(page).to have_no_css(".npn-critique-reply-modal__link-form")

        resize_window(height: 433) { expect(page).to have_css("#{recorder}__stop") }
        resize_window(width: 390) { expect(page).to have_css("#{recorder}__stop") }
        find("#{recorder}__stop").double_click
        expect(page).to have_css("#{recorder}__player")
        expect(page).to have_css("#{recorder}__remove")
      end
    end

    it "keeps the earlier recording until there is a new one" do
      open_with(request)
      find("#{recorder}__record").click
      expect(page).to have_css("#{recorder}__live", text: "0:01")
      find("#{recorder}__stop").click
      earlier = File.basename(find("#{recorder}__player")[:src])

      page.execute_script(<<~JS)
        const devices = navigator.mediaDevices;
        const listen = devices.getUserMedia;
        devices.getUserMedia = () =>
          new Promise((_, reject) => {
            window.refuseMicrophone = () => {
              devices.getUserMedia = listen;
              reject(new DOMException("", "NotAllowedError"));
            };
          });
      JS
      find("#{recorder}__rerecord").click
      expect(page).to have_css("#{recorder}__status")
      # Post would post it until the new take begins.
      expect(page).to have_css("#{recorder}__player[src$='#{earlier}']")
      page.execute_script("window.refuseMicrophone()")
      expect(page).to have_css("#{recorder}__error")
      expect(page).to have_css("#{recorder}__player[src$='#{earlier}']")

      # The new take can't be uploaded. The critic decides what to post then.
      find("#{recorder}__rerecord").click
      expect(page).to have_css("#{recorder}__live", text: "0:01")
      SiteSetting.authorized_extensions = "jpg|png"
      find(".npn-critique-reply-modal__post").click
      expect(page).to have_css("#{recorder}__retry")
      expect(page).to have_no_css("#{recorder}__player[src$='#{earlier}']")
      expect(topic.posts.where(user: critic)).to be_empty

      find("#{recorder}__remove").click
      expect(page).to have_css("#{recorder}__player[src$='#{earlier}']")
      find(".npn-critique-reply-modal__post").click
      expect(page).to have_no_css(".npn-critique-reply-modal")
      note = topic.posts.find_by(user: critic).custom_fields["npn_voice_note"]
      expect(File.basename(note["upload"]["url"])).to eq(earlier)
    end

    it "leaves out a recording that was deleted beside a processing example" do
      SiteSetting.npn_critique_reply_processing_examples_enabled = true
      example = Fabricate(:image_upload, user: critic)
      critique = Fabricate(:post, topic:, user: critic, raw: <<~MD)
          The ridge holds my eye.

          Processing example based on the original image:

          ![processing example](#{example.short_url})

          [quote]
          ![Voice critique|audio](upload://somebodys.m4a)
          [/quote]

          > ![Voice critique|audio](upload://somebodys.m4a)
        MD
      critique.custom_fields["npn_processing_example"] = {
        "example_upload" => {
          "short_url" => example.short_url,
          "url" => example.url,
        },
      }
      critique.custom_fields["npn_voice_note"] = {
        "upload" => {
          "short_url" => "upload://deleted.m4a",
        },
      }
      critique.save_custom_fields

      visit topic.url
      find("#post_2 .show-more-actions").click
      find("#post_2 .post-action-menu__npn-edit-critique").click
      expect(find(editor).value).to start_with("The ridge holds my eye.")
      expect(page).to have_css("#{recorder}__record")
      expect(page).to have_no_css("#{recorder}__player")
    end

    it "keeps the keyboard when there is no more below" do
      more_below = ".npn-critique-reply-modal__write-col .npn-critique-reply-modal__pane-scroll-cue"
      resize_window(width: 1366, height: 650) do
        open_with(request)
        find(more_below).execute_script(<<~JS)
          this.focus();
          this.parentElement.scrollTop = this.parentElement.scrollHeight;
        JS
        expect(page).to have_no_css(more_below)

        page.send_keys(:tab)
        expect(page).to have_css(".npn-critique-reply-modal__preview-button:focus")
      end
    end

    it "keeps the keyboard on the recording" do
      open_with(request)
      find("#{recorder}__record").send_keys(:enter)
      record_with_keyboard
      find("#{recorder}__rerecord").send_keys(:enter)
      record_with_keyboard
      find("#{recorder}__remove").send_keys(:enter)
      expect(page).to have_css("#{recorder}__record:focus")

      page.execute_script(<<~JS)
        navigator.mediaDevices.getUserMedia = async () => {
          throw new DOMException("", "NotAllowedError");
        };
      JS
      find("#{recorder}__record").send_keys(:enter)
      expect(page).to have_css("#{recorder}__error")
      expect(page).to have_css("#{recorder}__record:focus")
    end

    it "leaves the keyboard in the editor when a recording reaches its limit" do
      open_with(request)
      # Admins can set 15 seconds or more.
      page.execute_script(<<~JS)
        const settings = Discourse.lookup("service:site-settings");
        settings.npn_critique_reply_voice_note_max_seconds = 3;
      JS
      find("#{recorder}__record").send_keys(:enter)
      expect(page).to have_css("#{recorder}__stop:focus")

      find(editor).click
      expect(page).to have_css("#{recorder}__player")
      expect(page).to have_css("#{editor}:focus")
    end

    it "opens a critique of only words and a voice note again" do
      recording = Fabricate(:upload, user: critic, extension: "m4a")
      critique =
        Fabricate(
          :post,
          topic:,
          user: critic,
          raw: "The ridge holds my eye.\n\n![Voice critique|audio](#{recording.short_url})",
        )
      critique.custom_fields["npn_voice_note"] = {
        "upload" => {
          "short_url" => recording.short_url,
          "url" => recording.url,
        },
      }
      critique.save_custom_fields

      visit topic.url
      find("#post_2 .show-more-actions").click
      find("#post_2 .post-action-menu__npn-edit-critique").click
      expect(page).to have_css("#{recorder}__player")
      expect(find(editor).value).to eq("The ridge holds my eye.")

      find("#{recorder}__remove").click
      expect(page).to have_css("#{recorder}__record")
      find(".npn-critique-reply-modal__post").click
      expect(page).to have_no_css(".npn-critique-reply-modal")
      expect(critique.reload.raw).to eq("The ridge holds my eye.")
      expect(critique.custom_fields["npn_voice_note"]).to be_nil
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
