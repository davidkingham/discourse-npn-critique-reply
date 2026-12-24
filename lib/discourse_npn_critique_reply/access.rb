# frozen_string_literal: true

module DiscourseNpnCritiqueReply
  # Who may use the workspace, and on which photograph.
  module Access
    module_function

    def can_critique?(user)
      group_ids = SiteSetting.npn_critique_reply_allowed_group_ids_map
      group_ids.empty? || user.staff? || user.in_any_groups?(group_ids)
    end

    # The workspace follows the visibility of the topic's first post, as
    # Discourse does.
    def photograph_hidden?(first_post, guardian)
      first_post.blank? || first_post.user_deleted || !guardian.can_see_post?(first_post)
    end
  end
end
