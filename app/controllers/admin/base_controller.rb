module Admin
  class BaseController < ApplicationController
    layout "admin"
    before_action :require_authentication
    before_action :require_admin_access
    private
    def require_admin_access = authorize!(:admin)

    def core_headers
      super
      set_admin_content_security_policy
    end
  end
end
