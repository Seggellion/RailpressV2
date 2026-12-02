# frozen_string_literal: true

module Identity
  module Linkedin
    # This mailbox proof limits what a substituted authorization code can do.
    # It does not make the provider implement nonce or PKCE.
    module EmailConfirmation
      Required = Data.define(:audience)
      MissingVerifiedEmail = Class.new(Membership::Unavailable)
      DeliveryUnavailable = Class.new(Membership::Unavailable)
      module_function

      def request!(attempt:, claims:, recovery_binding:, principal_session:, callback:)
        raise MissingVerifiedEmail unless claims.verified_email

        token = SecureRandom.hex(32)
        origin, delivery = Membership.locked do |site|
          row = LinkedinOauthAttempt.lock.find_by(id: attempt.id, site: site)
          raise Membership::Invalid unless row && row.authentication_profile == Settings::WEB_EMAIL
          settings = Flow.settings!(site, row.audience)
          Flow.verify_consumed_attempt!(site, row, settings, callback)
          authority = Flow.authority!(site, row, settings, claims, principal_session, recovery_binding)
          MemberThrottle.consume!(scope: "linkedin-confirm-address", identity: claims.verified_email, limit: 3, window: 15.minutes)
          MemberThrottle.consume!(scope: "linkedin-confirm-site", identity: site.id, limit: 100, window: 1.hour)
          payload = [ claims.to_h.stringify_keys, recovery_binding, authority.snapshot ]
          row.update!(confirmation_digest: Membership.digest(token),
            confirmation_ciphertext: cipher.encrypt_and_sign(payload, purpose: purpose(site, row)))
          [ site.canonical_origin, settings.fetch("email_delivery") ]
        end

        deliver!(attempt, origin, delivery, claims.verified_email, token)
        Required.new(audience: attempt.audience)
      end

      def deliver!(attempt, origin, delivery, address, token)
        delivered = Membership::Providers.current.deliver_linkedin_confirmation(address: address, token: token,
          origin: origin, audience: attempt.audience, delivery: delivery)
        raise Membership::Unavailable unless delivered == true

        attempt.with_lock do
          raise Membership::Unavailable unless attempt.deadline_valid_locked?
          attempt.update!(confirmation_delivered_at: Time.current)
        end
      rescue StandardError
        # The browser cookie is issued only after delivery. A partial delivery
        # or a failed status write cannot authorize the callback.
        LinkedinOauthAttempt.where(id: attempt.id, confirmation_digest: Membership.digest(token)).update_all(
          confirmation_digest: nil, confirmation_ciphertext: nil, confirmation_delivered_at: nil)
        raise DeliveryUnavailable, cause: nil
      end
      private_class_method :deliver!

      def complete!(audience:, browser:, token:, principal_session: nil, replacing: nil)
        unless Flow::TOKEN_PATTERN.match?(browser.to_s) && token.is_a?(String) && Flow::TOKEN_PATTERN.match?(token)
          raise Membership::Invalid
        end

        Membership.locked do |site|
          row = LinkedinOauthAttempt.lock.find_by(site: site, audience: audience, confirmation_digest: Membership.digest(token))
          unless row && row.authentication_profile == Settings::WEB_EMAIL && row.confirmation_delivered_at &&
              ActiveSupport::SecurityUtils.secure_compare(row.browser_digest, Membership.digest(browser))
            raise Membership::Invalid
          end

          settings = Flow.settings!(site, audience)
          Flow.verify_consumed_attempt!(site, row, settings, settings.fetch("callback"))
          raw, recovery_binding, snapshot = cipher.decrypt_and_verify(row.confirmation_ciphertext, purpose: purpose(site, row))
          claims = Client::Claims.new(**raw.symbolize_keys)
          authority = Flow.authority!(site, row, settings, claims, principal_session, recovery_binding)
          raise Membership::Invalid unless claims.verified_email && snapshot == authority.snapshot

          clear!(row)
          Flow.finish!(site, row, settings, claims, authority, recovery_binding, replacing)
        end
      rescue ActiveRecord::RecordNotUnique, ActiveSupport::MessageEncryptor::InvalidMessage
        raise Membership::Invalid, cause: nil
      end

      def clear!(row)
        row.update!(confirmation_digest: nil, confirmation_ciphertext: nil, confirmation_delivered_at: nil)
      end

      def cipher = Membership::Discord.cipher
      def purpose(site, row) = "linkedin-email:v1:#{site.install_id}:#{row.audience}:#{row.purpose}:#{row.id}"
    end
  end
end
