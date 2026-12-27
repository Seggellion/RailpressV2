# frozen_string_literal: true

require "test_helper"
require_relative "../support/theme_test_support"
require_relative "../support/membership_test_support"

# Pages rendered before a theme switch keep working after it.
class ThemeSwitchContinuityTest < ActionDispatch::IntegrationTest
  include ThemeTestSupport

  def overlay(package, asset)
    Themes::Manager.overlay!(actor: @owner, installation: package, attributes: { logo_id: asset.id, favicon_id: asset.id })
  end

  def browser = ActionDispatch::Integration::Session.new(Rails.application).tap(&:https!)

  def sign_in_member(client)
    previous = Rails.application.config.x.membership_provider_adapter
    providers = Rails.application.config.x.membership_provider_adapter = MembershipTestSupport::SyntheticProviders.new
    Membership::Policy.configure!(actor: @owner, revision: Site.first.membership_version,
      fields: { "membership_mode" => "email", "member_registration_enabled" => "1", "member_email_required" => "1" })
    client.post("/login/members/email", params: { email: "reader@example.invalid", authenticity_token: csrf_token_for(client, "/login/members/login") })
    client.post("/login/members/verify", params: { verification_token: providers.messages.last[:token], authenticity_token: csrf_token_for(client, "/login/members/verify") })
    client.get("/login/members/account")
    assert_equal 200, client.response.status
  ensure
    Rails.application.config.x.membership_provider_adapter = previous
  end

  def logo(record, kind = "logo") = get("/theme-media/#{record.id}/#{kind}")

  test "pictures of every option set that was active stay available and others stay private" do
    asset = upload_media(actor: @owner)
    first = stage
    second = stage("harbor", version: "1.1.0")
    third = stage("dusk")
    shown = [ first, second, third ].map { |package| overlay(package, asset).tap { |record| activate(package, record) } }
    never = overlay(first, asset)
    shown.each do |record|
      %w[logo favicon].each { |kind| logo(record, kind); assert_response :ok, "#{record.id} #{kind}" }
      assert_includes response.headers["Cache-Control"], "no-store"
    end
    logo(never)
    assert_response :not_found
    sign_in
    csrf = csrf_token_for(self, "/admin/themes")
    post "/admin/themes/#{first.id}/preview", params: { overlay_id: never.id, authenticity_token: csrf }
    assert_response :see_other
    pair = Themes::Selection.preview(@owner, request.session[:authentication_token], request.session[:theme_preview])
    assert_equal never.id, pair.overlay.id
    assert pair.preview
    address = "/theme-media/#{never.id}"
    %w[logo favicon].each do |kind|
      # The Owner sees the pictures of the options that this session previews. Nobody else does.
      logo(never, kind)
      assert_response :ok
      logo(shown.first, kind)
      assert_response :ok
    end
    outsiders = { visitor: browser, member: browser, editor: browser, owner_without_preview: browser }
    sign_in_member(outsiders[:member])
    sign_in(outsiders[:editor], create_account("editor", "picture_editor"))
    sign_in(outsiders[:owner_without_preview])
    outsiders.each do |who, client|
      %w[logo favicon].each do |kind|
        client.get("#{address}/#{kind}")
        assert_equal 404, client.response.status, "#{who} #{kind}"
      end
    end
    [ "0", "-1", "999999", "#{shown.first.id}x", "%20#{shown.first.id}" ].each do |id|
      get "/theme-media/#{id}/logo"
      assert_response :not_found, id
    end
    logo(shown.first, "unlisted")
    assert_response :not_found
    ThemePreview.delete_all
    Themes::Manager.remove!(actor: @owner, installation: first)
    logo(shown.first)
    assert_response :ok
  end

  test "a refused or rolled back activation does not publish the pictures" do
    asset = upload_media(actor: @owner)
    package = stage
    record = overlay(package, asset)
    activate(package)
    assert_raises(RuntimeError) do
      Site.transaction do
        activate(package, record)
        raise "fault after activation"
      end
    end
    logo(record)
    assert_response :not_found
  end

  test "one web request keeps one theme while a switch happens in between" do
    first = stage
    second = stage("harbor", version: "1.1.0")
    activate(first)
    site = Site.first
    chosen = -> { Themes::Selection.call(site: site, actor: nil, authentication_token: nil, credential: nil).installation.version }
    assert_equal "1.0.0", chosen.call
    Current.set(theme_choices: {}) do
      assert_equal "1.0.0", chosen.call
      activate(second)
      assert_equal "1.0.0", chosen.call
    end
    assert_equal "1.1.0", chosen.call
    get "/"
    assert_includes response.body, "/theme-assets/harbor/1.1.0/"
    activate(first)
    get "/"
    assert_includes response.body, "/theme-assets/harbor/1.0.0/"
    refute_includes response.body, "/theme-assets/harbor/1.1.0/"
  end

  test "a sign-in page keeps its first theme for later lookups in the same request" do
    previous = Rails.application.config.x.membership_provider_adapter
    Rails.application.config.x.membership_provider_adapter = MembershipTestSupport::SyntheticProviders.new
    Membership::Policy.configure!(actor: @owner, revision: Site.first.membership_version,
      fields: { "membership_mode" => "email", "member_registration_enabled" => "1", "member_email_required" => "1" })
    activate(stage)
    second = stage("harbor", version: "1.1.0")
    original = Themes::Frame.method(:resolve)
    test_case = self
    seen = []
    Themes::Frame.define_singleton_method(:resolve) do |**options|
      original.call(**options).tap do |frame|
        test_case.activate(second)
        # What the page artwork does after the frame.
        later = Themes::Selection.call(**options.slice(:site, :actor, :authentication_token, :credential))
        seen << frame.pair.installation.version << later.installation.version
      end
    end
    get "/login/members/login"
    assert_response :ok
    assert_equal [ "1.0.0", "1.0.0" ], seen
    assert_equal second.id, ThemeState.first.active_installation_id
  ensure
    Themes::Frame.define_singleton_method(:resolve, original) if original
    Rails.application.config.x.membership_provider_adapter = previous
  end
end
