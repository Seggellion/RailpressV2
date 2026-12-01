# frozen_string_literal: true

require "test_helper"
require_relative "../support/identity_test_support"

class LinkedinSessionsTest < ActionDispatch::IntegrationTest
  include IdentityTestSupport
  Client = Identity::Linkedin::Client

  class FixtureClient < Client
    attr_reader :exchanges

    def initialize
      @exchanges = 0
    end

    def exchange(_settings, code:, nonce:, verifier:)
      raise Membership::Invalid unless nonce.match?(/\A[0-9a-f]{64}\z/) && verifier.nil?
      @exchanges += 1
      Client::Claims.new(subject: code.sub(/-[0-9]+\z/, ""), verified_email: nil, picture: nil)
    end
  end

  setup do
    install_site!
    @site = Site.sole
    @site.update!(membership_mode: "linkedin", linkedin_staff_enabled: true, member_registration_enabled: true,
      member_email_required: false)
    @previous_providers = Rails.application.config.x.membership_provider_adapter
    @previous_client = Rails.application.config.x.linkedin_client
    origin = @site.canonical_origin
    adapter = Membership::Providers.new
    adapter.define_singleton_method(:document) do
      { "linkedin" => { "client_id" => "fixture-client", "client_secret" => "fixture-secret",
        "oidc_product_verified" => true, "callbacks" => Client::CALLBACKS.transform_values { |path| origin + path } } }
    end
    Rails.application.config.x.membership_provider_adapter = adapter
    @client = FixtureClient.new
    Rails.application.config.x.linkedin_client = @client
    host! URI(@site.canonical_origin).host
  end

  teardown do
    Rails.application.config.x.membership_provider_adapter = @previous_providers
    Rails.application.config.x.linkedin_client = @previous_client
    LinkedinOauthAttempt.where(site: @site).delete_all if @site
    LinkedinIdentity.where(site: @site).delete_all if @site
  end

  test "member callback rolls the member session and cannot sign into staff" do
    member_path = "/login/members/linkedin"
    state = advance(self, "/login/members/login", member_path)
    get "#{member_path}/callback", params: { state: state, code: "member-fixture-1" }
    assert_redirected_to members_account_path
    assert_equal 1, Member.count
    assert_nil Member.sole.email
    follow_redirect!
    assert_select "p", text: "LinkedIn connected"
    assert_equal "linkedin", MemberSession.sole.authentication_method
    get "/admin"
    assert_redirected_to login_path
    get "#{member_path}/callback", params: { state: state, code: "member-fixture-1" }
    assert_response :unprocessable_entity
    assert_equal 1, @client.exchanges

    staff_state = advance(self, "/login", "/login/linkedin")
    get "/login/linkedin/callback", params: { state: staff_state, code: "member-fixture-2" }
    assert_response :unprocessable_entity
    assert_empty UserSession.all
  end

  test "only a fresh authorized staff account can link and sign in" do
    sign_in
    path = "/login/linkedin"
    state = advance(self, "/admin/linkedin-account", path, purpose: "link", password: IdentityTestSupport::PASSWORD)
    get "#{path}/callback", params: { state: state, code: "staff-fixture-1" }
    assert_redirected_to admin_path
    assert_equal @owner, LinkedinIdentity.sole.user
    assert_nil LinkedinIdentity.sole.member_id
    delete "/logout", params: { authenticity_token: csrf_token_for(self, "/admin") }
    new_state = advance(self, "/login", path)
    get "#{path}/callback", params: { state: new_state, code: "staff-fixture-2" }
    assert_redirected_to admin_path
    assert_equal @owner, UserSession.sole.user

    outsider = open_session
    outsider.https!
    outsider.host! URI(@site.canonical_origin).host
    sign_in(outsider, create_account("editor"))
    outsider.get("/admin/linkedin-account")
    assert_equal 403, outsider.response.status
  end

  private

  def advance(browser, form_page, path, **params)
    token = csrf_token_for(browser, form_page)
    browser.post(path, params: params.merge(authenticity_token: token))
    assert_equal 200, browser.response.status
    href = Nokogiri::HTML(browser.response.body).at_css("a[href^='https://www.linkedin.com/']")["href"]
    URI.decode_www_form(URI(href).query).to_h.fetch("state")
  end
end
