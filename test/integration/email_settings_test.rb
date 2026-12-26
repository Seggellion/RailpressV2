# frozen_string_literal: true

require "test_helper"

class EmailSettingsTest < ActionDispatch::IntegrationTest
  include IdentityTestSupport
  include ActiveJob::TestHelper

  class ModuleMailer < ApplicationMailer
    def notification(address)
      mail(to: address, reply_to: "module@example.test", subject: "Module notification",
        body: admin_settings_url, content_type: "text/plain")
    end
  end

  module TestRelay
    def deliver!(message)
      messages = Thread.current[:core_email_test_messages]
      return super unless messages
      messages << message
      if Thread.current[:core_email_refusal]
        raise EmailDelivery::Smtp::Refused, "The SMTP relay rejected authentication."
      end
      true
    end
  end
  EmailDelivery::Smtp.prepend(TestRelay)

  setup do
    install_site!
    Thread.current[:core_email_test_messages] = []
  end

  teardown do
    Thread.current[:core_email_test_messages] = nil
    Thread.current[:core_email_refusal] = nil
  end

  test "only Owners can open, change and test the settings" do
    get "/admin/settings/email"
    assert_response :see_other
    sign_in(self, create_account("administrator"))
    get "/admin/settings/email"
    assert_response :forbidden
    token = csrf_token_for(self, "/admin")
    patch "/admin/settings/email", params: { authenticity_token: token, email_settings: form }
    assert_response :forbidden
    post "/admin/settings/email/test", params: { authenticity_token: token }
    assert_response :forbidden
    assert_empty Thread.current[:core_email_test_messages]
  end

  test "Owner can load the preset and replace credentials without exposing saved values or accepting stale edits" do
    sign_in
    get "/admin/settings/email?preset=brevo"
    assert_response :success
    assert_select 'input[name="email_settings[host]"][value="smtp-relay.brevo.com"]'
    save_settings
    assert_response :see_other
    follow_redirect!
    assert_includes response.headers.fetch("Cache-Control"), "no-store"
    assert_select "input[type=password][value]", count: 0
    assert_not_includes response.body, form[:smtp_password]
    assert_not_includes response.body, form[:smtp_username]
    path = File.join(@private_root, EmailDelivery::Configuration::FILE)
    assert_equal 0o600, File.stat(path).mode & 0o777
    assert_not_includes File.binread(path), form[:smtp_password]
    save_settings(form.merge(revision: "1", sender_name: "Updated", smtp_username: "", smtp_password: ""))
    assert_response :see_other
    assert_equal form[:smtp_password], EmailDelivery::Configuration.new.settings["password"]
    save_settings(form.merge(revision: "2", smtp_password: "replacement-fixture-password"))
    assert_response :see_other
    assert_equal "replacement-fixture-password", EmailDelivery::Configuration.new.settings["password"]
    save_settings(form.merge(revision: "2"))
    assert_response :unprocessable_entity
    assert_includes response.body, "Email settings changed"
    save_settings(form.merge(revision: "3", host: "different.example.test", smtp_username: "", smtp_password: ""))
    assert_response :unprocessable_entity
    assert_equal "relay.example.test", EmailDelivery::Configuration.new.settings["host"]
  end

  test "Owner test targets the Owner mailbox and reports acceptance without claiming inbox delivery" do
    sign_in
    save_settings
    assert_response :see_other
    test_email
    assert_response :see_other
    follow_redirect!
    assert_includes response.body, "accepted by the SMTP relay"
    delivery = Thread.current[:core_email_test_messages].sole
    assert_equal [ @owner.email ], delivery.to
    assert_equal [ "notifications@example.test" ], delivery.from
    assert_equal [ "help@example.test" ], delivery.reply_to
    test_email
    assert_response :unprocessable_entity
    assert_includes response.body, "requested recently"
  end

  test "SMTP rejection and an invalid operator credential fail closed" do
    sign_in
    save_settings
    assert_response :see_other
    Thread.current[:core_email_refusal] = true
    test_email
    assert_response :unprocessable_entity
    assert_includes response.body, "rejected authentication"
    assert_not_includes response.body, form[:smtp_password]
    old = ENV["RAILPRESS_SMTP_CONFIG"]
    ENV["RAILPRESS_SMTP_CONFIG"] = File.join(@private_root, "missing-operator-config.json")
    get "/admin/settings/email"
    assert_includes response.body, "Email configuration is unavailable"
    save_settings(form.merge(revision: "1"))
    assert_response :unprocessable_entity
    assert_includes response.body, "managed by the host operator"
  ensure
    ENV["RAILPRESS_SMTP_CONFIG"] = old
  end

  test "queued module mail uses saved Core sender at execution and keeps its own reply route and canonical links" do
    sign_in
    save_settings
    assert_response :see_other
    ModuleMailer.notification("recipient@example.test").deliver_later
    save_settings(form.merge(revision: "1", sender: "new-sender@example.test", smtp_username: "", smtp_password: ""))
    assert_response :see_other
    perform_enqueued_jobs
    delivery = Thread.current[:core_email_test_messages].sole
    assert_equal [ "new-sender@example.test" ], delivery.from
    assert_equal [ "module@example.test" ], delivery.reply_to
    assert_includes delivery.body.decoded, "#{Site.first.canonical_origin}/admin/settings"
  end

  test "Owner relay refuses private, loopback, shared carrier and mapped addresses before connecting" do
    transport = EmailDelivery::Smtp.new({})
    %w[127.0.0.1 100.64.0.1 169.254.169.254 192.168.1.1 ::1 ::ffff:127.0.0.1 fc00::1].each do |address|
      assert_raises(EmailDelivery::Smtp::Refused) { transport.send(:public_endpoint, address, 587) }
    end
    assert_equal "8.8.8.8", transport.send(:public_endpoint, "8.8.8.8", 587)
  end

  private

  def form
    { host: "relay.example.test", port: "587", sender: "notifications@example.test", sender_name: "Railpress test",
      reply_to: "help@example.test", smtp_username: "private-smtp-fixture-login", smtp_password: "private-smtp-fixture-password", revision: "0" }
  end

  def save_settings(fields = form)
    token = csrf_token_for(self, "/admin/settings/email")
    patch "/admin/settings/email", params: { authenticity_token: token, email_settings: fields }
  end

  def test_email
    get "/admin/settings/email"
    token = css_select('form[action="/admin/settings/email/test"] input[name=authenticity_token]').first["value"]
    post "/admin/settings/email/test", params: { authenticity_token: token }
  end
end
