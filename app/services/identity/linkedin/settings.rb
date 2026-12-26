# frozen_string_literal: true

module Identity
  module Linkedin
    module Settings
      STRICT = "strict_oidc"
      WEB_EMAIL = "confidential_web_email"
      module_function

      def load!(origin:, audience:, document: Membership::Providers.current.document)
        expected = Client::CALLBACKS.fetch(audience)
        entry = document["linkedin"]
        client_id = entry["client_id"] if entry.is_a?(Hash)
        unless client_id.is_a?(String) && client_id.match?(/\A[A-Za-z0-9_-]{4,128}\z/) &&
            entry["client_secret"].is_a?(String) && entry["client_secret"].bytesize.between?(8, 4096) &&
            !entry["client_secret"].match?(/[\x00-\x20\x7f]/) && entry["oidc_product_verified"] == true &&
            entry["callbacks"].is_a?(Hash)
          raise Membership::Unavailable
        end
        callback = Seo::SiteOrigin.new(origin).to_s + expected
        raise Membership::Unavailable unless entry["callbacks"][audience] == callback
        profile = entry.fetch("authentication_profile", STRICT)
        raise Membership::Unavailable unless [ STRICT, WEB_EMAIL ].include?(profile)

        settings = { "client_id" => client_id, "client_secret" => entry.fetch("client_secret"),
          "callback" => callback, "pkce_s256" => entry["pkce_s256_verified"] == true }
        if profile == WEB_EMAIL
          raise Membership::Unavailable if settings["pkce_s256"]
          settings.merge!("authentication_profile" => WEB_EMAIL,
            "email_delivery" => Membership::Providers.current.email_settings(document: document))
          # Off unless the operator turns it on. Staff always confirm by email.
          settings["known_browsers"] = true if audience == "member" && entry["member_known_browsers"] == true
        end
        settings
      rescue KeyError, Seo::SiteOrigin::Invalid
        raise Membership::Unavailable, cause: nil
      end

      def profile(settings) = settings.fetch("authentication_profile", STRICT)

      def avatar_import_allowed?
        Membership::Providers.current.document.dig("linkedin", "avatar_import_allowed") == true
      rescue Membership::Unavailable, TypeError
        false
      end

      def ready?(origin:, audience:, document: Membership::Providers.current.document)
        load!(origin: origin, audience: audience, document: document)
        true
      rescue Membership::Unavailable
        false
      end
    end
  end
end
