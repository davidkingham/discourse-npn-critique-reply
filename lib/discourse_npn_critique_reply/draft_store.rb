# frozen_string_literal: true

module DiscourseNpnCritiqueReply
  # PluginStore wrapper for the per-user/per-topic critique workspace
  # draft. One active draft per (user_id, topic_id); save overwrites,
  # delete removes, and fetch returns nil for missing or expired drafts.
  #
  # We deliberately use PluginStore rather than a new table — drafts are
  # small (≤ a few KB), short-lived, low-volume, and we want zero
  # migration risk. If draft volume ever grows beyond what PluginStore
  # comfortably supports, swap this module's internals for a table
  # without touching callers.
  module DraftStore
    PLUGIN_NAME = "discourse-npn-critique-reply"

    module_function

    def key_for(user_id:, topic_id:)
      "#{key_prefix(user_id)}#{topic_id.to_i}"
    end

    def key_prefix(user_id)
      "draft:user:#{user_id.to_i}:topic:"
    end

    # Returns the stored draft hash, or nil when no draft exists or the
    # draft is older than the configured TTL (in which case it is also
    # deleted as a side-effect). Named `fetch` rather than `load` to
    # avoid colliding with Ruby's `Kernel#load` — the latter trips
    # Discourse's UseRequireRelative cop when callers write
    # `DraftStore.load(...)`.
    def fetch(user_id:, topic_id:)
      key = key_for(user_id: user_id, topic_id: topic_id)
      raw = PluginStore.get(PLUGIN_NAME, key)
      return nil unless raw.is_a?(Hash)

      if expired?(raw)
        PluginStore.remove(PLUGIN_NAME, key)
        return nil
      end

      raw
    end

    # Stores the already-normalized payload. Callers MUST run the
    # payload through DraftNormalizer first — we don't re-normalize here
    # so the controller has a single source of validation truth.
    def save(user_id:, topic_id:, payload:)
      key = key_for(user_id: user_id, topic_id: topic_id)
      PluginStore.set(PLUGIN_NAME, key, payload)
      payload
    end

    # The saves of a workspace can overtake each other on the way. The one that
    # was sent last counts, whichever arrives last.
    def save_newest(user_id:, topic_id:, payload:)
      DistributedMutex.synchronize("npn_critique_draft_#{user_id}_#{topic_id}") do
        stored = fetch(user_id: user_id, topic_id: topic_id)
        next if stored && overtaken?(payload["version"], by: stored["version"])

        save(user_id: user_id, topic_id: topic_id, payload: payload)
      end
    end

    # Changes what is on screen in the draft of this version. Another one stays
    # as it is, and so does the time when it was saved.
    def save_view(user_id:, topic_id:, version:, view:)
      add(user_id: user_id, topic_id: topic_id) do |draft|
        view.slice(*DraftNormalizer::VIEW_FIELDS) if version_of(draft) == version
      end
    end

    # Starts the draft's days again. What is in it stays as it is, and so does
    # the time when it was saved.
    def keep(user_id:, topic_id:)
      add(user_id: user_id, topic_id: topic_id) { { "opened_at" => Time.now.utc.iso8601 } }
    end

    # Adds to the draft what the block returns for it.
    def add(user_id:, topic_id:)
      row = find_row(user_id: user_id, topic_id: topic_id)
      return if row.nil?

      draft = PluginStore.cast_value(row.type_name, row.value)
      fields = yield(draft)
      return if fields.nil?

      # Not if it was saved again in this very moment.
      PluginStoreRow.where(id: row.id, value: row.value).update_all(
        value: draft.merge(fields).to_json,
      )
    end

    def delete(user_id:, topic_id:)
      key = key_for(user_id: user_id, topic_id: topic_id)
      PluginStore.remove(PLUGIN_NAME, key)
      true
    end

    # Deletes the draft of a critique that was posted, but only if the post has
    # all of its words. Another tab, or the workspace opened again while the
    # critique was on its way, may have saved more by now.
    #
    # `keys` are those of the workspace that posted: whatever it saved is in the
    # post. `version` is the draft it was opened with. An older workspace has
    # neither, and its drafts have no version.
    def delete_posted(user_id:, topic_id:, keys:, version:)
      row = find_row(user_id: user_id, topic_id: topic_id)
      return if row.nil?

      draft = PluginStore.cast_value(row.type_name, row.value)
      is_posted =
        if keys.empty?
          draft["version"].blank?
        else
          keys.include?(key_of(draft["version"])) || version_of(draft) == version
        end
      return unless is_posted

      # Not if it was saved again in this very moment.
      PluginStoreRow.where(id: row.id, value: row.value).delete_all
    end

    def find_row(user_id:, topic_id:)
      PluginStoreRow.find_by(
        plugin_name: PLUGIN_NAME,
        key: key_for(user_id: user_id, topic_id: topic_id),
      )
    end

    # An older workspace saves without a version.
    def version_of(draft)
      draft["version"].presence || draft["updated_at"].to_s
    end

    # "<key>.<number of the save>"
    def key_of(version)
      version.to_s.split(".").first
    end

    # Only saves of the same workspace can be compared.
    def overtaken?(version, by:)
      key, number = version.to_s.split(".")
      newer_key, newer_number = by.to_s.split(".")
      key.present? && key == newer_key && number.to_i < newer_number.to_i
    end

    # Lighter-weight than .fetch when callers only want to know whether
    # a draft is there (e.g. the topic-view serializer deciding whether
    # to surface "Resume Draft" on the Start button). Behaviour matches
    # .fetch: expired drafts are pruned and reported as missing.
    def exists?(user_id:, topic_id:)
      !fetch(user_id: user_id, topic_id: topic_id).nil?
    end

    # Whether a draft needs this file: a photograph in its text, a processing
    # example or a voice note. Only the draft knows of it until it is posted.
    def uses_upload?(upload)
      names = [upload.sha1, upload.base62_sha1].compact_blank
      return false if names.empty?

      PluginStoreRow
        .where(plugin_name: PLUGIN_NAME)
        .where("starts_with(key, 'draft:user:')")
        .where("value LIKE ANY (ARRAY[?])", names.map { |name| "%#{name}%" })
        .pluck(:type_name, :value)
        .any? do |type, value|
          draft = PluginStore.cast_value(type, value)
          draft.is_a?(Hash) && !expired?(draft)
        end
    end

    # When each of the user's drafts was saved and until when it is kept, by
    # topic, without the expired ones.
    def times_by_topic(user_id:)
      prefix = key_prefix(user_id)
      PluginStoreRow
        .where(plugin_name: PLUGIN_NAME)
        .where("starts_with(key, ?)", prefix)
        .pluck(:key, :type_name, :value)
        .filter_map do |key, type, value|
          draft = PluginStore.cast_value(type, value)
          next if !draft.is_a?(Hash) || expired?(draft)

          times = { saved_at: draft["updated_at"].to_s, kept_until: kept_until(draft) }
          [key.delete_prefix(prefix).to_i, times]
        end
        .to_h
    end

    # When the draft goes if it is left alone. Nil when it never does.
    def kept_until(draft)
      ttl_days = SiteSetting.npn_critique_reply_draft_ttl_days.to_i
      from = kept_from(draft)
      (Time.iso8601(from) + ttl_days.days).iso8601 if ttl_days > 0 && from.present?
    end

    # When the draft was last saved or opened. Its days count from here.
    def kept_from(draft)
      draft["opened_at"] || draft["updated_at"]
    end

    def expired?(payload)
      ttl_days = SiteSetting.npn_critique_reply_draft_ttl_days.to_i
      return false if ttl_days <= 0

      from = kept_from(payload)
      return false if from.blank?

      cutoff = Time.now.utc - (ttl_days * 24 * 60 * 60)
      Time.iso8601(from.to_s) < cutoff
    rescue ArgumentError
      # Unparseable timestamp — treat as expired so we don't keep junk
      # around forever.
      true
    end
  end
end
