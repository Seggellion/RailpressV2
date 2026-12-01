# frozen_string_literal: true

module Identity
  module Linkedin
    module PolicyTransition
      SCOPE = "identity.web_authentication"
      PROOF_LIFETIME = 5.minutes
      RECOVERY_LIFETIME = 10.minutes
      CONFIRMATION = "Activate LinkedIn-only sign-in"
      module_function

      def record(site)
        PlatformState.find_by(scope_name: SCOPE, key_name: site.install_id)
      end

      def committed?(site)
        site && record(site)&.payload&.fetch("phase", nil) == "committed"
      end

      def staff_proof(token, site:)
        expires = PROOF_LIFETIME.from_now
        { "token" => Membership.digest(token), "expires" => expires.to_f,
          "clock" => Railpress::SecurityClock.for_application.issue(ttl: PROOF_LIFETIME, expires_at: expires),
          "email_confirmation_profiles" => Readiness.confirmation_profiles(site) }.compact
      end

      def stage!(actor:, browser_session:, proof:)
        Membership.locked do |site|
          row = record(site) || PlatformState.new(scope_name: SCOPE, key_name: site.install_id, payload: {})
          owner, binding = ready_owner!(site, row, actor, browser_session, proof)
          row.update!(payload: row.payload.merge("phase" => "staged", "staged" => binding.merge(
            "owner" => owner.id, "session" => browser_session.id, "version" => site.membership_version)))
          Activity::Recorder.record!(actor: owner, action: "security.linkedin_transition_staged", subject: site)
        end
      end

      def commit!(actor:, browser_session:, proof:, confirmation:)
        raise Membership::Invalid unless confirmation == CONFIRMATION

        Membership.locked do |site|
          row = record(site)
          owner, binding = ready_owner!(site, row, actor, browser_session, proof)
          expected = binding.merge("owner" => owner.id, "session" => browser_session.id, "version" => site.membership_version)
          raise Membership::Conflict unless row&.payload&.fetch("staged", nil) == expected

          row.update!(payload: { "phase" => "committed", "committed_at" => Time.current.iso8601,
            "owner_id" => owner.id, "member_binding" => binding.fetch("member"), "staff_binding" => binding.fetch("staff") })
          site.update!(membership_mode: "linkedin", linkedin_staff_enabled: true, membership_version: site.membership_version + 1)
          LinkedinOauthAttempt.invalidate_pending!(site)
          MemberOauthAttempt.where(site: site).delete_all
          MemberChallenge.where(site: site).delete_all
          MemberSession.where(member_id: Member.where(site: site).select(:id)).delete_all
          UserSession.delete_all
          PasswordReset.delete_all
          # Advancing Staff authority also makes pre-cutover signed snapshots
          # ineligible under the native recovery authority comparison.
          User.update_all("auth_version = auth_version + 1")
          Activity::Recorder.record!(actor: owner, action: "security.linkedin_transition_committed", subject: site)
        end
      end

      def ready_owner!(site, row, actor, browser_session, proof)
        raise Membership::Conflict if row&.payload&.fetch("phase", nil) == "committed"
        owner = User.lock.find_by(id: actor&.id, role: "owner")
        session = owner && UserSession.lock.find_by(id: browser_session&.id, user: owner, auth_version: owner.auth_version)
        email_profiles = Readiness.confirmation_profiles(site)
        verified = proof.is_a?(Hash) && proof["email_confirmation_profiles"] == email_profiles && proof["expires"].is_a?(Numeric) && session &&
          proof["token"] == session.token_digest && session.deadline_valid_locked? &&
          Railpress::SecurityClock.for_application.valid?(proof["clock"], expires_at: Time.at(proof["expires"]), ttl: PROOF_LIFETIME)
        raise Membership::Invalid unless verified

        member_binding = Readiness.binding_for(site, "member")
        staff_binding = Readiness.binding_for(site, "staff")
        state = Readiness.call(site)
        member_ids = Readiness.links(site, "member", member_binding).select(:member_id)
        staff = Readiness.links(site, "staff", staff_binding)
        binding = { "member" => member_binding, "staff" => staff_binding, "origin" => site.canonical_origin,
          "email_confirmation_profiles" => email_profiles }.compact
        drill = row&.payload&.fetch("drill", nil)
        unless state.member_configured && state.staff_configured && state.unlinked_members.zero? && state.unlinked_staff.zero? &&
            Membership::Policy.enabled_methods(site.membership_mode).include?("linkedin") &&
            Member.where(site: site, status: "active", id: member_ids).exists? && staff.exists?(user_id: owner.id) &&
            drill == binding.merge("owner" => owner.id, "owner_version" => owner.auth_version)
          raise Membership::Unavailable
        end
        [ owner, binding ]
      end
      private_class_method :ready_owner!

      def issue_recovery!(private_state:, install_id:, identifier:)
        raise Membership::Invalid unless private_state.installed? && private_state.install_id == install_id

        Membership.locked do |site|
          raise Membership::Invalid unless site.install_id == install_id
          owner = Authentication.find_user(identifier)
          owner&.lock!
          raise Membership::Invalid unless owner&.owner?

          staff = Readiness.binding_for(site, "staff")
          member = Readiness.binding_for(site, "member")
          raise Membership::Unavailable unless staff && member
          row = record(site) || PlatformState.new(scope_name: SCOPE, key_name: site.install_id, payload: {})
          unless row.payload["phase"] == "committed" || Readiness.links(site, "staff", staff).exists?(user_id: owner.id)
            raise Membership::Invalid
          end

          token = SecureRandom.hex(32)
          expires = RECOVERY_LIFETIME.from_now
          recovery = { "digest" => Membership.digest(token), "expires" => expires.to_f,
            "clock" => Railpress::SecurityClock.for_application.issue(ttl: RECOVERY_LIFETIME, expires_at: expires),
            "owner" => owner.id, "owner_version" => owner.auth_version, "member" => member,
            "staff" => staff, "origin" => site.canonical_origin, "claimed" => false,
            "email_confirmation_profiles" => Readiness.confirmation_profiles(site) }.compact
          row.update!(payload: row.payload.merge("recovery" => recovery))
          Activity::Recorder.record!(actor: nil, action: "security.linkedin_recovery_issued", subject: owner)
          token
        end
      end

      def claim_recovery!(site, token, settings)
        raise Membership::Invalid unless Flow::TOKEN_PATTERN.match?(token.to_s)
        digest = Membership.digest(token)
        row, recovery = current_recovery!(site, digest, settings, claimed: false)
        row.update!(payload: row.payload.merge("recovery" => recovery.merge("claimed" => true)))
        digest
      end

      def recovery_owner!(site, digest, settings, identity)
        row, recovery = current_recovery!(site, digest, settings, claimed: true)
        owner = User.lock.find_by(id: recovery["owner"], role: "owner", auth_version: recovery["owner_version"])
        raise Membership::Invalid unless owner
        raise Membership::Collision if identity && identity.user_id != owner.id
        raise Membership::Invalid unless row.payload["phase"] == "committed" || identity&.user_id == owner.id
        [ row, recovery, owner ]
      end

      def recover!(site, digest, settings, scope, identity)
        row, recovery, owner = recovery_owner!(site, digest, settings, identity)
        payload = row.payload.except("recovery", "staged")
        if row.payload["phase"] == "committed"
          linked = LinkedinIdentity.find_or_initialize_by(site: site, audience: "staff", user: owner)
          linked.update!(scope)
          owner.update!(auth_version: owner.auth_version + 1)
          owner.user_sessions.delete_all
          owner.password_resets.delete_all
        else
          payload["drill"] = recovery.slice("owner", "owner_version", "member", "staff", "origin", "email_confirmation_profiles")
        end
        row.update!(payload: payload)
        Activity::Recorder.record!(actor: owner, action: "security.linkedin_recovery_completed", subject: owner)
        owner
      end

      def current_recovery!(site, digest, settings, claimed:)
        row = record(site)
        grant = row&.payload&.fetch("recovery", nil)
        unless grant && grant["claimed"] == claimed && grant["staff"] == Flow.client_binding(settings) &&
            grant["email_confirmation_profiles"] == Readiness.confirmation_profiles(site) &&
            grant["origin"] == site.canonical_origin && grant["member"] == Readiness.binding_for(site, "member") &&
            ActiveSupport::SecurityUtils.secure_compare(grant.fetch("digest"), digest) &&
            Railpress::SecurityClock.for_application.valid?(grant["clock"], expires_at: Time.at(grant.fetch("expires")), ttl: RECOVERY_LIFETIME)
          raise Membership::Invalid
        end
        [ row, grant ]
      end
      private_class_method :current_recovery!
    end
  end
end
