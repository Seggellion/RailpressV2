# frozen_string_literal: true

require "rails/rack/logger"

module Railpress
  class LinkedinCallbackLogger < Rails::Rack::Logger
    CALLBACKS = %w[/login/members/linkedin/callback /login/linkedin/callback].freeze

    def call(env)
      if CALLBACKS.include?(env["PATH_INFO"])
        env["action_dispatch.parameter_filter"] = [ /\A.*\z/m ]
      end
      super
    end

    private

    def started_request_message(request)
      return super unless CALLBACKS.include?(request.path_info)

      "Started #{request.raw_request_method} \"#{request.path}\" for #{request.remote_ip} at #{Time.now}"
    end
  end
end
