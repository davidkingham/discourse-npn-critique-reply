# frozen_string_literal: true

RSpec.describe "A voice note in an email" do
  let(:address) { "https://images.example.com/original/3X/a/b/#{"ab" * 20}.m4a" }
  let(:cooked) { <<~HTML }
    <p>My eye goes to the far bank.</p>
    <p><audio preload="metadata" controls>
      <source src="#{address}">
      <a href="#{address}">#{address}</a>
    </audio></p>
    <p><a href="https://example.com/a-book">A book</a></p>
  HTML

  def in_email
    Nokogiri::HTML5.fragment(PrettyText.format_for_email(cooked, nil))
  end

  it "has words instead of the file's address, and keeps the player" do
    SiteSetting.npn_critique_reply_enabled = true

    link = in_email.at_css("audio a")
    expect(link.text).to eq("Listen to the recording")
    expect(link["href"]).to eq(address)
    expect(in_email.at_css("audio source")["src"]).to eq(address)
    expect(in_email.css("a").last.text).to eq("A book")
  end

  it "stays as Discourse has it while the plugin is off" do
    SiteSetting.npn_critique_reply_enabled = false

    expect(in_email.at_css("audio a").text).to eq(address)
  end
end
