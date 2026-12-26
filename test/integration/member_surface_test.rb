# frozen_string_literal: true

require "test_helper"
require_relative "../support/theme_test_support"
require_relative "../support/membership_test_support"

# Visitor-facing account pages belong to the site; staff pages stay product-owned.
class MemberSurfaceTest < ActionDispatch::IntegrationTest
  include ThemeTestSupport

  setup do
    @previous_adapter = Rails.application.config.x.membership_provider_adapter
    @providers = MembershipTestSupport::SyntheticProviders.new
    Rails.application.config.x.membership_provider_adapter = @providers
    Site.first.update!(title: "Harbor Notes")
  end
  teardown { Rails.application.config.x.membership_provider_adapter = @previous_adapter }

  PAGES = %w[/login/members/login /login/members/verify].freeze

  def configure_membership(mode)
    Membership::Policy.configure!(actor: @owner, revision: Site.first.membership_version,
      fields: { "membership_mode" => mode, "member_registration_enabled" => "1", "member_email_required" => "1" })
  end

  def assert_unbranded
    refute_match(/railpress/i, response.body)
    assert_select "body.core.member-surface", count: 1
    assert_select 'link[rel*="icon"]', count: 0
    assert_select "script[src^='http'], link[href^='http'], iframe", count: 0
  end

  test "without a theme the site's own name frames sign-in while staff sign-in is unchanged" do
    configure_membership("email")
    PAGES.each do |path|
      get path
      assert_response :ok
      assert_unbranded
      assert_select "header.core-header a[href='/']", text: Site.first.title
      assert_select "title", text: /#{Regexp.escape(Site.first.title)}\z/
      assert_includes response.headers["Content-Security-Policy"], "form-action 'self'"
      assert_equal "noindex, nofollow", response.headers["X-Robots-Tag"]
    end
    get "/login"
    assert_response :ok
    assert_select "body.member-surface", count: 0
    assert_select "header .brand", text: "Railpress"
  end

  test "the selected theme frames member pages and never staff pages" do
    configure_membership("email")
    activate(stage)
    PAGES.each do |path|
      get path
      assert_response :ok
      assert_select "body.member-surface.theme-harbor", count: 1
      assert_select "link[rel='stylesheet'][href*='/theme-assets/harbor/']", minimum: 1
      assert_select "main#main form[method='post']", minimum: 1
      refute_includes response.body, "Publishing starts with ownership"
      assert_select ".brand-mark", count: 0
    end
    %w[/login /password/recovery].each do |path|
      get path
      assert_select "link[href*='theme-assets']", count: 0
      assert_select "body.member-surface", count: 0
    end
  end

  test "a theme frame may not add form controls to a sign-in page" do
    configure_membership("email")
    activate(stage(mutate: lambda { |manifest, directory|
      Railpress::ThemeFixture.replace(manifest, directory, "templates/footer.html.erb",
        '<footer><form action="/search" method="get"><input name="q"></form></footer>')
    }))
    get "/login/members/login"
    assert_response :ok
    assert_select "body.theme-harbor", count: 0
    assert_select "form[action='/search']", count: 0
    assert_select "form[action='/login/members/email']", count: 1
  end

  test "only methods that are switched on and configured are offered" do
    configure_membership("both")
    @providers.discord_ready = false
    get "/login/members/login"
    assert_select "form[action='/login/members/email']", count: 1
    assert_select "form[action='/login/members/discord']", count: 0
    assert_equal [ "email" ], Membership::Policy.available_methods(Site.first)
    @providers.email_ready = false
    assert_empty Membership::Policy.available_methods(Site.first)
  end

  test "an expired member form is refused without product branding or theme work" do
    configure_membership("email")
    activate(stage)
    post "/login/members/email", params: { email: "reader@example.invalid" }
    assert_response :unprocessable_entity
    assert_unbranded
    assert_select "[role=alert]", text: /form expired/
    assert_select "link[href*='theme-assets']", count: 0
    assert_empty @providers.messages
  end
end
