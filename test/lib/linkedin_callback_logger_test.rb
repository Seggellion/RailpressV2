# frozen_string_literal: true

require "test_helper"

class LinkedinCallbackLoggerTest < ActiveSupport::TestCase
  test "LinkedIn callbacks log their path only and redact all callback parameters" do
    observed = nil
    app = ->(env) { observed = ActionDispatch::Request.new(env); [ 200, {}, [ "OK" ] ] }
    logger = Railpress::LinkedinCallbackLogger.new(app)
    env = Rack::MockRequest.env_for("/login/linkedin/callback?code=synthetic-code&other=synthetic-value")
    logger.call(env).last.close

    message = logger.send(:started_request_message, observed)
    assert_includes message, '"/login/linkedin/callback"'
    assert_not_includes message, "?"
    assert_equal({ "code" => "[FILTERED]", "other" => "[FILTERED]" }, observed.filtered_parameters)
    assert_equal "synthetic-code", observed.params["code"]
  end
end
