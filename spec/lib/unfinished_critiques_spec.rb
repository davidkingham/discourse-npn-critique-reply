# frozen_string_literal: true

require "rails_helper"

describe DiscourseNpnCritiqueReply::UnfinishedCritiques do
  fab!(:member) { Fabricate(:user, trust_level: TrustLevel[2]) }
  fab!(:other) { Fabricate(:user, trust_level: TrustLevel[2]) }
  fab!(:category)
  fab!(:reeds) { photograph("Frosted reeds at dawn") }
  fab!(:ridge) { photograph("The far ridge at dusk") }

  before do
    SiteSetting.npn_critique_reply_enabled = true
    SiteSetting.npn_critique_reply_enabled_category_ids = category.id.to_s
  end

  def photograph(title)
    Fabricate(:post, topic: Fabricate(:topic, category:, title:)).topic
  end

  def start_critique(topic, user: member, at: Time.zone.now)
    freeze_time(at) do
      DiscourseNpnCritiqueReply::DraftStore.save(
        user_id: user.id,
        topic_id: topic.id,
        payload:
          DiscourseNpnCritiqueReply::DraftNormalizer.normalize(
            { "overall_critique_text" => "The light holds." },
            topic_id: topic.id,
            user_id: user.id,
          ),
      )
    end
  end

  def topics(user = member)
    described_class.list(User.find(user.id)).map { |critique| critique[:topic_id] }
  end

  it "lists the member's own drafts, the one saved last first" do
    now = Time.zone.parse("2026-12-20 10:00")
    start_critique(ridge, at: now)
    start_critique(reeds, at: now + 1.hour)
    freeze_time(now + 1.day)

    expect(described_class.list(member)).to eq(
      [
        {
          topic_id: reeds.id,
          title: "Frosted reeds at dawn",
          url: reeds.relative_url,
          saved_at: "2026-12-20T11:00:00Z",
          kept_until: "2027-01-19T11:00:00Z",
        },
        {
          topic_id: ridge.id,
          title: "The far ridge at dusk",
          url: ridge.relative_url,
          saved_at: "2026-12-20T10:00:00Z",
          kept_until: "2027-01-19T10:00:00Z",
        },
      ],
    )

    freeze_time(now + 2.days)
    DiscourseNpnCritiqueReply::DraftStore.keep(user_id: member.id, topic_id: ridge.id)
    expect(described_class.list(member).last).to include(
      saved_at: "2026-12-20T10:00:00Z",
      kept_until: "2027-01-21T10:00:00Z",
    )
    expect(topics).to eq([reeds.id, ridge.id])

    SiteSetting.npn_critique_reply_draft_ttl_days = 0
    expect(described_class.list(member).first[:kept_until]).to eq(nil)
  end

  it "shows nobody the drafts of somebody else" do
    start_critique(reeds)
    # An id that starts with the member's.
    neighbor = Fabricate(:user, id: "#{member.id}0".to_i)
    start_critique(ridge, user: neighbor)

    expect(topics).to eq([reeds.id])
    expect(topics(other)).to eq([])
    expect(topics(Fabricate(:admin))).to eq([])
  end

  it "is empty when something goes wrong, so that the page still loads" do
    start_critique(reeds)
    Guardian.any_instance.stubs(:can_see?).raises("a fault")
    expect(described_class.list(member)).to eq([])
  end

  it "leaves out a draft that is too old" do
    start_critique(reeds, at: 31.days.ago)
    expect(topics).to eq([])
  end

  context "when the member can't go on" do
    before do
      start_critique(reeds)
      expect(topics).to eq([reeds.id])
    end

    after { expect(topics).to eq([]) }

    it("leaves out a closed topic") { reeds.update!(closed: true) }
    it("leaves out an archived topic") { reeds.update!(archived: true) }
    it("leaves out a deleted topic") { reeds.trash! }
    it("leaves out a topic that is gone for good") { reeds.destroy! }
    it("leaves out a photograph that is deleted") { reeds.first_post.trash! }

    it("leaves out a photograph that its author deleted") do
      reeds.first_post.update!(user_deleted: true)
    end

    it("leaves out a photograph that is hidden") { reeds.first_post.update!(hidden: true) }

    it "leaves out a category that is private now" do
      category.set_permissions(Fabricate(:group) => :full)
      category.save!
    end

    it "leaves out a category where they can only read" do
      category.set_permissions(everyone: :readonly)
      category.save!
    end

    it "leaves out a topic that was moved out of the critique categories" do
      reeds.update!(category: Fabricate(:category))
    end

    it "leaves out everything for a member who may not critique any more" do
      SiteSetting.npn_critique_reply_allowed_group_ids = Fabricate(:group).id.to_s
    end

    it "leaves out everything while drafts are off" do
      SiteSetting.npn_critique_reply_server_drafts_enabled = false
    end
  end
end
