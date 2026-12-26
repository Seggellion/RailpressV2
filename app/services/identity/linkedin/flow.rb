# frozen_string_literal: true

module Identity
  module Linkedin
    module Flow
      TOKEN_PATTERN = /\A[0-9a-f]{64}\z/
      EmailInUse = Class.new(Membership::Collision)
      STAFF_ROLES = %w[owner administrator].freeze
      Authority = Data.define(:scope, :identity, :principal, :previous_link) do
        def snapshot
          [ identity&.id, identity&.updated_at&.iso8601(6), previous_link&.id, previous_link&.updated_at&.iso8601(6),
            principal&.id, principal&.auth_version, principal.is_a?(User) ? principal.role : principal&.status ]
        end
      end
      module_function

      def start!(audience:, browser:, address:, principal_session: nil, proof: nil, recovery_code: nil, client: Client.current)
        raise Membership::Invalid unless TOKEN_PATTERN.match?(browser.to_s)

        Membership.locked do |site|
          settings = settings!(site, audience)
          MemberThrottle.consume!(scope: "linkedin-oauth-ip", identity: address, limit: 15, window: 15.minutes)
          recovery_binding = if recovery_code
            raise Membership::Invalid unless audience == "staff" && principal_session.nil?
            PolicyTransition.claim_recovery!(site, recovery_code, settings)
          end
          if principal_session
            raise Membership::Invalid if audience == "staff" && PolicyTransition.committed?(site)
            principal = linking_principal!(site, audience, principal_session.id)
            if audience == "staff"
              raise Membership::Invalid unless proof.is_a?(String) && proof.bytesize.between?(1, 72) && principal.authenticate(proof)
            else
              raise Membership::Invalid unless proof == "1"
            end
          end
          attempt_rows = LinkedinOauthAttempt.where(site: site)
          expired = attempt_rows.where(expires_at: ...Time.current).order(:id).limit(50).pluck(:id)
          attempt_rows.where(id: expired).delete_all
          raise Membership::Unavailable if attempt_rows.count >= 2000

          profile = Settings.profile(settings)
          state = SecureRandom.hex(32)
          nonce = SecureRandom.hex(32) if profile == Settings::STRICT
          verifier = SecureRandom.urlsafe_base64(48, false) if settings.fetch("pkce_s256")
          proof = Membership::Discord.cipher.encrypt_and_sign([ nonce, verifier, recovery_binding ], purpose: encryption_scope(site, audience))
          LinkedinOauthAttempt.create!(site: site, audience: audience, purpose: principal_session ? "link" : "signin",
            authentication_profile: profile,
            member_session_id: audience == "member" ? principal_session&.id : nil,
            user_session_id: audience == "staff" ? principal_session&.id : nil,
            state_digest: Membership.digest(state), browser_digest: Membership.digest(browser),
            proof_ciphertext: proof, configuration_digest: configuration_digest(settings),
            policy_version: site.membership_version, expires_at: LinkedinOauthAttempt::LIFETIME.from_now)
          client.authorization(settings, state: state, nonce: nonce, verifier: verifier,
            email: profile == Settings::WEB_EMAIL || (audience == "member" && site.member_email_required))
        end
      end

      def complete!(audience:, browser:, state:, code:, callback:, issuer: nil, denied: false,
        principal_session: nil, replacing: nil, known_browser: nil, client: Client.current)
        unless TOKEN_PATTERN.match?(state.to_s) && TOKEN_PATTERN.match?(browser.to_s) &&
            [ nil, Client::ISSUER ].include?(issuer) &&
            (denied || (code.is_a?(String) && code.bytesize.between?(1, 1024) && !code.match?(/[\x00-\x20\x7f]/)))
          raise Membership::Invalid
        end

        attempt, settings = Membership.locked do |site|
          row = LinkedinOauthAttempt.lock.find_by(site: site, audience: audience, state_digest: Membership.digest(state))
          settings = settings!(site, audience)
          unless row && row.used_at.nil? && callback == settings["callback"] &&
              ActiveSupport::SecurityUtils.secure_compare(row.browser_digest, Membership.digest(browser)) &&
              matching_configuration?(site, row, settings)
            raise Membership::Invalid
          end
          next unless row.deadline_valid_locked?

          digest = Membership.digest(code) unless denied
          replayed = digest && LinkedinOauthAttempt.exists?(code_digest: digest)
          row.update!(used_at: Time.current, code_digest: replayed ? nil : digest)
          [ row, settings ] unless denied || replayed
        end
        raise Membership::Invalid unless attempt

        nonce, verifier, recovery_binding = Membership::Discord.cipher.decrypt_and_verify(attempt.proof_ciphertext,
          purpose: encryption_scope(attempt.site, audience))
        claims = client.exchange(settings, code: code, nonce: nonce, verifier: verifier)

        if attempt.authentication_profile == Settings::WEB_EMAIL
          raise EmailConfirmation::MissingVerifiedEmail unless claims.verified_email
          known = finish_known_browser(attempt, claims, callback, known_browser)
          return known if known

          return EmailConfirmation.request!(attempt: attempt, claims: claims, recovery_binding: recovery_binding,
            principal_session: principal_session, callback: callback)
        end

        Membership.locked do |site|
          current = settings!(site, audience)
          verify_consumed_attempt!(site, attempt, current, callback)
          authority = authority!(site, attempt, current, claims, principal_session, recovery_binding)
          finish!(site, attempt, current, claims, authority, recovery_binding, replacing)
        end
      rescue ActiveRecord::RecordNotUnique, ActiveSupport::MessageEncryptor::InvalidMessage
        raise Membership::Invalid, cause: nil
      end

      # Only an existing Member signing in, in a browser where that same Member
      # already confirmed by email. Joining and linking always confirm.
      def finish_known_browser(attempt, claims, callback, known_browser)
        return unless known_browser && attempt.audience == "member" && attempt.purpose == "signin"

        Membership.locked do |site|
          current = settings!(site, "member")
          next unless current["known_browsers"]
          verify_consumed_attempt!(site, attempt, current, callback)
          authority = authority!(site, attempt, current, claims, nil, nil)
          next unless authority.identity && KnownBrowser.include?(known_browser, authority.principal, authority.identity)
          finish!(site, attempt, current, claims, authority, nil, nil)
        end
      end

      def verify_consumed_attempt!(site, attempt, settings, callback)
        unless attempt.site_id == site.id && attempt.used_at && attempt.code_digest && callback == settings["callback"] &&
            matching_configuration?(site, attempt, settings) && attempt.deadline_valid_locked?
          raise Membership::Invalid
        end
      end

      def authority!(site, attempt, settings, claims, principal_session, recovery_binding)
        audience = attempt.audience
        scope = identity_scope(site, audience, settings, claims.subject)
        identity = LinkedinIdentity.lock.find_by(scope)
        field = audience == "member" ? :member_id : :user_id
        principal = if recovery_binding
          raise Membership::Invalid unless audience == "staff" && attempt.purpose == "signin"
          PolicyTransition.recovery_owner!(site, recovery_binding, settings, identity).last
        elsif attempt.purpose == "link"
          session_id = audience == "member" ? attempt.member_session_id : attempt.user_session_id
          raise Membership::Invalid unless session_id && session_id == principal_session&.id
          linking_principal!(site, audience, session_id).tap do |actor|
            raise Membership::Collision if identity && identity[field] != actor.id
          end
        elsif audience == "staff"
          actor = identity && User.lock.find_by(id: identity.user_id)
          raise Membership::Invalid unless actor && STAFF_ROLES.include?(actor.role)
          actor
        elsif identity
          member = Member.lock.find_by(id: identity.member_id, site: site)
          raise Membership::Invalid unless member&.active?
          member
        else
          raise Membership::Unavailable unless site.member_registration_enabled
        end
        previous = principal && LinkedinIdentity.lock.find_by(site: site, audience: audience, field => principal.id)
        Authority.new(scope: scope, identity: identity, principal: principal, previous_link: previous)
      end

      def finish!(site, attempt, settings, claims, authority, recovery_binding, replacing)
        audience = attempt.audience
        principal = authority.principal
        if recovery_binding
          principal = PolicyTransition.recover!(site, recovery_binding, settings, authority.scope, authority.identity)
        elsif attempt.purpose == "link"
          unless authority.identity
            linked = authority.previous_link || LinkedinIdentity.new(site: site, audience: audience)
            linked.update!(authority.scope.merge((audience == "member" ? :member_id : :user_id) => principal.id))
          end
          Activity::Recorder.record!(actor: principal, action: "security.linkedin_linked", subject: principal) if audience == "staff"
        elsif audience == "member" && !principal
          principal = register_member!(site, claims, authority.scope)
        end

        if audience == "member"
          [ principal, MemberSession.issue!(principal, method: "linkedin"), claims.picture ]
        else
          [ principal, UserSession.issue!(principal, replacing: replacing, method: "linkedin") ]
        end
      end

      def settings!(site, audience)
        enabled = audience == "staff" ? site.linkedin_staff_enabled? : Membership::Policy.enabled_methods(site.membership_mode).include?("linkedin")
        raise Membership::Unavailable unless enabled
        Settings.load!(origin: site.canonical_origin, audience: audience)
      end

      def register_member!(site, claims, scope)
        email = claims.verified_email
        raise Membership::Invalid if site.member_email_required && !email
        raise EmailInUse if email && Member.exists?(site: site, email_key: Membership.digest(email))

        attrs = email ? { email: email, email_key: Membership.digest(email), email_verified_at: Time.current, email_proof: "linkedin" } : {}
        member = Member.create!(site: site, public_id: SecureRandom.uuid, **attrs)
        LinkedinIdentity.create!(scope.merge(member: member))
        member
      end

      def linking_principal!(site, audience, id)
        if audience == "member"
          session = MemberSession.lock.find_by(id: id)
          principal = session && Member.lock.find_by(id: session.member_id, site: site)
          unless principal&.active? && session.auth_version == principal.auth_version && session.fresh_proof? &&
              Membership::Policy.method_allowed?(site, session.authentication_method)
            raise Membership::Invalid
          end
        else
          observed = UserSession.find_by(id: id)
          principal = observed && User.lock.find_by(id: observed.user_id)
          session = principal && UserSession.lock.find_by(id: id, user_id: principal.id)
          unless session && STAFF_ROLES.include?(principal.role) && session.auth_version == principal.auth_version &&
              session.deadline_valid_locked?
            raise Membership::Invalid
          end
        end
        principal
      end

      def matching_configuration?(site, row, settings)
        row.policy_version == site.membership_version && row.authentication_profile == Settings.profile(settings) &&
          row.configuration_digest == configuration_digest(settings)
      end

      def configuration_digest(settings) = Membership::Discord.settings_fingerprint(settings)
      def encryption_scope(site, audience) = "linkedin:#{site.install_id}:#{audience}"

      def client_binding(settings) = Membership.digest([ Client::ISSUER, settings.fetch("client_id") ].to_json)

      def identity_scope(site, audience, settings, subject)
        { site: site, audience: audience,
          client_binding: client_binding(settings),
          subject_digest: Membership.digest(subject) }
      end
    end
  end
end
