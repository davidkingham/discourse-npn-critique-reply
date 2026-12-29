# frozen_string_literal: true

module DiscourseNpnCritiqueReply
  # Creates a normal Discourse reply on behalf of the critique workspace
  # modal. We go through PostCreator unchanged — no skip_guardian, no
  # skip_validations — so the reply is indistinguishable from one posted
  # via the standard composer (same cooking, same rate limits, same
  # MessageBus events, same notifications).
  #
  # The endpoint is intentionally small: validate the topic + permission +
  # raw text, hand off to PostCreator, translate its errors into a JSON
  # response. The client is the only thing that knows about prompts /
  # revision prefixes / modal state — the server just sees raw text.
  class CritiqueRepliesController < ::ApplicationController
    requires_plugin DiscourseNpnCritiqueReply::PLUGIN_NAME
    requires_login

    # POST /npn-critique-reply/topics/:topic_id/replies
    def create
      topic_id = params.require(:topic_id).to_i
      raw = submitted_raw

      if raw.blank?
        render_json_error I18n.t("npn_critique_reply.errors.empty_raw"), status: 422
        return
      end

      topic = Topic.find_by(id: topic_id)
      raise Discourse::NotFound unless topic

      @keys = PostAttempt.clean_keys(params[:keys])
      # An older workspace sends no keys.
      return create_post(topic, raw) if @keys.empty?

      PostAttempt.in_turn(user_id: current_user.id, topic_id: topic.id) do
        earlier_keys = @keys[...-1] + PostAttempt.clean_keys(opened_draft[:keys])
        post = find_own_post(@keys + earlier_keys)
        # It was deleted since, and the critic posts again.
        post = nil if post && PostAttempt.deleted?(post) && post_key(post) != @keys.last
        if post && sent?(post, raw)
          render_post(post)
        elsif post
          # Other text could only replace the critique, so the critic is asked.
          render_changed_since(post)
        elsif PostAttempt.withdrawn?(user_id: current_user.id, key: @keys.last)
          render_json_error I18n.t("npn_critique_reply.errors.withdrawn"), status: 409
        elsif (post = create_post(topic, raw))
          PostAttempt.withdraw(user_id: current_user.id, keys: earlier_keys, post: post)
        end
      end
    end

    # POST /npn-critique-reply/topics/:topic_id/replies/settle
    #
    # For a workspace that got no answer: the post, if there is one. If not,
    # there won't be one either, so the critic can be told that it isn't posted.
    def settle
      RateLimiter.new(current_user, "npn_critique_settle", 60, 1.minute).performed!

      keys = PostAttempt.clean_keys(params[:keys])
      post =
        PostAttempt.in_turn(user_id: current_user.id, topic_id: params[:topic_id].to_i) do
          found = find_own_post(keys)
          # Nobody can go to a post that was deleted, and the words must stay.
          found = nil if found && PostAttempt.deleted?(found)
          PostAttempt.withdraw(user_id: current_user.id, keys: keys) unless found
          found
        end

      render json: { post: post && post_json(post) }
    end

    # PUT /npn-critique-reply/posts/:post_id/critique
    #
    # Reopens a previously-posted critique for editing. Updates the
    # post's raw markdown via the standard PostRevisor (creates a
    # normal Discourse edit revision) and replaces the
    # `npn_visual_notes` custom field with the freshly-normalised
    # payload. Only the post author (or staff) can call this — we
    # require an existing `npn_visual_notes` payload on the post so
    # this endpoint can't be used to retroactively attach
    # metadata to arbitrary posts.
    def update
      post_id = params.require(:post_id).to_i
      raw = submitted_raw

      if raw.blank?
        render_json_error I18n.t("npn_critique_reply.errors.empty_raw"), status: 422
        return
      end

      post = Post.find_by(id: post_id)
      raise Discourse::NotFound if post.nil? || post.user_deleted

      # Only the author (or staff) — guard against editing someone
      # else's critique even if they happen to have edit permissions
      # through other Discourse mechanisms.
      unless post.user_id == current_user.id || current_user.staff?
        raise Discourse::InvalidAccess
      end

      # Gate the endpoint to existing critique replies. Without this,
      # a user could attach plugin metadata to any post they own via
      # this endpoint, bypassing the create path entirely. A post
      # qualifies if it carries the visual-notes payload, the
      # processing-example payload or a voice note — all flavours of
      # plugin-created critique should be reopenable here — or the key of
      # the press that posted it (see PostAttempt).
      if post.custom_fields["npn_visual_notes"].blank? &&
           post.custom_fields["npn_processing_example"].blank? &&
           post.custom_fields["npn_voice_note"].blank? &&
           post.custom_fields[PostAttempt::KEY_FIELD].blank?
        raise Discourse::InvalidAccess
      end

      # PostRevisor#revise! performs no permission checks of its own — core
      # normally gates edits in PostsController via guardian.ensure_can_edit!.
      # Enforce it here too so staff-locked posts, archived topics, silenced
      # users, and deleted posts can't be edited through this endpoint.
      guardian.ensure_can_edit!(post)

      # Someone corrected the post after the workspace had opened it. An update
      # that is sent again, because its answer got lost, may go through, also
      # with more words.
      digest = params[:text_digest].presence
      keys = PostAttempt.clean_keys(params[:keys])
      if digest && digest != PostedText.digest(post.raw) && raw != post.raw &&
           !PostAttempt.last_updated_by?(post, keys)
        render_json_error I18n.t("npn_critique_reply.errors.changed_meanwhile"), status: 409
        return
      end

      revisor = PostRevisor.new(post)
      success = revisor.revise!(current_user, { raw: raw }, expected_raw: post.raw)

      # revise! returns false BOTH on a genuine failure (which populates
      # post.errors) AND on a no-op edit where the raw is byte-identical
      # (empty errors). Only the former is an error; a no-op must still fall
      # through so a metadata-only change (e.g. annotations edited but the
      # rendered raw unchanged) is reconciled instead of being lost behind a
      # spurious 422. This return happens BEFORE we touch the visual-notes
      # custom field so a real failure leaves the post completely unchanged.
      if !success && post.errors.present?
        render_json_error post.errors.full_messages.join(". ").presence ||
          I18n.t("npn_critique_reply.errors.create_failed"), status: 422
        return
      end

      PostAttempt.remember_update(post, keys)
      sync_visual_notes_for_update(post)
      sync_processing_example_for_update(post)
      sync_voice_note_for_update(post)

      render_post(post)
    end

    private

    # As PostCreator and PostRevisor save it, so that it can be compared.
    def submitted_raw
      TextCleaner.normalize_whitespaces(params[:raw].to_s).strip
    end

    def find_own_post(keys)
      attempt = { user_id: current_user.id, keys: keys }
      PostAttempt.find_post(**attempt) || PostAttempt.find_later_post(**attempt)
    end

    # The draft that the workspace was opened with, as { version, keys }.
    def opened_draft
      params[:draft].is_a?(ActionController::Parameters) ? params[:draft] : {}
    end

    def post_key(post)
      post.custom_fields[PostAttempt::KEY_FIELD]
    end

    # Whether the post was made with this very text, or has it by now.
    def sent?(post, raw)
      post.raw == raw ||
        post.custom_fields[PostAttempt::DIGEST_FIELD] == PostedText.digest(raw)
    end

    def render_changed_since(post)
      render json: {
               errors: [I18n.t("npn_critique_reply.errors.already_posted")],
               post: post_json(post),
             },
             status: :conflict
    end

    # Renders the answer, and returns the post if there is one.
    def create_post(topic, raw)
      # Explicit Guardian check gives a clean 403 with a friendly message;
      # PostCreator would also refuse, but with a less specific error.
      unless guardian.can_create_post_on_topic?(topic)
        error = guardian.can_see?(topic) && topic.closed? ? "topic_closed" : "cannot_reply"
        render_json_error I18n.t("npn_critique_reply.errors.#{error}"), status: 403
        return
      end

      creator =
        PostCreator.new(
          current_user,
          raw: raw,
          topic_id: topic.id,
          # Saved together with the post.
          custom_fields: attempt_fields(raw),
        )
      post = creator.create

      if creator.errors.present?
        render_json_error creator.errors.full_messages.join(". "), status: 422
        return
      end

      unless post
        # PostCreator can return nil without populating errors in odd
        # edge cases (e.g. a model callback aborts silently). Surface a
        # generic message so the modal never gets a 200 with no post.
        render_json_error I18n.t("npn_critique_reply.errors.create_failed"), status: 422
        return
      end

      attach_visual_notes(post, params[:visual_notes], topic_id: topic.id)
      attach_processing_example(post, params[:processing_example], topic: topic)
      attach_voice_note(post, params[:voice_note])

      delete_posted_draft(topic)
      render_post(post)
      post
    end

    def delete_posted_draft(topic)
      DraftStore.delete_posted(
        user_id: current_user.id,
        topic_id: topic.id,
        keys: @keys,
        version: opened_draft[:version],
      )
      UnfinishedCritiques.changed(current_user)
    rescue => e
      # The critique is posted. A draft that stays behind does no harm.
      Discourse.warn_exception(
        e,
        message: "[discourse-npn-critique-reply] failed to delete the draft " \
          "of a posted critique (topic=#{topic.id})",
      )
    end

    def attempt_fields(raw)
      return if @keys.empty?

      {
        PostAttempt::KEY_FIELD => @keys.last,
        PostAttempt::DIGEST_FIELD => PostedText.digest(raw),
      }
    end

    def render_post(post)
      render json: { success: true, post: post_json(post) }
    end

    def post_json(post)
      PostAttempt.post_json(post)
    end

    # Edit-mode visual-notes reconciliation. The client always sends a
    # `visual_notes` key in update payloads; the value distinguishes
    # the three cases:
    #
    #   • non-blank payload  → replace the stored npn_visual_notes
    #     custom field with the freshly-normalised wrapper (same
    #     path the create endpoint takes via `attach_visual_notes`).
    #
    #   • explicit null/blank → DELETE the custom field. This is the
    #     signal the modal sends when the user removed every
    #     annotation OR clicked "Continue without visual notes" in
    #     edit mode. Without this branch the post body would become
    #     text-only while the stored payload stayed stale, and the
    #     "Edit Visual Critique" post-menu button (gated on the
    #     custom field's presence via the post serializer) would
    #     keep appearing on a post that no longer has visuals.
    #
    #   • key absent         → no-op. Defensive case for a stale
    #     client (e.g. a browser tab loaded before the deploy that
    #     introduced the always-include-the-key contract). Leaves
    #     the existing field untouched rather than wiping it.
    def sync_visual_notes_for_update(post)
      return unless params.key?(:visual_notes)

      payload = params[:visual_notes]
      if payload.blank?
        clear_visual_notes(post)
        return
      end

      # Non-blank payload: normalize first, then decide. The
      # normaliser may reduce a malformed wrapper (e.g. an empty
      # annotations array with no visual_output) to something
      # effectively blank — in update mode that should ALSO clear,
      # not silently leave a stale field behind. Create mode
      # preserves the older "skip" behavior because there's nothing
      # pre-existing to clear there.
      payload_hash = payload.respond_to?(:to_unsafe_h) ? payload.to_unsafe_h : payload
      normalized =
        VisualNotesNormalizer.normalize(payload_hash, topic_id: post.topic_id)

      if blank_visual_notes?(normalized)
        clear_visual_notes(post)
      else
        post.custom_fields["npn_visual_notes"] = normalized
        post.save_custom_fields
      end
    rescue => e
      Discourse.warn_exception(
        e,
        message: "[discourse-npn-critique-reply] failed to sync " \
          "npn_visual_notes (post=#{post&.id})",
      )
    end

    # Drop the npn_visual_notes post custom field if present. No-op
    # when the field isn't there so a redundant clear doesn't churn
    # the database. Swallowed-and-logged on failure for the same
    # reason `attach_visual_notes` is non-fatal: the user-visible
    # update (the post body) already succeeded, so a custom-field
    # save error shouldn't surface as a 5xx.
    def clear_visual_notes(post)
      return if post.custom_fields["npn_visual_notes"].blank?
      post.custom_fields.delete("npn_visual_notes")
      post.save_custom_fields
    rescue => e
      Discourse.warn_exception(
        e,
        message: "[discourse-npn-critique-reply] failed to clear " \
          "npn_visual_notes (post=#{post&.id})",
      )
    end

    # Persists the structured visual-annotation metadata onto the
    # just-created reply as a JSON post custom field. Never raises:
    # the flattened JPEG + critique text are already valid in the post
    # body, so if storing the metadata fails we log and move on
    # rather than failing the reply the user already posted.
    def attach_visual_notes(post, raw, topic_id:)
      return if raw.blank?

      payload = raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : raw
      normalized = VisualNotesNormalizer.normalize(payload, topic_id: topic_id)

      # Skip storage when normalisation produced nothing meaningful
      # (e.g. annotations all dropped + no visual_output). Saving an
      # empty wrapper would just be noise for future readers.
      return if blank_visual_notes?(normalized)

      post.custom_fields["npn_visual_notes"] = normalized
      post.save_custom_fields
    rescue => e
      Discourse.warn_exception(
        e,
        message: "[discourse-npn-critique-reply] failed to attach " \
          "npn_visual_notes (post=#{post&.id})",
      )
    end

    def blank_visual_notes?(payload)
      return true unless payload.is_a?(Hash)
      annotations = payload["annotations"]
      visual_output = payload["visual_output"]
      annotations.blank? && visual_output.blank?
    end

    # ----- Processing example -------------------------------------------
    #
    # Mirrors the visual-notes attach/sync/clear triplet. Processing
    # examples are gated by two layers:
    #
    #   1. The global site setting
    #      (npn_critique_reply_processing_examples_enabled). When off,
    #      every attach/sync call is silently dropped — the endpoint
    #      returns success and the post body remains whatever the
    #      client built into `raw`, but no metadata is persisted.
    #
    #   2. The per-topic opt-out custom field
    #      (npn_processing_examples_allowed). Missing → allowed
    #      (backward compat with topics created before the field
    #      existed). Explicit-false → rejected.
    #
    # Both are silently dropped rather than raising 4xx so a stale
    # client (e.g. tab opened before the photographer opted out)
    # doesn't surface a confusing error after a successful post.
    def attach_processing_example(post, raw, topic:)
      return if raw.blank?
      return unless processing_example_allowed?(topic)

      payload = raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : raw
      normalized =
        ProcessingExampleNormalizer.normalize_for_post(payload, topic_id: topic.id)

      # Normalizer returns nil when there's no usable upload reference.
      # Don't persist an empty wrapper.
      return if normalized.nil?

      post.custom_fields["npn_processing_example"] = normalized
      post.save_custom_fields
    rescue => e
      Discourse.warn_exception(
        e,
        message: "[discourse-npn-critique-reply] failed to attach " \
          "npn_processing_example (post=#{post&.id})",
      )
    end

    # Edit-mode reconciliation. Same three-case contract as
    # `sync_visual_notes_for_update`:
    #
    #   • non-blank payload → replace the stored field
    #   • explicit null/blank → clear the stored field
    #   • key absent → no-op (defensive against pre-deploy clients)
    #
    # ALSO clears (not no-ops) when the global setting is off OR the
    # topic is opted out — those are stricter than the create path
    # because an existing field may have been written before the
    # setting/opt-out flipped, and the post body has already lost
    # the image markdown. Leaving the metadata behind would orphan
    # it relative to the visible post.
    def sync_processing_example_for_update(post)
      return unless params.key?(:processing_example)

      payload = params[:processing_example]
      topic = post.topic

      if payload.blank? || !processing_example_allowed?(topic)
        clear_processing_example(post)
        return
      end

      payload_hash = payload.respond_to?(:to_unsafe_h) ? payload.to_unsafe_h : payload
      normalized =
        ProcessingExampleNormalizer.normalize_for_post(
          payload_hash,
          topic_id: post.topic_id,
        )

      if normalized.nil?
        clear_processing_example(post)
      else
        post.custom_fields["npn_processing_example"] = normalized
        post.save_custom_fields
      end
    rescue => e
      Discourse.warn_exception(
        e,
        message: "[discourse-npn-critique-reply] failed to sync " \
          "npn_processing_example (post=#{post&.id})",
      )
    end

    def clear_processing_example(post)
      return if post.custom_fields["npn_processing_example"].blank?
      post.custom_fields.delete("npn_processing_example")
      post.save_custom_fields
    rescue => e
      Discourse.warn_exception(
        e,
        message: "[discourse-npn-critique-reply] failed to clear " \
          "npn_processing_example (post=#{post&.id})",
      )
    end

    # Voice note (experimental). Create path: persist only while the
    # experiment is on. The normalizer returns nil unless the audio is
    # actually embedded in the post body, so the metadata can't describe
    # a recording the post doesn't contain.
    def attach_voice_note(post, payload)
      return if payload.blank?
      return unless SiteSetting.npn_critique_reply_voice_note_experiment

      normalized = normalize_voice_note(payload, post)
      return if normalized.nil?

      post.custom_fields["npn_voice_note"] = normalized
      post.save_custom_fields
    rescue => e
      Discourse.warn_exception(
        e,
        message: "[discourse-npn-critique-reply] failed to attach " \
          "npn_voice_note (post=#{post&.id})",
      )
    end

    # Edit path. Same three-case contract as the other payloads:
    # non-blank → replace, explicit null → clear, key absent → no-op.
    # Deliberately NOT gated on the experiment setting: turning the
    # experiment off must not make an unrelated edit strip the pointer
    # timeline from a recording that is still in the post.
    def sync_voice_note_for_update(post)
      return unless params.key?(:voice_note)

      payload = params[:voice_note]
      normalized = payload.blank? ? nil : normalize_voice_note(payload, post)

      if normalized.nil?
        if post.custom_fields["npn_voice_note"].present?
          post.custom_fields.delete("npn_voice_note")
          post.save_custom_fields
        end
      else
        post.custom_fields["npn_voice_note"] = normalized
        post.save_custom_fields
      end
    rescue => e
      Discourse.warn_exception(
        e,
        message: "[discourse-npn-critique-reply] failed to sync " \
          "npn_voice_note (post=#{post&.id})",
      )
    end

    def normalize_voice_note(payload, post)
      hash = payload.respond_to?(:to_unsafe_h) ? payload.to_unsafe_h : payload
      VoiceNoteNormalizer.normalize(hash, raw: post.raw)
    end

    # Returns true when both the global setting permits processing
    # examples AND the topic isn't explicitly opted out. A missing
    # topic custom field is treated as "allowed" — see
    # TopicMetadataReader.normalize_optional_boolean_default_true.
    def processing_example_allowed?(topic)
      return false unless SiteSetting.npn_critique_reply_processing_examples_enabled
      return true if topic.nil?
      raw = topic.custom_fields["npn_processing_examples_allowed"]
      return true if raw.nil?
      return raw if raw == true || raw == false

      case raw.to_s.strip.downcase
      when "false", "f", "0", "no", "n"
        false
      else
        true
      end
    end
  end
end
