# frozen_string_literal: true

module Themes
  # The selected theme's header, footer and stylesheets around a Core- or
  # Module-owned body. Any package problem falls back to the neutral site frame.
  module Frame
    Result = Data.define(:pair, :navigation, :footer, :stylesheets, :favicon, :appearance) do
      def body_class = "theme-#{pair.installation.theme_key}"
      def palette = pair.overlay.options["palette"]
    end
    module_function

    def resolve(site:, actor: nil, authentication_token: nil, credential: nil, account_path: nil)
      pair = Selection.call(site: site, actor: actor, authentication_token: authentication_token, credential: credential)
      return unless pair && pair.installation.site_id == site.id
      bundle = Storage.load(pair.installation)
      return unless Presentation.capabilities_available?(bundle.manifest, Railpress::Extensions.registry)

      options = pair.overlay.options.deep_dup
      options["account_path"] = account_path if account_path
      media = pair.overlay.media_details
      options["logo_url"] = media_path(pair, "logo") if media["logo"]
      options["logo_alt"] = media.dig("logo", "alt")
      menus = ::Navigation::Renderer.call(site: site, theme_key: pair.installation.theme_key,
        declared: bundle.manifest["menu_locations"] || {})
      context = Context.build(site: site, family: "page", presenter: nil, presenters: [], query: nil, title: "",
        page: 1, more: false, path: "/", options: options, navigation: menus)
      navigation, footer = Railpress::ThemeRenderer.render_frame(bundle, context, preview: pair.preview)
      Result.new(pair: pair, navigation: navigation, footer: footer, stylesheets: stylesheets(bundle, pair),
        favicon: (media_path(pair, "favicon") if media["favicon"]), appearance: Appearance.mode(bundle.manifest, options))
    rescue Railpress::ThemePackage::Invalid, Railpress::ThemeRenderer::Invalid, ActionView::Template::Error,
      ArgumentError, KeyError => error
      Rails.logger.error("Theme frame unavailable: #{error.class.name}; neutral site frame used")
      nil
    end

    def stylesheets(bundle, pair)
      bundle.manifest.fetch("assets").values.filter_map do |asset|
        next unless asset["content_type"] == "text/css"
        Railpress::ThemeRenderer.asset_path(bundle, asset.fetch("file"), preview: pair.preview)
      end
    end

    def media_path(pair, kind) = Rails.application.routes.url_helpers.theme_media_path(pair.overlay.id, kind)
  end
end
