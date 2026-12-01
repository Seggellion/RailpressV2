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
    PlatformState.where(scope_name: Identity::Linkedin::PolicyTransition::SCOPE).delete_all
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

  test "one-time transition requires linked accounts, a fresh Owner, an operator drill, and deliberate confirmation" do
    transition = Identity::Linkedin::PolicyTransition
    path = "/login/linkedin"
    stage = "/admin/accounts/linkedin-transition"
    sign_in
    token = csrf_token_for(self, "/admin/accounts")
    post stage, params: { authenticity_token: token }
    assert_response :unprocessable_entity
    assert_nil transition.record(@site)

    state = advance(self, "/admin/linkedin-account", path, purpose: "link", password: IdentityTestSupport::PASSWORD)
    get "#{path}/callback", params: { state: state, code: "owner-before-1" }
    assert_redirected_to admin_path

    candidate = linkedin_browser
    state = advance(candidate, "/login/members/login", "/login/members/linkedin")
    candidate.get("/login/members/linkedin/callback", params: { state: state, code: "member-ready-1" })
    assert_equal 303, candidate.response.status
    prior_member = Member.sole
    unlinked = Member.create!(site: @site, public_id: SecureRandom.uuid)
    state = advance(candidate, "/login/members/login", "/login/members/linkedin")
    recorded_state = state
    token = csrf_token_for(self, "/admin/accounts")
    post stage, params: { authenticity_token: token }
    assert_response :unprocessable_entity

    proof = transition.issue_recovery!(private_state: @state, install_id: @site.install_id, identifier: @owner.username)
    state = advance(self, "/login/linkedin/recovery", path, recovery_code: proof)
    get "#{path}/callback", params: { state: state, code: "owner-before-2" }
    assert_redirected_to admin_path
    token = csrf_token_for(self, "/admin/accounts")
    post stage, params: { authenticity_token: token }
    assert_response :unprocessable_entity
    unlinked.update!(status: "closed")

    post stage, params: { authenticity_token: token }
    assert_redirected_to admin_accounts_path
    assert_equal "staged", transition.record(@site).payload["phase"]
    assert @site.reload.linkedin_staff_enabled?
    assert UserSession.any?
    patch stage, params: { authenticity_token: token, confirmation: "linkedin" }
    assert_response :unprocessable_entity
    refute transition.committed?(@site)

    unrelated = linkedin_browser
    state = advance(unrelated, "/login", path)
    unrelated.get("#{path}/callback", params: { state: state, code: "owner-before-3" })
    assert_equal 303, unrelated.response.status
    unrelated.patch(stage, params: { authenticity_token: csrf_token_for(unrelated, "/admin/accounts"),
      confirmation: transition::CONFIRMATION })
    assert_equal 422, unrelated.response.status
    before_auth_version = @owner.auth_version

    patch stage, params: { authenticity_token: token, confirmation: transition::CONFIRMATION }
    assert_redirected_to login_path
    assert transition.committed?(@site.reload)
    assert_equal before_auth_version + 1, @owner.reload.auth_version
    assert_empty UserSession.all
    assert_empty MemberSession.all
    assert_equal prior_member.id, LinkedinIdentity.find_by!(audience: "member").member_id
    candidate.get("/login/members/linkedin/callback", params: { state: recorded_state, code: "member-ready-2" })
    assert_equal 422, candidate.response.status
    unrelated.get("/admin")
    assert_equal "/login", URI(unrelated.response.location).path

    token = csrf_token_for(self, "/login")
    assert_select "form[action='/login']", count: 0
    post "/login", params: { authenticity_token: token, identifier: @owner.username, password: IdentityTestSupport::PASSWORD }
    assert_response :forbidden
    get "/password/recovery"
    assert_response :forbidden
    assert_raises(Identity::OperatorRecovery::Refused) do
      Identity::OperatorRecovery.recover!(state: @state, install_id: @site.install_id, identifier: @owner.username,
        password: IdentityTestSupport::PASSWORD, confirmation: IdentityTestSupport::PASSWORD)
    end
    assert_raises(Membership::Conflict) do
      Membership::Policy.configure!(actor: @owner, revision: @site.membership_version, fields: { "membership_mode" => "email" })
    end
    replacement = create_account("owner", "unlinked-owner")
    assert_raises(Identity::ManageUsers::LastOwner) do
      Identity::ManageUsers.change_role!(actor: replacement, user: @owner, role: "administrator")
    end

    proof = transition.issue_recovery!(private_state: @state, install_id: @site.install_id, identifier: @owner.username)
    state = advance(self, "/login/linkedin/recovery", path, recovery_code: proof)
    replay = linkedin_browser
    replay.post(path, params: { authenticity_token: csrf_token_for(replay, "/login/linkedin/recovery"), recovery_code: proof })
    assert_equal 422, replay.response.status
    get "#{path}/callback", params: { state: state, code: "owner-replacement-1" }
    assert_redirected_to admin_path
    assert_equal @owner.id, LinkedinIdentity.find_by!(audience: "staff").user_id
    assert transition.committed?(@site.reload)
    token = csrf_token_for(self, "/admin/accounts")
    assert_select "form[action='/admin/accounts/linkedin-transition']", count: 0
    patch stage, params: { authenticity_token: token, confirmation: transition::CONFIRMATION }
    assert_response :unprocessable_entity

    old_state = advance(replay, "/login", path)
    replay.get("#{path}/callback", params: { state: old_state, code: "owner-before-4" })
    assert_equal 422, replay.response.status
  end

  private

  def linkedin_browser
    browser = open_session
    browser.https!
    browser.host! URI(@site.canonical_origin).host
    browser
  end

  def advance(browser, form_page, path, **params)
    token = csrf_token_for(browser, form_page)
    browser.post(path, params: params.merge(authenticity_token: token))
    assert_equal 200, browser.response.status
    href = Nokogiri::HTML(browser.response.body).at_css("a[href^='https://www.linkedin.com/']")["href"]
    URI.decode_www_form(URI(href).query).to_h.fetch("state")
  end
end
