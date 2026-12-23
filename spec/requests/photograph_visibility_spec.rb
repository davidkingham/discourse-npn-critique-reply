# frozen_string_literal: true

require "rails_helper"

describe "The photograph's data on a topic page" do
  fab!(:photographer) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:critic, :user)
  fab!(:member, :user)
  fab!(:moderator)
  fab!(:photo) { Fabricate(:post, user: photographer) }
  fab!(:topic) { photo.topic }
  fab!(:critique) { Fabricate(:post, topic: topic, user: critic) }

  before do
    SiteSetting.npn_critique_reply_enabled = true
    topic.upsert_custom_fields("npn_submission_type" => "image_critique")
  end

  # Whether the page has the data, and what it says about the photograph.
  def page_for_guest(path = "/t/#{topic.id}.json")
    get path
    expect(response.status).to eq(200)
    body = response.parsed_body
    expect(body).to include("npn_critique_reply", "npn_critique_reply_photograph_hidden")
    [body["npn_critique_reply"].present?, body["npn_critique_reply_photograph_hidden"]]
  end

  def page_for(reader, *path)
    sign_in(reader)
    page_for_guest(*path)
  end

  let(:shown) { [true, false] }
  let(:hidden) { [false, true] }

  it "goes to every reader of a visible post" do
    expect(page_for_guest).to eq(shown)
    [member, photographer, critic, moderator].each do |reader|
      expect(page_for(reader)).to eq(shown)
    end
  end

  it "respects the visibility of a hidden post" do
    photo.hide!(PostActionType.types[:inappropriate])

    expect(page_for_guest).to eq(hidden)
    [member, critic].each { |reader| expect(page_for(reader)).to eq(hidden) }
    [photographer, moderator].each { |reader| expect(page_for(reader)).to eq(shown) }

    photo.unhide!
    [member, critic].each { |reader| expect(page_for(reader)).to eq(shown) }
  end

  it "respects the groups that may see hidden posts" do
    group = Fabricate(:group)
    group.add(member)
    SiteSetting.hidden_post_visible_groups = group.id.to_s
    photo.hide!(PostActionType.types[:inappropriate])

    expect(page_for(member)).to eq(shown)
    expect(page_for(critic)).to eq(hidden)
  end

  it "respects it on a page without the first post" do
    TopicView.stubs(:chunk_size).returns(1)
    path = "/t/#{topic.slug}/#{topic.id}.json?page=2"
    expect(page_for(member, path)).to eq(shown)
    expect(response.parsed_body.dig("post_stream", "posts").map { it["id"] }).to eq([critique.id])

    photo.hide!(PostActionType.types[:inappropriate])
    expect(page_for(member, path)).to eq(hidden)
    expect(page_for(moderator, path)).to eq(shown)
  end

  it "respects a post that its author deleted and brought back" do
    PostDestroyer.new(photographer, photo).destroy
    expect(page_for_guest).to eq(hidden)
    [member, photographer, critic].each { |reader| expect(page_for(reader)).to eq(hidden) }

    PostDestroyer.new(photographer, photo.reload).recover
    [member, photographer, critic].each { |reader| expect(page_for(reader)).to eq(shown) }
  end

  it "stays with a moderator on a deleted topic" do
    PostDestroyer.new(moderator, photo).destroy
    expect(page_for(moderator)).to eq(shown)
  end
end
