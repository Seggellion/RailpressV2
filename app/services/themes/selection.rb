module Themes
  module Selection
    Pair = Data.define(:installation, :overlay, :preview)
    module_function
    def preview(actor, authentication_token, credential)
      return unless actor&.owner? && credential
      Site.transaction do
        site = Site.lock.find_by(singleton_key: 1)
        next unless site
        actor.lock!
        state = ThemeState.find_by(site: site)
        record = bound_record(actor, authentication_token, credential, state)
        Pair.new(installation: record.theme_installation, overlay: record.theme_overlay, preview: true) if record
      end
    end
    def bound_record(actor, authentication_token, credential, state)
      return unless state
      return unless actor&.owner? && authentication_token.is_a?(String) && credential.is_a?(Hash)
      token = credential["token"] || credential[:token]
      return unless token.is_a?(String) && token.match?(/\A[0-9a-f]{64}\z/)
      return unless UserSession.resolve(authentication_token)&.user_id == actor.id
      record = ThemePreview.lock.find_by(token_digest: Digest::SHA256.hexdigest(token), actor_id: actor.id,
        session_digest: Digest::SHA256.hexdigest(authentication_token), auth_version: actor.auth_version,
        state_version: state.lock_version, engine_fingerprint: Railpress::Extensions.registry.fingerprint)
      return unless record && record.theme_installation.site_id == state.site_id &&
        record.theme_overlay.theme_installation_id == record.theme_installation_id && record.deadline_valid_locked?
      record
    end
    def active(site)
      state = ThemeState.find_by(site: site)
      return unless state&.active_installation_id
      Pair.new(installation: state.active_installation, overlay: state.active_overlay, preview: false)
    end
    # One web request keeps its first choice, so a theme switch in between
    # cannot mix the frame of one theme with the assets of another.
    def call(site:, actor:, authentication_token:, credential:)
      choices = Current.theme_choices
      return choose(site, actor, authentication_token, credential) unless choices
      choices.fetch([ site.id, actor&.id, authentication_token, credential ]) do |key|
        choices[key] = choose(site, actor, authentication_token, credential)
      end
    end
    def choose(site, actor, authentication_token, credential)
      preview(actor, authentication_token, credential) || active(site)
    end
    # A page that is already open still asks for the pictures of the options it
    # was rendered with. Only options that were really active are public.
    def once_active_overlay(site, id)
      return unless id.to_s.match?(/\A[1-9]\d{0,17}\z/)
      overlay = ThemeOverlay.joins(:theme_installation).find_by(id: id, theme_installations: { site_id: site.id })
      return unless overlay
      state = ThemeState.find_by(site: site)
      return overlay if state && [ state.active_overlay_id, state.previous_overlay_id ].include?(overlay.id)
      return unless overlay.theme_installation.ever_active_at
      overlay if ActivityEvent.where(site: site, action: "theme.activate", outcome: "succeeded",
        subject_type: "ThemeInstallation", subject_id: overlay.theme_installation_id)
        .any? { |event| event.details["revision"] == overlay.number }
    end
  end
end
