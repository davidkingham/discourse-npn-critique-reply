# frozen_string_literal: true

module DiscourseNpnCritiqueReply
  # The critiques that a member has started and not posted yet. Home and the
  # member's Drafts page lead back to them.
  #
  # Discourse's own list can't carry them. It opens a draft in the composer, or
  # goes to the topic, and a count above zero also puts a menu of drafts beside
  # "New Topic", which would be empty.
  #
  # Only for the member themselves, and only the ones they can go on with: the
  # rules are those of `isCritiqueEligible` in the browser.
  module UnfinishedCritiques
    CHANNEL = "/npn-unfinished-critiques"

    # A save follows every pause in writing, and open pages needn't hear of each
    # one. They do when the one before is older than this.
    QUIET_FOR = 1.minute

    module_function

    def enabled?
      SiteSetting.npn_critique_reply_enabled && SiteSetting.npn_critique_reply_server_drafts_enabled
    end

    # What a page starts with. The position comes first, so that a change made
    # while the list is read isn't missed.
    def for_page(user)
      { message_bus_last_id: MessageBus.last_id(channel(user)), list: list(user) }
    end

    # The one saved last comes first.
    def list(user)
      return [] unless enabled? && Access.can_critique?(user)

      saved = DraftStore.times_by_topic(user_id: user.id)
      return [] if saved.empty?

      guardian = Guardian.new(user)
      first_posts =
        Post
          .with_deleted
          .where(topic_id: saved.keys, post_number: 1)
          .includes(:user)
          .index_by(&:topic_id)

      Topic
        .where(id: saved.keys)
        .includes(:category)
        .select { |topic| can_go_on?(topic, first_posts[topic.id], guardian) }
        .sort_by { |topic| saved[topic.id][:saved_at] }
        .reverse
        .map do |topic|
          {
            topic_id: topic.id,
            title: topic.title,
            url: topic.relative_url,
            **saved[topic.id],
          }
        end
    rescue => e
      # Every page of the member's starts with this, and works without it.
      Discourse.warn_exception(e, message: "[discourse-npn-critique-reply] no unfinished critiques")
      []
    end

    # After a draft was saved, opened or deleted. `last` is when that happened
    # before.
    def changed(user, last: nil)
      return if last.present? && last > QUIET_FOR.ago.utc.iso8601

      MessageBus.publish(channel(user), { list: list(user) }, user_ids: [user.id])
    rescue => e
      # The draft itself is saved. Another page tells the member later.
      Discourse.warn_exception(e, message: "[discourse-npn-critique-reply] open pages not told")
    end

    def channel(user)
      "#{CHANNEL}/#{user.id}"
    end

    def can_go_on?(topic, first_post, guardian)
      return false if topic.closed || topic.archived || !in_enabled_category?(topic)
      return false if !guardian.can_see?(topic) || !guardian.can_create_post_on_topic?(topic)

      first_post&.topic = topic
      !Access.photograph_hidden?(first_post, guardian)
    end

    # Without a list of categories, a photograph's own data decides. It was
    # there when the draft was made.
    def in_enabled_category?(topic)
      ids = SiteSetting.npn_critique_reply_enabled_category_ids.split("|").map(&:to_i)
      ids.empty? || ids.include?(topic.category_id)
    end
  end
end
