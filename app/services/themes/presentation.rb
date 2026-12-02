# frozen_string_literal: true

module Themes
  module Presentation
    module_function

    def require_capabilities!(manifest, registry: Railpress::Extensions.registry)
      unless capabilities_available?(manifest, registry)
        raise Manager::Protected, "required_extension_unavailable"
      end
    end

    def capabilities_available?(manifest, registry)
      manifest.fetch("requires", {}).all? do |capability, range|
        module_id = capability.split(".").first
        entry = registry.entries[module_id]
        entry && entry.manifest.data.fetch("provides").include?(capability) &&
          Railpress::ThemePackage.version_allowed?(range, entry.version) &&
          ::Extensions::Activation.enabled?(module_id, registry: registry)
      end
    end

    def stylesheet(site:, module_id:, actor: nil, authentication_token: nil, credential: nil)
      registry = Railpress::Extensions.registry
      return unless registry.site == site.install_id && registry.capability?(module_id, "protected_styles") &&
        ::Extensions::Activation.enabled?(module_id, registry: registry)

      pair = Selection.call(site: site, actor: actor, authentication_token: authentication_token, credential: credential)
      return unless pair && pair.installation.site_id == site.id

      bundle = Storage.load(pair.installation)
      name = bundle.manifest.dig("module_styles_v1", module_id)
      return unless name && capabilities_available?(bundle.manifest, registry)

      file = bundle.manifest.fetch("assets").fetch(name).fetch("file")
      Railpress::ThemeRenderer.asset_path(bundle, file, preview: pair.preview)
    rescue Railpress::ThemePackage::Invalid, ActiveRecord::ActiveRecordError
      nil
    end

    # Module controllers call after access checks and supply only authorized display data.
    # A missing or unavailable slot lets the module render its neutral view.
    def render(site:, module_id:, name:, payload:, actor: nil, authentication_token: nil, credential: nil,
      registry: Railpress::Extensions.registry)
      return unless registry.site == site.install_id && ::Extensions::Activation.enabled?(module_id, registry: registry)
      entry = registry.entries.fetch(module_id)
      return unless entry.manifest.data.fetch("slots").include?("#{module_id}.#{name}")
      pair = Selection.call(site: site, actor: actor, authentication_token: authentication_token, credential: credential)
      return unless pair && pair.installation.site_id == site.id
      bundle = Storage.load(pair.installation)
      return unless bundle.manifest.fetch("slots", {}).key?(name) && capabilities_available?(bundle.manifest, registry)
      renderer = Railpress::ThemeRenderer
      if name == "public_profile" && payload.is_a?(renderer::PublicProfileV2) &&
          bundle.manifest.fetch("extension_presentation_api", 1) == 1
        payload = renderer::PublicProfileV1.new(**payload.to_h.slice(:title, :summary, :url))
      end
      presenter = renderer.presentation_data(name, payload, module_id: module_id, public_roots: entry.manifest.public_roots)
      Railpress::ThemeRenderer.render_slot(bundle, name, presenter, preview: pair.preview)
    rescue Railpress::ThemePackage::Invalid, Railpress::ThemeRenderer::Invalid, ActionView::Template::Error
      nil
    end
  end
end
