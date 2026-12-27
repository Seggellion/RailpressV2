# frozen_string_literal: true

# Shared by reviewed, opted-in engines. Render within the same site lock used
# by Member closure and engine activation, so a revocation has one ordering.
class ExtensionFormsController < ApplicationController
  include MemberSurface
  layout -> { module_admin_request? ? "admin" : "member" }
  before_action :require_module_admin_access
  around_action :with_extension_site
  helper_method :module_stylesheet, :member_access

  private

  attr_reader :extension_site

  def surface_site = @site || extension_site
  def member_surface? = !module_admin_request?
  def themed_member_surface? = @module_styles_opted_in.present?

  # What a visitor can really use right now, so a Module never offers a sign-in
  # method that the site has not enabled and configured.
  def member_access
    @member_access ||= { methods: Membership::Policy.available_methods(extension_site),
      registration_open: extension_site.member_registration_enabled }.freeze
  end

  def prepare_member_continuation(intent:, return_path:, artwork: {})
    return unless request.get? && !module_admin_request? && request.base_url == extension_site.canonical_origin
    Extensions::MemberContinuation.prepare(session, site: extension_site, module_id: request.env["railpress.extension.id"],
      intent: intent, start_path: request.path, return_path: return_path, artwork: artwork)
  end

  def member_continuation_intent(consume: false)
    return if module_admin_request? || (consume && !request.post?)
    Extensions::MemberContinuation.intent(session, site: extension_site, module_id: request.env["railpress.extension.id"],
      member_session: MemberSession.resolve(session[:member_authentication_token]), consume: consume)
  end

  def use_module_stylesheet
    @module_styles_opted_in = true
  end

  def module_stylesheet
    return unless @module_styles_opted_in && request.env["railpress.extension.mount"] == "public" &&
      request.format.html? && request.base_url == extension_site.canonical_origin && secure_transport?

    Themes::Presentation.stylesheet(site: extension_site, module_id: request.env["railpress.extension.id"],
      actor: current_user, authentication_token: session[:authentication_token], credential: session[:theme_preview])
  end

  def module_admin_request?
    request.env["railpress.extension.mount"] == "admin"
  end

  def require_module_admin_access
    return unless module_admin_request?
    authorize!(:admin)
  end

  def core_headers
    super
    set_admin_content_security_policy if module_admin_request?
  end

  def with_extension_site
    Membership.locked do |site|
      id = request.env["railpress.extension.id"]
      unless id && Extensions::Activation.enabled?(id)
        head :not_found
        next
      end
      @extension_site = site
      yield
    end
  end

  def render_module_public(document:, template:, nonempty: true)
    registry = Railpress::Extensions.registry
    id = request.env["railpress.extension.id"]
    valid = document.instance_of?(Seo::ModuleDocument::PublicV1) && registry.site == extension_site.install_id &&
      !module_admin_request? && request.format.html? && (request.get? || request.head?) &&
      request.base_url == extension_site.canonical_origin && document.path == request.path &&
      registry.public_document_path?(id, document.path, detail: document.kind == :job_detail)
    return render_module_unavailable unless valid

    preview = session[:theme_preview].present? || session[:navigation_preview].present?
    canonical = !preview && request.query_string.empty?
    index = Seo::Policy.decision(site: extension_site, family: :home, nonempty: nonempty).indexable?
    at = Extensions::PublicContributions.qualified_at
    return render_module_unavailable unless at
    @site = extension_site
    @seo = Seo::ModuleDocument.new(site: @site, value: document, canonical: canonical, index: index, at: at)
    request.set_header("railpress.extension.public_document", id) if @seo.indexability.indexable?
    Privacy::PublicMeasurement.enable(self, site: @site, kind: @seo.family, preview: preview)
    use_module_stylesheet if registry.capability?(id, "protected_styles")
    @module_frame = member_frame
    render template, layout: "public_content"
  rescue Railpress::PublicExperience::Invalid
    render_module_unavailable
  end

  def render_module_unavailable
    return head :not_found unless request.format.html?
    render "shared/core_error", layout: "member", status: :not_found, locals: { message: "Page not found.", http_status: 404 }
  end

  def set_module_canonical_path(path)
    id = request.env["railpress.extension.id"]
    return unless request.env["railpress.extension.mount"] == "public" && path == request.path &&
      path.match?(%r{\A/[a-z0-9-]+(?:/[a-z0-9-]+)*\z}) && Railpress::Extensions.registry.public_owned?(id, path)
    response.set_header("Link", "<#{extension_site.canonical_origin}#{path}>; rel=\"canonical\"")
  end

  def verified_extension_member
    MemberSession.resolve(session[:member_authentication_token])&.member
  end
end
