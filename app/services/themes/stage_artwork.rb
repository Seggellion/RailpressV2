# frozen_string_literal: true

module Themes
  module StageArtwork
    Image = Data.define(:src, :width, :height)
    module_function

    def resolve(site:, stage:, actor: nil, authentication_token: nil, credential: nil)
      return unless stage.is_a?(String) && Railpress::PublicExperience::KEY.match?(stage)
      pair = Selection.call(site: site, actor: actor, authentication_token: authentication_token, credential: credential)
      return unless pair && pair.installation.site_id == site.id

      bundle = Storage.load(pair.installation)
      file = bundle.manifest.dig("assets", bundle.manifest.dig("stage_art_v1", stage), "file")
      return unless file && Presentation.capabilities_available?(bundle.manifest, Railpress::Extensions.registry)

      info = Railpress::ImageInput.inspect!(bundle.files.fetch(file))
      Image.new(src: Railpress::ThemeRenderer.asset_path(bundle, file, preview: pair.preview),
        width: info.fetch(:width), height: info.fetch(:height))
    rescue Railpress::ThemePackage::Invalid, Railpress::ImageInput::Invalid, ActiveRecord::ActiveRecordError
      nil
    end
  end
end
