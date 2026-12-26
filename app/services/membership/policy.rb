module Membership
  module Policy
    METHODS = {
      "disabled" => [], "email" => [ "email" ], "discord" => [ "discord" ], "both" => %w[email discord],
      "linkedin" => [ "linkedin" ], "email_linkedin" => %w[email linkedin],
      "discord_linkedin" => %w[discord linkedin], "all" => %w[email discord linkedin]
    }.transform_values(&:freeze).freeze
    MODES = METHODS.keys.freeze
    module_function
    def enabled_methods(mode) = METHODS.fetch(mode) { raise Invalid }
    def selection(fields)
      mode = fields.fetch("membership_mode", "disabled")
      raise Invalid unless MODES.include?(mode)
      { "membership_mode" => mode, "member_registration_enabled" => fields["member_registration_enabled"].to_s == "1",
        "member_email_required" => fields.fetch("member_email_required", "1").to_s == "1" }
    end
    def validate!(choices, providers: Providers.current, origin:)
      raise Invalid unless MODES.include?(choices.fetch("membership_mode"))
      list = enabled_methods(choices["membership_mode"])
      if choices["member_registration_enabled"]
        raise Unavailable if list.empty? || list.any? { |method| !providers.ready?(method, origin: origin) }
      end
      raise Unavailable if list.include?("linkedin") && !providers.ready?("linkedin", origin: origin)
      choices
    end
    def method_allowed?(site, method)
      enabled_methods(site.membership_mode).include?(method) && Providers.current.ready?(method, origin: site.canonical_origin)
    end
    # Enabled by the Owner and configured by the operator.
    def available_methods(site)
      enabled_methods(site.membership_mode).select { |method| method_allowed?(site, method) }
    end
    def contact_verification_allowed?(site)
      site.membership_mode != "disabled" && Providers.current.ready?("email", origin: site.canonical_origin)
    end
    def configure!(actor:, revision:, fields:)
      raise Identity::Capabilities::Denied unless actor.is_a?(User)
      version = actor.auth_version
      Membership.locked do |site|
        actor.lock!
        raise Identity::Capabilities::Denied unless actor.auth_version == version
        Identity::Capabilities.require!(actor, :manage_identity)
        raise Conflict unless revision.to_s == site.membership_version.to_s
        choices = validate!(selection(fields), origin: site.canonical_origin)
        choices["linkedin_staff_enabled"] = fields["linkedin_staff_enabled"].to_s == "1"
        if choices["linkedin_staff_enabled"] && !Identity::Linkedin::Settings.ready?(origin: site.canonical_origin, audience: "staff")
          raise Unavailable
        end
        if Identity::Linkedin::PolicyTransition.committed?(site) &&
            choices.values_at("membership_mode", "linkedin_staff_enabled") != [ "linkedin", true ]
          raise Conflict
        end
        site.update!(choices.merge("membership_version" => site.membership_version + 1))
        LinkedinOauthAttempt.invalidate_pending!(site)
        Member.where(site: site).order(:id).find_each { |member| Membership.revoke!(member) }
        Activity::Recorder.record!(actor: actor, action: "identity.membership_configured", subject: site)
        site
      end
    end
  end
end
