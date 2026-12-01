# frozen_string_literal: true

# Shared by reviewed, opted-in engines. Render within the same site lock used
# by Member closure and engine activation, so a revocation has one ordering.
class ExtensionFormsController < ApplicationController
  layout -> { module_admin_request? ? "admin" : "core" }
  before_action :require_module_admin_access
  around_action :with_extension_site

  private

  attr_reader :extension_site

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
