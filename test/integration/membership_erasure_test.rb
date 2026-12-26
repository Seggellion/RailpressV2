# frozen_string_literal: true

require "test_helper"
require_relative "../support/membership_test_support"

class MembershipErasureTest < ActionDispatch::IntegrationTest
  include MembershipTestSupport

  MODULE_ID = "neutral-members"
  PATH = "/login/members/delete"
  Registry = Struct.new(:site, :engines, :declared) do
    def capability?(id, feature) = declared && engines.key?(id) && feature == Membership::Erasure::CAPABILITY
  end

  setup { configure_membership("email") }
  teardown do
    restore_registry
    ExtensionInstallation.delete_all
    PlatformState.where("scope_name LIKE ?", "#{Railpress::Extensions::CandidateWithdrawals::PREFIX}%").delete_all
  end

  test "a Member deletes their own address and can register again as someone new" do
    member = sign_in_member
    MemberIdentity.create!(member: member, provider: "discord", subject: "123456789012345678")
    Membership::EmailVerification.request!(browser: "c" * 64, address: member.email, client: "test")
    pending = @providers.messages.last[:token]
    get "/login/members/account"
    assert_select "form[action='#{PATH}'][method='get'] button", text: "Delete my email address"
    get PATH
    assert_response :ok
    assert_select "main strong", text: member.email
    assert_select "form[action='#{PATH}'] input[type='checkbox'][required]", count: 1
    submit
    assert_redirected_to "/login/members/login"
    follow_redirect!
    assert_select "[role='status']", text: /email address was deleted/

    member.reload
    assert_equal [ "closed", nil, nil, nil, nil ], member.attributes.values_at("status", "email", "email_key", "email_verified_at", "email_proof")
    assert_equal [ 0, 0, 0 ], [ MemberSession.count, MemberIdentity.count, MemberChallenge.count ]
    assert_raises(Membership::Invalid) { Membership::EmailVerification.complete!(browser: "c" * 64, token: pending) }
    get "/login/members/account"
    assert_redirected_to "/login/members/login"

    again, = verified_member
    refute_equal member.id, again.id
    assert_equal 1, User.count
  end

  test "nothing is deleted without the ticked box, a fresh sign-in, CSRF proof and a session" do
    member = sign_in_member
    csrf = csrf_token_for(self, PATH)
    post PATH, params: { confirmation: "0", authenticity_token: csrf }
    assert_response :unprocessable_entity
    assert_select "[role='alert']", text: /Nothing was deleted/
    post PATH, params: { confirmation: "1", authenticity_token: "wrong" }
    refute_equal 303, response.status

    MemberSession.update_all(proof_expires_at: 1.minute.ago)
    get PATH
    assert_response :ok
    assert_select "form[action='#{PATH}']", count: 0
    assert_select "a[href='/login/members/login']", text: "Sign in again"
    post PATH, params: { confirmation: "1", authenticity_token: csrf_token_for(self, "/login/members/account") }
    assert_response :unprocessable_entity
    assert_equal [ "active", "reader@example.invalid" ], member.reload.attributes.values_at("status", "email")

    reset!
    https!
    get PATH
    assert_redirected_to "/login/members/login"
  end

  test "every installed Module erases its part, even while switched off, or nothing changes" do
    member = sign_in_member
    calls = []
    engine = Object.new
    engine.define_singleton_method(:railpress_member_erase) { |site:, member:| calls << [ site.id, member.id, member.email ] }
    installed_module
    use_registry({ MODULE_ID => engine })
    get PATH
    assert_response :ok

    failing = Object.new
    failing.define_singleton_method(:railpress_member_erase) do |site:, member:|
      member.update!(email_proof: nil, email: nil, email_key: nil, email_verified_at: nil)
      raise Membership::Unavailable
    end
    use_registry({ MODULE_ID => failing })
    submit
    assert_response :service_unavailable
    assert_equal [ "active", "reader@example.invalid" ], member.reload.attributes.values_at("status", "email")
    assert_equal 1, MemberSession.count

    use_registry({ MODULE_ID => engine })
    submit
    assert_redirected_to "/login/members/login"
    assert_equal [ [ Site.first.id, member.id, "reader@example.invalid" ] ], calls
    assert_nil member.reload.email
  end

  test "the button is not offered when an installed Module cannot erase its part" do
    member = sign_in_member
    installed_module
    use_registry({ MODULE_ID => Object.new }, declared: false)
    get "/login/members/account"
    assert_response :ok
    assert_select "form[action='#{PATH}']", count: 0
    assert_select "form[action='/login/members/close']", count: 1
    get PATH
    assert_redirected_to "/login/members/account"
    session = MemberSession.sole
    assert_raises(Membership::Unavailable) { Membership::Erasure.erase!(session: session, confirmation: true) }
    assert_equal "reader@example.invalid", member.reload.email
  end

  test "an erased Member who returns with an older backup is erased again and nobody else is" do
    erased, = verified_member
    kept, = verified_member("kept@example.invalid")
    engine = Object.new
    engine.define_singleton_method(:railpress_member_erase) { |site:, member:| }
    installed_module
    use_registry({ MODULE_ID => engine })
    scope = Railpress::Extensions::CandidateWithdrawals.scope(Site.first.install_id, MODULE_ID)
    PlatformState.create!(scope_name: scope, key_name: erased.public_id, payload: {})
    PlatformState.create!(scope_name: scope, key_name: SecureRandom.uuid, payload: {})
    MembershipCleanupJob.perform_now
    assert_equal [ "closed", nil ], erased.reload.attributes.values_at("status", "email")
    assert_equal [ "active", "kept@example.invalid" ], kept.reload.attributes.values_at("status", "email")
    version = erased.auth_version
    MembershipCleanupJob.perform_now
    assert_equal version, erased.reload.auth_version
  end

  private

  def sign_in_member
    post "/login/members/email", params: { email: "reader@example.invalid", authenticity_token: csrf_token_for(self, "/login/members/login") }
    post "/login/members/verify", params: { verification_token: @providers.messages.last[:token],
      authenticity_token: csrf_token_for(self, "/login/members/verify") }
    assert_redirected_to "/login/members/account"
    Member.sole
  end

  def submit
    post PATH, params: { confirmation: "1", authenticity_token: csrf_token_for(self, PATH) }
  end

  def installed_module
    ExtensionInstallation.create!(site: Site.first, module_id: MODULE_ID, enabled: false, package_state: "installed",
      version: "1.0.0", package_sha256: "a" * 64, manifest_sha256: "b" * 64, module_schema: 1, job_revision: 1,
      activation_generation: 1, engine_generation: 1, engine_fingerprint: "c" * 64)
  end

  def use_registry(engines, declared: true)
    @original_registry ||= Railpress::Extensions.method(:registry)
    fixture = Registry.new(Site.first.install_id, engines, declared)
    Railpress::Extensions.define_singleton_method(:registry) { fixture }
  end

  def restore_registry
    Railpress::Extensions.define_singleton_method(:registry, @original_registry) if @original_registry
  end
end
