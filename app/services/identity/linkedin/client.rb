# frozen_string_literal: true

require "jwt"

module Identity
  module Linkedin
    class Client
      ISSUER = "https://www.linkedin.com/oauth"
      AUTHORIZATION = "https://www.linkedin.com/oauth/v2/authorization"
      TOKEN = "https://www.linkedin.com/oauth/v2/accessToken"
      KEYS = "https://www.linkedin.com/oauth/openid/jwks"
      CALLBACKS = { "member" => "/login/members/linkedin/callback", "staff" => "/login/linkedin/callback" }.freeze
      Claims = Data.define(:subject, :verified_email, :picture)
      RecognizedToken = /\A[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\z/

      def self.current
        fixture = Rails.application.config.x.linkedin_client
        fixture.is_a?(self) ? fixture : new
      end

      def initialize(transport: Membership::DiscordTransport.new(origin: "https://www.linkedin.com", urls: [ TOKEN, KEYS ]))
        @transport = transport
      end

      def authorization(settings, state:, nonce:, verifier:, email:)
        fields = { response_type: "code", client_id: settings.fetch("client_id"), redirect_uri: settings.fetch("callback"),
          scope: email ? "openid profile email" : "openid profile", state: state, nonce: nonce }
        if verifier
          fields[:code_challenge] = Base64.urlsafe_encode64(Digest::SHA256.digest(verifier), padding: false)
          fields[:code_challenge_method] = "S256"
        end
        "#{AUTHORIZATION}?#{URI.encode_www_form(fields)}"
      end

      def exchange(settings, code:, nonce:, verifier:)
        token, keys = Timeout.timeout(5) do
          form = { grant_type: "authorization_code", code: code, redirect_uri: settings.fetch("callback"),
            client_id: settings.fetch("client_id"), client_secret: settings.fetch("client_secret") }
          form[:code_verifier] = verifier if verifier
          [ @transport.request(TOKEN, form: form), @transport.request(KEYS, public_get: true) ]
        end
        instant = Railpress::SecurityClock.for_application.scheduling_instant
        raise Membership::Unavailable unless instant
        validate(token.fetch("id_token"), keys, client_id: settings.fetch("client_id"), nonce: nonce, now: instant.to_i)
      rescue KeyError, Timeout::Error, Membership::Unavailable
        raise Membership::Unavailable, "LinkedIn sign-in could not be completed.", cause: nil
      end

      def validate(token, jwks, client_id:, nonce:, now:)
        raise Membership::Invalid unless token.is_a?(String) && token.bytesize <= 8192 && RecognizedToken.match?(token)
        data = jwks.fetch("keys")
        raise Membership::Invalid unless data.is_a?(Array) && data.length.between?(1, 16)
        jwks = data.select { |key| key.is_a?(Hash) && key["kty"] == "RSA" &&
          [ nil, "RS256" ].include?(key["alg"]) && [ nil, "sig" ].include?(key["use"]) }
        candidates = jwks.map { |key| key["kid"] }
        raise Membership::Invalid if candidates.empty? || candidates.uniq != candidates ||
          candidates.any? { |id| !id.is_a?(String) || id.bytesize > 128 || id.empty? }
        claims, = JWT.decode(token, nil, true, algorithms: [ "RS256" ], jwks: { keys: jwks },
          verify_iss: true, iss: ISSUER, verify_aud: true, aud: client_id,
          verify_expiration: false, verify_not_before: false, required_claims: %w[exp iat iss aud sub nonce])
        validate_time!(claims, now)
        audience = Array(claims["aud"])
        unless audience == [ client_id ] && [ nil, client_id ].include?(claims["azp"]) &&
            claims["nonce"].is_a?(String) && ActiveSupport::SecurityUtils.secure_compare(claims["nonce"], nonce) &&
            claims["sub"].is_a?(String) && claims["sub"].match?(/\A[A-Za-z0-9_-]{1,128}\z/)
          raise Membership::Invalid
        end
        email = normalized_email(claims)
        picture = claims["picture"] if claims["picture"].is_a?(String) && claims["picture"].bytesize <= 2048
        Claims.new(subject: claims.fetch("sub"), verified_email: email, picture: picture)
      rescue JWT::DecodeError, JWT::JWKError, KeyError, TypeError, OpenSSL::PKey::PKeyError
        raise Membership::Invalid, "LinkedIn identity could not be verified.", cause: nil
      end

      private

      def validate_time!(claims, now)
        issued, expires, not_before = claims.values_at("iat", "exp", "nbf")
        unless issued.is_a?(Integer) && expires.is_a?(Integer) && issued <= now + 60 && expires > now &&
            issued > now - 300 && expires > issued && (not_before.nil? || (not_before.is_a?(Integer) && not_before <= now))
          raise Membership::Invalid
        end
      end

      def normalized_email(claims)
        Membership.email(claims["email"]) if claims["email_verified"] == true && claims["email"]
      rescue Membership::Invalid
        nil
      end
    end
  end
end
