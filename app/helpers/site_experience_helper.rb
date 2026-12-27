# frozen_string_literal: true

require Rails.root.join("lib/railpress/public_experience")

module SiteExperienceHelper
  def site_credit_footer(theme_footer: nil, product_link: true)
    credits = Railpress::PublicExperience.credits
    return unless credits

    # Only an already guarded theme footer can opt into the two credit slots.
    # Keep the original Core footer for legacy themes and all protected layouts.
    if theme_footer&.include?("data-site-credits")
      fragment = Nokogiri::HTML5.fragment(theme_footer)
      footer = fragment.at_css("footer[data-site-credits]")
      disclosure = footer&.at_css("[data-site-disclosure]")
      attribution = footer&.at_css("[data-site-attribution]")
      if disclosure && attribution
        disclosure.content = credits.independence
        attribution.children.remove
        attribution.add_child(tag.p(credits.host).to_s)
        attribution.add_child(tag.p(link_to(credits.product, credits.product_url)).to_s)
        unless footer.css("a").any? { |link| link["href"] == credits.privacy_path }
          attribution.add_child(tag.p(link_to("Privacy", credits.privacy_path)).to_s)
        end
        return footer.to_html.html_safe
      end
    end
    Railpress::PublicExperience.footer(credits, product_link: product_link)&.html_safe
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
