# frozen_string_literal: true

module Extensions
  module MemberContinuation
    KEY = :module_member_continuation
    # Long enough to choose a role, wait for a 15-minute email link and return.
    TTL = 30.minutes
    TOKEN = /\A[0-9a-f]{32}\z/
    Experience = Railpress::PublicExperience

    module_function

    def prepare(session, site:, module_id:, intent:, start_path:, return_path:, artwork: {})
      registry = Railpress::Extensions.registry
      return unless admitted?(site, registry, module_id)
      return unless artwork.is_a?(Hash) && (artwork.keys - %w[handoff mailbox recovery]).empty?
      return unless [ intent, *artwork.values ].all? { |value| value.is_a?(String) && Experience::KEY.match?(value) }
      return unless [ start_path, return_path ].all? { |path| registry.ordinary_public_owned?(module_id, Experience.path!(path)) }

      expires = Time.at((Time.current + TTL).to_i).utc
      session[KEY] = { "nonce" => SecureRandom.hex(16), "module" => module_id, "install" => site.install_id,
        "registry" => registry.fingerprint, "intent" => intent, "start" => start_path, "return" => return_path,
        "artwork" => artwork, "expires" => expires.to_i,
        "deadline" => Railpress::SecurityClock.for_application.issue(ttl: TTL, expires_at: expires) }
      session[KEY].fetch("nonce")
    rescue Experience::Invalid
      nil
    end

    # The one-use nonce of a choice made in this browser that has not signed in yet.
    def offer(session, site:)
      current(session, site)&.fetch("nonce", nil)
    end

    def begin_attempt(session, site:, nonce:, browser:)
      row = current(session, site)
      session.delete(KEY)
      if row && nonce.is_a?(String) && TOKEN.match?(nonce) &&
          ActiveSupport::SecurityUtils.secure_compare(row.fetch("nonce"), nonce)
        session[KEY] = row.merge("browser" => Membership.digest(browser))
      end
    end

    def pending(session, site:, browser:)
      row = current(session, site)
      row if row && browser.present? && row["browser"] == Membership.digest(browser)
    end

    def transfer(session, row, member, token)
      return unless row && member.active?
      session[KEY] = row.except("nonce", "browser").merge("member" => member.public_id, "auth" => member.auth_version,
        "binding" => Membership.digest(token))
      row.fetch("return")
    end

    def intent(session, site:, module_id:, member_session:, consume: false)
      row = current(session, site)
      member = member_session&.member
      return unless row && member && row.values_at("module", "member", "auth") == [ module_id, member.public_id, member.auth_version ]
      return unless (token = session[:member_authentication_token]) && row["binding"] == Membership.digest(token)

      session.delete(KEY) if consume
      row.fetch("intent")
    end

    def current(session, site)
      row = session[KEY]
      registry = Railpress::Extensions.registry
      return unless row.is_a?(Hash) && row["install"] == site.install_id && row["registry"] == registry.fingerprint &&
        admitted?(site, registry, row["module"])
      return unless Railpress::SecurityClock.for_application.valid?(row["deadline"],
        expires_at: Time.at(row.fetch("expires")).utc, ttl: TTL)
      row
    end

    def admitted?(site, registry, id)
      site.install_id == registry.site && registry.capability?(id, "member_continuation") &&
        Activation.enabled?(id, registry: registry)
    end
  end
end
