# frozen_string_literal: true

require "rails_helper"

describe CurrentUserSerializer do
  fab!(:group)
  fab!(:member) { Fabricate(:user).tap { |user| group.add(user) } }
  fab!(:other, :user)
  fab!(:moderator)

  before { SiteSetting.npn_critique_reply_enabled = true }

  def allowed(attribute)
    [member, other, moderator].map do |user|
      described_class.new(user, scope: Guardian.new(user), root: false).as_json[attribute]
    end
  end

  it "tells who may critique" do
    expect(allowed(:npn_critique_reply_can_critique)).to eq([true, true, true])

    SiteSetting.npn_critique_reply_allowed_group_ids = group.id.to_s
    expect(allowed(:npn_critique_reply_can_critique)).to eq([true, false, true])
  end

  it "tells who may use the visual tools" do
    expect(allowed(:npn_critique_reply_can_use_visual_notes)).to eq([false, false, true])

    SiteSetting.npn_critique_reply_visual_notes_allowed_group_ids = group.id.to_s
    expect(allowed(:npn_critique_reply_can_use_visual_notes)).to eq([true, false, true])
  end

  it "tells members of their own unfinished critiques" do
    topic = Fabricate(:post).topic
    DiscourseNpnCritiqueReply::DraftStore.save(
      user_id: member.id,
      topic_id: topic.id,
      payload: {
        "updated_at" => Time.now.utc.iso8601,
      },
    )
    mine, others, moderators =
      allowed(:npn_unfinished_critiques).map { |start| start[:list].pluck(:topic_id) }

    expect(mine).to eq([topic.id])
    expect(others).to eq([])
    expect(moderators).to eq([])
  end

  it "says nothing while the plugin is off" do
    SiteSetting.npn_critique_reply_enabled = false
    expect(allowed(:npn_critique_reply_can_critique)).to eq([nil, nil, nil])
    expect(allowed(:npn_critique_reply_can_use_visual_notes)).to eq([nil, nil, nil])
    expect(allowed(:npn_unfinished_critiques)).to eq([nil, nil, nil])
  end
end
