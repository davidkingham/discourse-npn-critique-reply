# frozen_string_literal: true

module DiscourseNpnCritiqueReply
  # Server-side critique workspace drafts. One draft per (current_user,
  # topic). Storage is PluginStore (see DraftStore); validation/shape
  # comes from DraftNormalizer.
  #
  # Auth/permission flow:
  #   • requires_login — drafts are always tied to current_user
  #   • topic must exist and the user must be able to see it
  #   • update/destroy additionally require can_create_post_on_topic? so
  #     a user can't accumulate drafts against a topic they can't reply
  #     to (we still allow #show on a now-closed topic so the user can
  #     read what they already saved, and update a draft that is there:
  #     a topic can close while the workspace is open)
  class DraftsController < ::ApplicationController
    requires_plugin DiscourseNpnCritiqueReply::PLUGIN_NAME
    requires_login

    before_action :find_topic
    before_action :ensure_drafts_enabled
    before_action :ensure_can_see_topic
    before_action :ensure_can_reply, only: %i[update destroy]

    # GET /npn-critique-reply/topics/:topic_id/draft
    #
    # The workspace asks when it opens. A draft that somebody comes back to is
    # kept from today on.
    def show
      draft = DraftStore.fetch(user_id: current_user.id, topic_id: @topic.id)
      if draft
        keep_from_today(draft)
        render json: { draft: draft.merge("version" => DraftStore.version_of(draft)) }
      else
        render json: { draft: nil }
      end
    rescue => e
      Rails.logger.error(
        "[npn-critique-reply] drafts#show raised " \
          "#{e.class}: #{e.message}\n#{e.backtrace.first(20).join("\n")}",
      )
      raise
    end

    # PUT /npn-critique-reply/topics/:topic_id/draft
    def update
      payload = params[:draft]
      payload = payload.to_unsafe_h if payload.respond_to?(:to_unsafe_h)
      normalized =
        DraftNormalizer.normalize(payload, topic_id: @topic.id, user_id: current_user.id)
      # A save can arrive after the critique it belongs to was posted.
      if (post = find_post(normalized))
        normalized["posted"] = PostAttempt.post_json(post)
      else
        draft = { user_id: current_user.id, topic_id: @topic.id }
        last_saved_at = DraftStore.fetch(**draft)&.dig("updated_at")
        DraftStore.save_newest(**draft, payload: normalized)
        UnfinishedCritiques.changed(current_user, last: last_saved_at)
      end
      render json: { draft: normalized }
    rescue => e
      # Discourse's default error wrapper turns this into a generic 500
      # without a backtrace in development.log. Log the full class +
      # message + first 20 frames here so a recurrence shows up in
      # the log instead of "Completed 500 Internal Server Error" with
      # no other clue. Re-raise so the framework still returns 500 —
      # this is purely a diagnostic shim.
      Rails.logger.error(
        "[npn-critique-reply] drafts#update raised " \
          "#{e.class}: #{e.message}\n#{e.backtrace.first(20).join("\n")}",
      )
      raise
    end

    # PUT /npn-critique-reply/topics/:topic_id/draft/view
    #
    # The critic changed only what is on screen. That is kept with the draft
    # whose `version` they have, and never replaces another one: by now they may
    # have written more on another device.
    def update_view
      draft = { user_id: current_user.id, topic_id: @topic.id }
      view = params.permit(view: {}).require(:view).to_h
      view = DraftNormalizer.normalize(view, **draft)
      DraftStore.save_view(**draft, version: params[:version].to_s, view: view)
      render json: success_json
    end

    # DELETE /npn-critique-reply/topics/:topic_id/draft
    #
    # With `keys`, for a critique that was posted: only the draft with its
    # words goes, and `kept` tells whether there is another. Without them, the
    # critic discards whatever is there.
    def destroy
      draft = { user_id: current_user.id, topic_id: @topic.id }
      keys = PostAttempt.clean_keys(params[:keys])
      if keys.present?
        DraftStore.delete_posted(**draft, keys: keys, version: params[:version])
      else
        DraftStore.delete(**draft)
      end
      UnfinishedCritiques.changed(current_user)
      render json: { success: true, kept: DraftStore.exists?(**draft) }
    end

    private

    # The draft opens even if this fails, as while the forum is read-only.
    def keep_from_today(draft)
      DraftStore.keep(user_id: current_user.id, topic_id: @topic.id)
      UnfinishedCritiques.changed(current_user, last: DraftStore.kept_from(draft))
    rescue => e
      Discourse.warn_exception(e, message: "[discourse-npn-critique-reply] draft not kept longer")
    end

    def find_post(draft)
      post =
        PostAttempt.find_post(
          user_id: current_user.id,
          keys: PostAttempt.clean_keys(DraftStore.key_of(draft["version"])),
        )
      post unless post && PostAttempt.deleted?(post)
    end

    def find_topic
      @topic = Topic.find_by(id: params[:topic_id].to_i)
      raise Discourse::NotFound unless @topic
    end

    def ensure_drafts_enabled
      return if SiteSetting.npn_critique_reply_server_drafts_enabled
      raise Discourse::NotFound
    end

    def ensure_can_see_topic
      raise Discourse::InvalidAccess unless guardian.can_see?(@topic)
    end

    def ensure_can_reply
      return if guardian.can_create_post_on_topic?(@topic)
      if action_name == "update" &&
           DraftStore.exists?(user_id: current_user.id, topic_id: @topic.id)
        return
      end
      raise Discourse::InvalidAccess
    end
  end
end
