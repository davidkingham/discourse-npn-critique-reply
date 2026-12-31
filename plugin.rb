# frozen_string_literal: true

# name: discourse-npn-critique-reply
# about: Critique-reply helper for Nature Photographers Network. Step 1 exposes submission topic metadata to the frontend.
# version: 0.0.1
# authors: David Kingham
# url: https://github.com/davidkingham/discourse-npn-critique-reply
# license: MIT

enabled_site_setting :npn_critique_reply_enabled

register_asset "stylesheets/common/npn-critique-reply.scss"

# `far-pen-to-square` (Start a Critique topic-footer button) is already in
# core's default SVG_ICONS subset. `crop-simple` (Crop suggestion toolbar
# button) is NOT — register it here so it's included in the icon sprite.
# `route` is used for the Eye path tool button (matches the "guided path"
# product intent — show the order the eye moves through the image).
register_svg_icon "crop-simple"
register_svg_icon "route"
# `draw-polygon` is the Area tool button — the unified marker for any
# region the critic wants to discuss. Reads as "mark a region" for
# both the oval and Draw Area (freeform) sub-modes.
register_svg_icon "draw-polygon"
# `highlighter` was the legacy Attention Pull button; kept registered
# in case any old template path still references it during the
# transition. Safe to drop in a follow-up once we're sure nothing
# external relies on it.
register_svg_icon "highlighter"
# `circle-check` was the legacy Strong Area button; kept registered
# for the same reason as `highlighter`.
register_svg_icon "circle-check"
# `reply-all` is the author's "Respond to critiques" footer button.
register_svg_icon "reply-all"
# `arrow-right` is the Direction Arrow tool button — one-way arrow for
# "this leads my eye toward..." use cases.
register_svg_icon "arrow-right"
# `arrows-left-right` is the Relationship Arrow tool button — two-way
# arrow for "these areas relate / echo / balance" use cases.
register_svg_icon "arrows-left-right"
# Visual Focus Mode toggle icons. `up-right-and-down-left-from-center`
# is the standard "expand" affordance, `down-left-and-up-right-to-center`
# its "compress" counterpart — together they signal enter / exit of
# the Larger Image layout.
register_svg_icon "up-right-and-down-left-from-center"
register_svg_icon "down-left-and-up-right-to-center"
# "Focus on Image" toggle uses a panel-layout icon (two columns) to
# signal the two-pane → image-only layout change.
register_svg_icon "table-columns"
# Rotate / Flip transform tools. The Rotate toolbar button uses
# `rotate-right`; its menu items use `rotate-right`, `rotate-left`,
# and `arrow-rotate-left` (Reset orientation). The Flip toolbar
# button uses `right-left` (swap arrows) so it doesn't collide with
# the Relationship-arrow tool's `arrows-left-right`; its menu uses
# `arrows-left-right` for horizontal flip and `arrows-up-down` for
# vertical. None are in Discourse core's default SVG sprite, so they
# must be registered here for the toolbar icons to render.
register_svg_icon "rotate-right"
register_svg_icon "rotate-left"
register_svg_icon "arrows-up-down"
register_svg_icon "arrow-rotate-left"
register_svg_icon "right-left"
# "Inspect detail" zoom button on the reference image — opens the
# full-resolution PhotoSwipe lightbox so critics can check sharpness.
register_svg_icon "magnifying-glass-plus"
# Voice note recorder (experimental): Record / Stop buttons.
register_svg_icon "microphone"
register_svg_icon "stop"

# Optional FontAwesome Pro LIGHT variants of the visual-notes toolbar
# icons are registered inside after_initialize (below), where the plugin's
# own site settings are guaranteed to be registered — reading a plugin
# setting at the top level here can run before that and blow up boot.

module ::DiscourseNpnCritiqueReply
  PLUGIN_NAME = "discourse-npn-critique-reply"
  SERIALIZED_KEY = :npn_critique_reply
end

require_relative "lib/discourse_npn_critique_reply/engine"

