# frozen_string_literal: true

module Privacy
  module PublicMeasurement
    Context = Data.define(:category, :version)
    module_function

    def enable(controller, site:, kind:, preview: false)
      settings = Railpress::PublicExperience.measurement
      request = controller.request
      return unless settings && !preview && request.get? && request.format.html? && request.query_string.empty? &&
        request.base_url == site.canonical_origin && Railpress::SecureTransport.secure?(request.env)
      return if controller.session[:authentication_token].present? || controller.session[:member_authentication_token].present? ||
        controller.session[:theme_preview].present? || controller.session[:navigation_preview].present? ||
        request.headers["Turbo-Frame"].present?

      path = request.path
      category = if kind == :job_detail && settings.job_detail
        "job_detail"
      elsif (kind == :home && path == "/") || (kind == :cms_page && path != "/")
        settings.pages[path]
      end
      return unless category

      request.set_header("railpress.privacy_measurement", true)
      response = controller.response
      nonce = SecureRandom.base64(24)
      controller.instance_variable_set(:@measurement, Context.new(category: category, version: settings.version))
      controller.instance_variable_set(:@measurement_nonce, nonce)
      policy = response.get_header("Content-Security-Policy").to_s
      response.set_header("Content-Security-Policy", policy.sub(/script-src[^;]*/, "script-src 'nonce-#{nonce}'") + "; connect-src 'self'")
      response.set_header("Referrer-Policy", "no-referrer")
      response.set_header("Cache-Control", "no-store")
    end
  end
end
