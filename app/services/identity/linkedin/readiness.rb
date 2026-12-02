# frozen_string_literal: true

module Identity
  module Linkedin
    module Readiness
      Result = Data.define(:member_configured, :staff_configured, :owner_linked, :unlinked_members, :unlinked_staff)
      module_function

      def call(site)
        member_binding = binding_for(site, "member")
        staff_binding = binding_for(site, "staff")
        member_ids = links(site, "member", member_binding).select(:member_id)
        staff_ids = links(site, "staff", staff_binding).select(:user_id)
        owners = User.where(role: "owner")
        Result.new(member_configured: !member_binding.nil?, staff_configured: !staff_binding.nil?,
          owner_linked: owners.where(id: staff_ids).exists?,
          unlinked_members: Member.where(site: site, status: "active").where.not(id: member_ids).count,
          unlinked_staff: User.where(role: Flow::STAFF_ROLES).where.not(id: staff_ids).count)
      end

      def binding_for(site, audience)
        return if audience == "staff" && !site.linkedin_staff_enabled?
        Flow.client_binding(Settings.load!(origin: site.canonical_origin, audience: audience))
      rescue Membership::Unavailable
        nil
      end

      def confirmation_profiles(site)
        %w[member staff].each_with_object({}) do |audience, active|
          settings = Settings.load!(origin: site.canonical_origin, audience: audience)
          active[audience] = Flow.configuration_digest(settings) if Settings.profile(settings) == Settings::WEB_EMAIL
        rescue Membership::Unavailable
          next
        end.presence
      end

      def links(site, audience, binding)
        binding ? LinkedinIdentity.where(site: site, client_binding: binding, audience: audience) : LinkedinIdentity.none
      end
    end
  end
end