after_initialize do
  # Opt-in FontAwesome Pro LIGHT variants of the visual-notes toolbar icons.
  # Pulled into the sprite only when the site enables the setting AND the
  # discourse-fontawesome-pro plugin is supplying `fal-` symbols — otherwise
  # these names don't exist and would render as missing icons. The client
  # swaps each toolbar `@icon` to its `fal-` name via the same setting (see
  # `iconPrefix` in the modal). Toolbar order: Notes, Crop, Eye Path, Area,
  # Arrow, Relationship, Rotate, Flip.
  if SiteSetting.npn_critique_reply_fontawesome_pro_light_icons
    %w[
      plus
      crop-simple
      route
      draw-polygon
      arrow-right
      arrows-left-right
      rotate-right
      right-left
      rotate-left
      arrow-rotate-left
      arrows-up-down
    ].each { |name| register_svg_icon "fal-#{name}" }
  end

  require_relative "lib/discourse_npn_critique_reply/topic_metadata_reader"
  require_relative "lib/discourse_npn_critique_reply/draft_normalizer"
  require_relative "lib/discourse_npn_critique_reply/draft_store"
  require_relative "lib/discourse_npn_critique_reply/access"
  require_relative "lib/discourse_npn_critique_reply/unfinished_critiques"
  require_relative "lib/discourse_npn_critique_reply/visual_notes_normalizer"
  require_relative "lib/discourse_npn_critique_reply/processing_example_normalizer"
  require_relative "lib/discourse_npn_critique_reply/voice_note_normalizer"
  require_relative "lib/discourse_npn_critique_reply/posted_text"
  require_relative "lib/discourse_npn_critique_reply/post_attempt"
  require_relative "lib/discourse_npn_critique_reply/unanswered_critics"
  require_relative "app/controllers/discourse_npn_critique_reply/critique_replies_controller"
  require_relative "app/controllers/discourse_npn_critique_reply/drafts_controller"

  # Discourse deletes files that nothing uses, after two days by default. It
  # doesn't look into the drafts of the workspace by itself.
  register_upload_in_use { |upload| DiscourseNpnCritiqueReply::DraftStore.uses_upload?(upload) }

  # Structured visual-annotation metadata for posted critique replies.
  # The flattened JPEG stays the visible artifact in the post body;
  # this field preserves the editor's annotation schema so future
  # features (reopen-to-edit, interactive overlays, debug, renderer
  # migration) have something to work with.
  register_post_custom_field_type("npn_visual_notes", :json)

  # Processing-example metadata: the critic downloaded the reference
  # image, did an external processing pass, and re-uploaded one
  # example. Stored separately from npn_visual_notes because it's an
  # uploaded alternate image (not annotation metadata) with a
  # different lifecycle and validation surface. A single reply may
  # carry both — visual notes block + processing example block — and
  # each is cleared independently on edit.
  register_post_custom_field_type("npn_processing_example", :json)

  # Voice-note metadata (experimental): which upload is the critic's
  # recording, plus the pointer timeline captured while they talked, so
  # the post can replay where they were pointing in sync with the
  # audio. The audio itself is a normal upload embedded in the post
  # body; without this field the post still plays, just without the
  # pointer.
  register_post_custom_field_type("npn_voice_note", :json)

  # These topic custom fields are populated by sibling plugins
  # (discourse-npn-submissions, discourse-revised-critique-image), but we
  # register the JSON type here too so this plugin's specs round-trip the
  # values correctly when the siblings aren't loaded. Re-registering an
  # already-known type is a no-op in production.
  register_topic_custom_field_type("npn_revision_images", :json)

  # The post is normally on the page already; only later pages look it up.
  add_to_class(:topic_view_serializer, :npn_photograph_hidden?) do
    return @npn_photograph_hidden if defined?(@npn_photograph_hidden)

    post = object.posts.find(&:is_first_post?) || object.topic.first_post_with_deleted
    @npn_photograph_hidden = DiscourseNpnCritiqueReply::Access.photograph_hidden?(post, scope)
  end

  # Single topic view: expose a compact, normalized critique-reply metadata
  # object built from custom fields written by the discourse-npn-submissions
  # plugin. Returns nil when the topic has no recognised submission fields, so
  # client code can branch on presence cheaply.
  add_to_serializer(
    :topic_view,
    DiscourseNpnCritiqueReply::SERIALIZED_KEY,
    include_condition: -> { SiteSetting.npn_critique_reply_enabled },
  ) do
    DiscourseNpnCritiqueReply::TopicMetadataReader.read(object.topic) unless npn_photograph_hidden?
  end

  # Tells the client to keep the workspace closed. Always there, so that a
  # reload in place takes it back too.
  add_to_serializer(
    :topic_view,
    :npn_critique_reply_photograph_hidden,
    include_condition: -> { SiteSetting.npn_critique_reply_enabled },
  ) { npn_photograph_hidden? }

  # What the group settings allow the current user. The browser can't work it
  # out: Discourse is taking the groups off its current user.
  add_to_serializer(
    :current_user,
    :npn_critique_reply_can_critique,
    include_condition: -> { SiteSetting.npn_critique_reply_enabled },
  ) { DiscourseNpnCritiqueReply::Access.can_critique?(object) }

  add_to_serializer(
    :current_user,
    :npn_critique_reply_can_use_visual_notes,
    include_condition: -> { SiteSetting.npn_critique_reply_enabled },
  ) do
    object.staff? ||
      object.in_any_groups?(SiteSetting.npn_critique_reply_visual_notes_allowed_group_ids_map)
  end

  # For Home and the member's own Drafts page.
  add_to_serializer(
    :current_user,
    :npn_unfinished_critiques,
    include_condition: -> { DiscourseNpnCritiqueReply::UnfinishedCritiques.enabled? },
  ) { DiscourseNpnCritiqueReply::UnfinishedCritiques.for_page(object) }

  # Per-user "is there a saved critique draft for this topic?" flag.
  # The Start a Critique footer button and the OP invitation panel
  # both flip their label to "Resume Critique Draft" when this is
  # true so the user gets a one-glance cue that work is waiting.
  # Anonymous users always see false (drafts are user-scoped).
  add_to_serializer(
    :topic_view,
    :npn_critique_reply_has_draft,
    include_condition: -> do
      SiteSetting.npn_critique_reply_enabled &&
        SiteSetting.npn_critique_reply_server_drafts_enabled &&
        scope&.user.present?
    end,
  ) do
    DiscourseNpnCritiqueReply::DraftStore.exists?(
      user_id: scope.user.id,
      topic_id: object.topic.id,
    )
  end

  # For the topic AUTHOR only: the critics still waiting on a response,
  # as [{ username, name }]. Drives the "Respond to critiques" footer
  # button, which opens one reply pre-filled with an @mention each (see
  # UnansweredCritics for what counts as answered).
  add_to_serializer(
    :topic_view,
    :npn_critique_reply_unanswered_critics,
    include_condition: -> do
      SiteSetting.npn_critique_reply_enabled &&
        SiteSetting.npn_critique_reply_respond_to_critiques && scope&.user.present? &&
        object.topic.user_id == scope.user.id
    end,
  ) { DiscourseNpnCritiqueReply::UnansweredCritics.for(topic: object.topic, user: scope.user) }

  # The critique data below respects the visibility of its post, as Discourse
  # does. Guests get none of it: they have nothing to edit.
  add_to_class(:post_serializer, :npn_critique_visible?) do
    scope&.user.present? && !object.user_deleted && scope.can_see_post?(object)
  end

  # Surface the stored visual-notes payload on the Post JSON so the
  # client can reopen a critique reply for editing, with the words as the
  # post has them now (see PostedText). Restricted to
  # signed-in viewers (anon has no edit affordance) and to posts
  # that actually have the field set (skip emitting `null` for every
  # post in the topic). Each include_condition read triggers a
  # Post#custom_fields lookup — acceptable for the small number of
  # posts visible on a topic page; can be revisited with a proper
  # preload hook if topics with hundreds of critique replies become
  # common.
  add_to_serializer(
    :post,
    :npn_visual_notes,
    include_condition: -> do
      object.custom_fields["npn_visual_notes"].present? && npn_critique_visible?
    end,
  ) { DiscourseNpnCritiqueReply::PostedText.apply(object) }

  # Which text of the post the workspace opened. It comes back with the update,
  # so that an update can't replace a correction made in the meantime.
  add_to_serializer(
    :post,
    :npn_critique_text_digest,
    include_condition: -> do
      (
        object.custom_fields["npn_visual_notes"].present? ||
          object.custom_fields["npn_processing_example"].present? ||
          object.custom_fields["npn_voice_note"].present?
      ) && npn_critique_visible?
    end,
  ) { DiscourseNpnCritiqueReply::PostedText.digest(object.raw) }

  # Surface the stored processing-example payload on the Post JSON so
  # the client can restore the upload preview when reopening a
  # critique reply for editing. Same restrictions as npn_visual_notes:
  # signed-in viewers only, only emitted when present.
  add_to_serializer(
    :post,
    :npn_processing_example,
    include_condition: -> do
      object.custom_fields["npn_processing_example"].present? && npn_critique_visible?
    end,
  ) { object.custom_fields["npn_processing_example"] }

  # Voice-note payload: read by the cooked-post decorator that builds
  # the walkthrough player, and by the workspace when a critique is
  # reopened for editing. Same restrictions as the fields above.
  add_to_serializer(
    :post,
    :npn_voice_note,
    include_condition: -> do
      object.custom_fields["npn_voice_note"].present? && npn_critique_visible?
    end,
  ) { object.custom_fields["npn_voice_note"] }

  # An app that can't play sound, such as Gmail, shows what is inside a player: the bare address of
  # the file, too long for a phone. A few words take its place, in emails and feeds. The player
  # itself stays for the apps that have one.
  on(:reduce_cooked) do |fragment|
    fragment
      .css("audio a[href]")
      .each { |link| link.content = I18n.t("npn_critique_reply.listen_to_recording") }
  end

  # Mount the engine at root — `config/routes.rb` carries the full
  # `/npn-critique-reply/...` prefix, matching the URL the client uses.
  Discourse::Application.routes.append { mount ::DiscourseNpnCritiqueReply::Engine, at: "/" }
end
