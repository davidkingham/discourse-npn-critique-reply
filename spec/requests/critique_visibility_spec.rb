# frozen_string_literal: true

require "rails_helper"

describe "The critique data on a topic page" do
  fab!(:photographer, :user)
  fab!(:critic, :user)
  fab!(:member, :user)
  fab!(:moderator)
  fab!(:topic) { Fabricate(:post, user: photographer).topic }
  fab!(:critique) { Fabricate(:post, topic: topic, user: critic) }

  let(:fields) do
    %w[npn_visual_notes npn_critique_text_digest npn_processing_example npn_voice_note]
  end

  before do
    SiteSetting.npn_critique_reply_enabled = true

    critique.custom_fields["npn_visual_notes"] = {
      "schema_version" => 2,
      "overall_critique_text" => critique.raw,
      "annotations" => [{ "id" => "p1", "kind" => "pin" }],
    }
    critique.custom_fields["npn_processing_example"] = {
      "example_upload" => {
        "short_url" => "upload://example.jpg",
      },
    }
    critique.custom_fields["npn_voice_note"] = {
      "upload" => {
        "short_url" => "upload://note.mp3",
      },
    }
    critique.save_custom_fields
  end

  def fields_for_guest
    get "/t/#{topic.id}.json"
    expect(response.status).to eq(200)
    posts = response.parsed_body.dig("post_stream", "posts")
    posts.find { |post| post["id"] == critique.id }.keys & fields
  end

  def fields_for(reader)
    sign_in(reader)
    fields_for_guest
  end

  it "goes to every reader who is signed in" do
    expect(fields_for_guest).to be_empty
    expect(fields_for(member)).to match_array(fields)
    expect(fields_for(photographer)).to match_array(fields)
    expect(fields_for(critic)).to match_array(fields)
    expect(fields_for(moderator)).to match_array(fields)
  end

  it "respects the visibility of a hidden post" do
    critique.hide!(PostActionType.types[:inappropriate])

    expect(fields_for_guest).to be_empty
    expect(fields_for(member)).to be_empty
    expect(fields_for(photographer)).to be_empty
    expect(fields_for(critic)).to match_array(fields)
    expect(fields_for(moderator)).to match_array(fields)

    critique.unhide!
    expect(fields_for(member)).to match_array(fields)
  end

  it "respects Discourse's setting for who can see hidden posts" do
    group = Fabricate(:group)
    group.add(member)
    SiteSetting.hidden_post_visible_groups = "#{SiteSetting.hidden_post_visible_groups}|#{group.id}"
    critique.hide!(PostActionType.types[:inappropriate])

    expect(fields_for(member)).to match_array(fields)
    expect(fields_for(photographer)).to be_empty
  end

  it "respects that the critic deleted the post" do
    PostDestroyer.new(critic, critique).destroy
    expect(critique.reload.user_deleted).to eq(true)

    expect(fields_for_guest).to be_empty
    expect(fields_for(member)).to be_empty
    expect(fields_for(photographer)).to be_empty
    expect(fields_for(critic)).to be_empty
    expect(fields_for(moderator)).to be_empty

    PostDestroyer.new(critic, critique).recover
    expect(fields_for(member)).to match_array(fields)
  end
end
