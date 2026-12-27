# frozen_string_literal: true

# Pages that visitors and Members see in place of the site: account access and
# Module forms. They carry the site's own name and theme, never the product's.
# Core still owns the page body, forms, headers and Content Security Policy.
module MemberSurface
  extend ActiveSupport::Concern

  included { helper_method :member_frame, :surface_site, :surface_title }

  private

  def surface_site = @site
  def member_surface? = true
  def themed_member_surface? = true

  def surface_title(text) = member_surface? ? text : "#{text} · Railpress"

  # Resolved while rendering, so a refusal that never reaches an action body
  # gets the same frame. Emergency errors stay free of theme and database work.
  def member_frame
    return @member_frame if defined?(@member_frame)
    @member_frame = if @core_failure || !surface_site || !themed_member_surface?
      nil
    else
      Themes::Frame.resolve(site: surface_site, actor: current_user,
        authentication_token: session[:authentication_token], credential: session[:theme_preview],
        account_path: theme_account_path)
    end
  end
end
