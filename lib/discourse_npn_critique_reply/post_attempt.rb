# frozen_string_literal: true

module DiscourseNpnCritiqueReply
  # Tells whether a press of "Post Critique" made it into the topic, when its
  # answer got lost on a weak connection.
  #
  # The workspace gives every press a random key, and the post keeps that key.
  # So a critique is found by its key, never by its words. A draft names the
  # keys that its words went through (see npn-critique-reply-post-keys.js).
  module PostAttempt
    KEY_FIELD = "npn_critique_key"
    # The text as it was sent, so that an update can't replace a later correction.
    DIGEST_FIELD = "npn_critique_sent_digest"

    # The workspace that updated the post last, and the text it left.
    UPDATE_FIELD = "npn_critique_update"

    KEY_FORMAT = /\A[a-zA-Z0-9-]{16,40}\z/
    MAX_KEYS = 20

    # How long a key without a post is refused. No request is on its way for
    # longer than that.
    WITHDRAWN_FOR = 1.hour

    module_function

    def clean_keys(keys)
      Array.wrap(keys).grep(String).grep(KEY_FORMAT).last(MAX_KEYS)
    end

    # The newest post among these presses, also when it was deleted since: that
    # one was posted too.
    def find_post(user_id:, keys:)
      return if keys.blank?

      ids = PostCustomField.where(name: KEY_FIELD).where("left(value, 200) IN (?)", keys)
      Post.with_deleted.where(user_id: user_id, id: ids.select(:post_id)).order(:id).last
    end

    # An author's own delete leaves the post in place for a day.
    def deleted?(post)
      post.trashed? || post.user_deleted
    end

    # What the workspace needs to go there, or to update it.
    def post_json(post)
      {
        id: post.id,
        post_number: post.post_number,
        topic_id: post.topic_id,
        url: post.url,
        key: post.custom_fields[KEY_FIELD],
        text_digest: post.custom_fields[DIGEST_FIELD],
        visual_notes: post.custom_fields["npn_visual_notes"].present?,
      }
    end

    # Posting and looking take turns, so that a look never misses a critique
    # that is just being posted.
    def in_turn(user_id:, topic_id:, &block)
      DistributedMutex.synchronize("npn_critique_post_#{user_id}_#{topic_id}", &block)
    end

    # A request can still be on its way when nobody waits for it any more. From
    # now on it is refused. `post` is the one that its critique ended up in: the
    # critic pressed again, or posted from another tab with the same draft.
    def withdraw(user_id:, keys:, post: nil)
      keys.each do |key|
        Discourse.redis.set(
          withdrawn_key(user_id, key),
          post&.id.to_i,
          ex: (post ? 30.days : WITHDRAWN_FOR).to_i,
          nx: post.nil?,
        )
      end
    end

    def withdrawn?(user_id:, key:)
      Discourse.redis.exists?(withdrawn_key(user_id, key))
    end

    def find_later_post(user_id:, keys:)
      return if keys.blank?

      ids = Discourse.redis.mget(*keys.map { |key| withdrawn_key(user_id, key) })
      Post.with_deleted.where(user_id: user_id, id: ids.map(&:to_i)).order(:id).last
    end

    def remember_update(post, keys)
      return if keys.empty?

      post.custom_fields[UPDATE_FIELD] = "#{keys.last} #{PostedText.digest(post.raw)}"
      post.save_custom_fields
    end

    # Whether nobody else has changed the post since this workspace did.
    def last_updated_by?(post, keys)
      key, digest = post.custom_fields[UPDATE_FIELD].to_s.split
      keys.include?(key) && digest == PostedText.digest(post.raw)
    end

    def withdrawn_key(user_id, key)
      "npn_critique_withdrawn_#{user_id}_#{key}"
    end
  end
end
