# frozen_string_literal: true

# Members critique each other's photographs. The one who posted it keeps a way
# into the workspace for a draft and for an answer, but no invitation.
describe "NPN critique reply | your own photograph" do
  fab!(:photographer) { Fabricate(:user, trust_level: TrustLevel[2]) }
  fab!(:critic) { Fabricate(:user, trust_level: TrustLevel[2]) }
  fab!(:category)
  fab!(:topic) { Fabricate(:topic, category:, user: photographer) }
  fab!(:photo) do
    Fabricate(:post, topic:, user: photographer, raw: "Does the light hold your eye?")
  end

  let(:invitation) { ".npn-critique-reply-invitation-panel" }

  before do
    SiteSetting.npn_critique_reply_enabled = true
    SiteSetting.npn_critique_reply_enabled_category_ids = category.id.to_s
  end

  # Stands in for the "Be the first to reply" theme component.
  def add_first_reply_statement
    expect(page).to have_css("#post_1")
    page.execute_script(<<~JS)
      document.querySelector("#post_1").insertAdjacentHTML(
        "afterend",
        "<div class='first-reply-statement-wrapper'>Share your insights</div>"
      );
    JS
  end

  def quote_the_critique(number: 2)
    Fabricate(:post, topic:, user: critic, raw: "The ridge holds it, not the sky.")
    visit topic.url(number)
    expect(page).to have_css("#post_#{number} .cooked p")
    select_text_range("#post_#{number} .cooked p", 0, 9)
    find(".quote-button .insert-quote").click
  end

  it "asks other members for a critique" do
    sign_in(critic)
    visit topic.url
    add_first_reply_statement

    expect(page).to have_css("#{invitation}__start", text: "Start a Critique")
    expect(page).to have_css(".topic-footer-main-buttons .npn-critique-reply-start")
    expect(page).to have_css(".first-reply-statement-wrapper")
  end

  it "doesn't ask the photographer" do
    sign_in(photographer)
    visit topic.url
    add_first_reply_statement

    expect(page).to have_css(".topic-footer-main-buttons .npn-footer-reply__reply")
    expect(page).to have_no_css(invitation)
    expect(page).to have_no_css(".npn-critique-reply-start")
    expect(page).to have_no_css(".first-reply-statement-wrapper")
    expect(page).to have_css(".first-reply-statement-wrapper", visible: :hidden)
  end

  it "leads the photographer back to a saved draft" do
    photographer.user_option.update!(
      composition_mode: UserOption.composition_mode_types[:markdown],
    )
    DiscourseNpnCritiqueReply::DraftStore.save(
      user_id: photographer.id,
      topic_id: topic.id,
      payload:
        DiscourseNpnCritiqueReply::DraftNormalizer.normalize(
          { "overall_critique_text" => "The ridge, again." },
          topic_id: topic.id,
          user_id: photographer.id,
        ),
    )
    sign_in(photographer)
    visit topic.url

    find("#{invitation}__start", text: "Resume Critique Draft").click
    expect(page).to have_field(type: "textarea", with: /The ridge, again\./)
  end

  it "puts the reply first when the photographer quotes a critique" do
    sign_in(photographer)
    quote_the_critique

    expect(page).to have_css(".dialog-footer .btn-primary", text: "Quote in a reply", count: 1)
    find(".dialog-footer .btn", text: "Open the Critique Workspace").click
    expect(page).to have_css(".npn-critique-reply-modal__layout")
  end

  it "leads the photographer back to a draft they just saved, from anywhere on the page" do
    photographer.user_option.update!(
      composition_mode: UserOption.composition_mode_types[:markdown],
    )
    8.times { Fabricate(:post, topic:, user: critic, raw: "Look at the reeds.\n\n" * 20) }
    sign_in(photographer)
    quote_the_critique(number: 10)
    find(".dialog-footer .btn", text: "Open the Critique Workspace").click
    find(".npn-critique-reply-modal textarea").send_keys("Thank you.")
    find(".npn-critique-reply-modal .modal-close").click
    expect(page).to have_no_css(".npn-critique-reply-modal")

    # Core takes the first post's components away while it is far off screen.
    page.execute_script("window.scrollTo(0, 0)")
    expect(page).to have_css("#{invitation}__start", text: "Resume Critique Draft")
    page.execute_script("window.scrollTo(0, document.body.scrollHeight)")
    expect(page).to have_no_css(invitation)
    page.execute_script("window.scrollTo(0, 0)")
    find("#{invitation}__start").click
    expect(page).to have_field(type: "textarea", with: /Thank you\./)
  end

  it "still offers other members to start a critique with a quote" do
    sign_in(critic)
    quote_the_critique

    expect(page).to have_css(".dialog-footer .btn-primary", text: "Start a Critique", count: 1)
    expect(page).to have_css(".dialog-footer .btn", text: "Quote in a reply")
  end
end
