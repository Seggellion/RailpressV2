# frozen_string_literal: true

module Admin
  class LinkedinAccountsController < BaseController
    def show
      @site = Site.find_by!(singleton_key: 1)
      unless Identity::Linkedin::Flow::STAFF_ROLES.include?(current_user.role) && @site.linkedin_staff_enabled?
        return render_core_error("LinkedIn staff sign-in is unavailable for this account.", status: :forbidden)
      end
      @ready = Identity::Linkedin::Settings.ready?(origin: @site.canonical_origin, audience: "staff")
      @linked = LinkedinIdentity.exists?(site: @site, audience: "staff", user: current_user)
    end
  end
end
