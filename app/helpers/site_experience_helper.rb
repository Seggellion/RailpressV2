# frozen_string_literal: true

require Rails.root.join("lib/railpress/public_experience")

module SiteExperienceHelper
  def site_credit_footer(product_link: true)
    Railpress::PublicExperience.footer(Railpress::PublicExperience.credits, product_link: product_link)&.html_safe
  end

  def stage_artwork_tag(stage, site:)
    return unless stage && site
    image = Themes::StageArtwork.resolve(site: site, stage: stage, actor: current_user,
      authentication_token: session[:authentication_token], credential: session[:theme_preview])
    if image
      tag.img(src: image.src, width: image.width, height: image.height, alt: "", aria: { hidden: true },
        class: "core-stage-art", decoding: "async")
    end
  end
end
