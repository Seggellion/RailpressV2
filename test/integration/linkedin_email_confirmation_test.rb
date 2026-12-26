# frozen_string_literal: true

require "test_helper"

class LinkedinEmailConfirmationTest < ActionDispatch::IntegrationTest
  include IdentityTestSupport
  Linkedin = Identity::Linkedin
  MEMBER = "/login/members/linkedin"
  STAFF = "/login/linkedin"

  class Provider < Membership::Providers
    attr_reader :document, :messages
    attr_accessor :on_delivery

    def initialize(origin)
      @messages = []
      @document = {
        "linkedin" => { "client_id" => "fixture-client", "client_secret" => "fixture-secret", "oidc_product_verified" => true,
          "authentication_profile" => Linkedin::Settings::WEB_EMAIL,
          "callbacks" => Linkedin::Client::CALLBACKS.transform_values { |path| origin + path } },
        "email" => { "verified" => true, "sender" => "mail@example.invalid", "host" => "mail.example.invalid",
          "port" => 587, "username" => "synthetic-transport", "password" => "synthetic-password" }
      }
    end

    def deliver_linkedin_confirmation(**mail)
      messages << mail.except(:delivery)
      on_delivery&.call(mail)
      true
    end
  end

  class Client < Linkedin::Client
    attr_reader :exchanges

    def initialize
      @exchanges = []
    end

    def exchange(settings, code:, nonce:, verifier:)
      raise Membership::Invalid unless Linkedin::Settings.profile(settings) == Linkedin::Settings::WEB_EMAIL && !nonce && !verifier

      exchanges << code
      subject = code.sub(/-[0-9]+\z/, "")
      email = "#{subject}@example.invalid" unless subject == "unverified"
      Claims.new(subject: subject, verified_email: email, picture: nil)
    end
  end

  setup do
    install_site!
    @site = Site.sole
    @site.update!(membership_mode: "linkedin", linkedin_staff_enabled: true, member_registration_enabled: true,
      member_email_required: false)
    @previous_provider = Rails.application.config.x.membership_provider_adapter
    @previous_client = Rails.application.config.x.linkedin_client
    @provider = Provider.new(@site.canonical_origin)
    @client = Client.new
    Rails.application.config.x.membership_provider_adapter = @provider
    Rails.application.config.x.linkedin_client = @client
    host! URI(@site.canonical_origin).host
  end

  teardown do
    Rails.application.config.x.membership_provider_adapter = @previous_provider
    Rails.application.config.x.linkedin_client = @previous_client
    LinkedinOauthAttempt.where(site: @site).delete_all
    LinkedinIdentity.where(site: @site).delete_all
    PlatformState.where(scope_name: Linkedin::PolicyTransition::SCOPE).delete_all
  end

  test "callback waits for same-browser mailbox POST and GET does not consume it" do
    start_state = start_linkedin
    callback(self, state: start_state)
    assert_redirected_to member_linkedin_confirmation_path
    assert_equal "no-referrer", response.headers["Referrer-Policy"]
    assert_equal "no-store", response.headers["Cache-Control"]
    mail = @provider.messages.sole
    assert_equal "alice@example.invalid", mail[:address]
    assert_empty Member.all
    assert_empty MemberSession.all
    assert_empty LinkedinIdentity.all

    get "#{MEMBER}/confirm", params: { verification_token: mail[:token] }
    assert_response :ok
    assert_select "form[action='#{MEMBER}/confirm']", count: 1
    assert_equal "same-origin", response.headers["Referrer-Policy"]
    assert_includes response.headers["Content-Security-Policy"], "script-src 'self'; connect-src 'none'"
    assert_equal "no-store", response.headers["Cache-Control"]
    assert_empty MemberSession.all
    refute response.body.include?(mail[:token])
    assert LinkedinOauthAttempt.sole.confirmation_digest
    assert_not_includes LinkedinOauthAttempt.sole.confirmation_ciphertext, "alice@example.invalid"

    stranger = linkedin_browser
    assert_equal 422, confirm(stranger, mail[:token])
    assert_equal 422, confirm(self, "c" * 64)
    assert_equal 422, confirm(self, mail[:token], origin: "null")
    assert_includes response.body, "The form expired or could not be verified"
    assert_empty MemberSession.all

    assert_equal 303, confirm(self, mail[:token])
    assert_redirected_to members_account_path
    assert_equal "linkedin", MemberSession.sole.authentication_method
    assert_equal "alice@example.invalid", Member.sole.email
    assert_nil LinkedinOauthAttempt.sole.confirmation_ciphertext
    assert_equal 422, confirm(self, mail[:token])
    get "/admin"
    assert_redirected_to login_path
  end

  test "missing wrong cross-browser expired and reused state cannot queue a confirmation" do
    state = start_linkedin
    [ nil, "a" * 64 ].each do |value|
      assert_equal 422, callback(self, state: value)
      state = start_linkedin
    end
    assert_equal 422, callback(linkedin_browser, state: state)
    LinkedinOauthAttempt.find_by!(state_digest: Membership.digest(state)).update_columns(expires_at: 10.minutes.ago)
    assert_equal 422, callback(self, state: state)
    assert_empty @client.exchanges

    state = start_linkedin
    assert_equal 303, callback(self, state: state)
    assert_equal 422, callback(self, state: state)
    state = start_linkedin
    assert_equal 422, callback(self, state: state)
    assert_equal 1, @client.exchanges.size
    assert_equal 1, @provider.messages.size
  end

  test "a substituted code cannot be confirmed from the mailbox owner's independent browser" do
    other = linkedin_browser
    first, second = start_linkedin, start_linkedin(other)
    # The fixture provider returns the subject carried by each independent code.
    assert_equal 303, callback(self, state: first, code: "bob-1")
    assert_equal 303, callback(other, state: second, code: "alice-1")
    mailbox_bob, mailbox_alice = @provider.messages
    assert_equal %w[bob@example.invalid alice@example.invalid], [ mailbox_bob[:address], mailbox_alice[:address] ]

    assert_equal 422, confirm(self, mailbox_alice[:token])
    assert_equal 422, confirm(other, mailbox_bob[:token])
    assert_empty Member.all
    assert_empty MemberSession.all
    assert_empty LinkedinIdentity.all
  end

  test "missing verified email and undelivered proof cannot authorize anyone" do
    assert_equal 422, callback(self, state: start_linkedin, code: "unverified-1")
    assert_includes response.body, "Verify a mailbox on your LinkedIn account"
    assert_empty @provider.messages
    @provider.on_delivery = ->(_mail) { raise Membership::Unavailable }
    assert_equal 503, callback(self, state: start_linkedin)
    assert_includes response.body, "confirmation email could not be sent"
    assert_equal 422, confirm(self, @provider.messages.sole[:token])
    assert_nil LinkedinOauthAttempt.order(:id).last.confirmation_ciphertext
    assert_empty MemberSession.all
  end

  test "early delivery and an expired proof cannot complete an attempt" do
    fixed_browser = "a" * 64
    @provider.on_delivery = lambda do |mail|
      assert_raises(Membership::Invalid) do
        Linkedin::EmailConfirmation.complete!(audience: "member", browser: fixed_browser, token: mail[:token])
      end
      assert_empty MemberSession.all
    end
    service_callback(fixed_browser)
    @provider.on_delivery = nil
    assert_equal 303, callback(self, state: start_linkedin, code: "bob-1")
    attempt = LinkedinOauthAttempt.order(:id).last
    attempt.update_columns(expires_at: 6.minutes.ago)
    assert_equal 422, confirm(self, @provider.messages.last[:token])
    assert_empty MemberSession.all
  end

  test "pending proof expires across policy, transport or profile changes" do
    %w[policy transport profile].each_with_index do |change, i|
      assert_equal 303, callback(self, state: start_linkedin, code: "test-#{i}")
      case change
      when "policy" then @site.increment!(:membership_version)
      when "transport" then @provider.document["email"]["password"] = "changed-transport"
      when "profile" then @provider.document["linkedin"].delete("authentication_profile")
      end
      assert_equal 422, confirm(self, @provider.messages.last[:token])
      assert_empty MemberSession.all
    end
  end

  test "verified email collision does not merge accounts or transfer a link" do
    member = Member.create!(site: @site, public_id: SecureRandom.uuid, email: "alice@example.invalid",
      email_key: Membership.digest("alice@example.invalid"), email_verified_at: Time.current, email_proof: "mailbox")
    assert_equal 303, callback(self, state: start_linkedin)
    assert_equal 422, confirm(self, @provider.messages.sole[:token])
    assert_equal member, Member.sole
    assert_empty LinkedinIdentity.all
    assert_empty MemberSession.all
  end

  test "linking and recovery require both proofs before granting staff authority" do
    sign_in
    state = start_linkedin(self, STAFF, page: "/admin/linkedin-account", purpose: "link", password: IdentityTestSupport::PASSWORD)
    assert_equal 303, callback(self, path: STAFF, state: state, code: "owner-1")
    assert_empty LinkedinIdentity.all
    assert_equal 1, UserSession.count
    assert_equal 303, confirm(self, @provider.messages.last[:token], path: STAFF)
    assert_equal @owner, LinkedinIdentity.sole.user
    assert_redirected_to admin_path

    signing_in = linkedin_browser
    state = start_linkedin(signing_in, STAFF)
    assert_equal 303, callback(signing_in, path: STAFF, state: state, code: "owner-3")
    assert_equal 1, UserSession.count
    assert_equal 303, confirm(signing_in, @provider.messages.last[:token], path: STAFF)
    signing_in.get("/admin")
    assert_equal 200, signing_in.response.status

    proof = Linkedin::PolicyTransition.issue_recovery!(private_state: @state, install_id: @site.install_id, identifier: @owner.username)
    recovery = linkedin_browser
    state = start_linkedin(recovery, STAFF, page: "/login/linkedin/recovery", recovery_code: proof)
    assert_equal 303, callback(recovery, path: STAFF, state: state, code: "owner-2")
    refute Linkedin::PolicyTransition.record(@site).payload.key?("drill")
    assert_equal 422, confirm(self, @provider.messages.last[:token], path: STAFF)
    assert_equal 303, confirm(recovery, @provider.messages.last[:token], path: STAFF)
    assert Linkedin::PolicyTransition.record(@site).payload.key?("drill")
    refute Linkedin::PolicyTransition.committed?(@site)
  end

  test "closed member or demoted staff cannot complete a pending confirmation" do
    assert_equal 303, callback(self, state: start_linkedin)
    assert_equal 303, confirm(self, @provider.messages.last[:token])
    assert_equal 303, callback(self, state: start_linkedin, code: "alice-2")
    Member.sole.update!(status: "closed")
    assert_equal 422, confirm(self, @provider.messages.last[:token])

    admin = create_account("administrator")
    settings = Linkedin::Flow.settings!(@site, "staff")
    LinkedinIdentity.create!(Linkedin::Flow.identity_scope(@site, "staff", settings, "admin").merge(user: admin))
    browser = linkedin_browser
    state = start_linkedin(browser, STAFF)
    assert_equal 303, callback(browser, path: STAFF, state: state, code: "admin-1")
    Identity::ManageUsers.change_role!(actor: @owner, user: admin, role: "editor")
    assert_equal 422, confirm(browser, @provider.messages.last[:token], path: STAFF)
    assert_empty UserSession.all

    state = start_linkedin(browser, STAFF)
    assert_equal 422, callback(browser, path: STAFF, state: state, code: "alice-3")
    assert_empty UserSession.all
  end

  test "competing mailbox completions can only issue one session" do
    fixed_browser = "a" * 64
    service_callback(fixed_browser)
    token = @provider.messages.sole[:token]
    barrier = Queue.new
    attempts = Array.new(2) do
      Thread.new do
        Rails.application.executor.wrap do
          ActiveRecord::Base.connection_pool.with_connection do
            barrier.pop
            Linkedin::EmailConfirmation.complete!(audience: "member", browser: fixed_browser, token: token)
            :accepted
          rescue Membership::Invalid
            :refused
          end
        end
      end
    end
    2.times { barrier << true }
    assert_equal [ :accepted, :refused ], attempts.map(&:value).sort
    assert_equal 1, MemberSession.count
    assert_equal 1, LinkedinIdentity.count
  end

  test "a confirmed browser is remembered for members only and every other browser still confirms" do
    @provider.document["linkedin"]["member_known_browsers"] = true
    join_member
    member = Member.order(:id).last
    assert_equal [ "alice@example.invalid", "linkedin" ], [ member.email, member.email_proof ]
    assert_no_difference -> { @provider.messages.size } do
      callback(self, state: start_linkedin, code: "alice-2")
      assert_redirected_to members_account_path
    end
    # A stolen code in another browser needs the mailbox, also when that
    # browser is known for somebody else.
    thief = linkedin_browser
    callback(thief, state: start_linkedin(thief), code: "mallory-1")
    assert_equal 303, confirm(thief, @provider.messages.last[:token])
    sessions = MemberSession.where(member: member).count
    assert_difference -> { @provider.messages.size }, 1 do
      callback(thief, state: start_linkedin(thief), code: "alice-3")
      thief.assert_redirected_to thief.member_linkedin_confirmation_path
    end
    assert_equal "alice@example.invalid", @provider.messages.last[:address]
    assert_equal sessions, MemberSession.where(member: member).count
    settings = %w[member staff].to_h { |audience| [ audience, Linkedin::Settings.load!(origin: @site.canonical_origin, audience: audience) ] }
    assert settings["member"]["known_browsers"]
    assert_not settings["staff"].key?("known_browsers")
  end

  test "a remembered browser confirms again after revocation, expiry or when the operator turns it off" do
    @provider.document["linkedin"]["member_known_browsers"] = true
    join_member
    member = Member.order(:id).last
    asks = lambda do |code|
      before = @provider.messages.size
      callback(self, state: start_linkedin, code: code)
      @provider.messages.size == before + 1
    end
    assert_not asks.call("alice-2")
    @provider.document["linkedin"].delete("member_known_browsers")
    assert asks.call("alice-3")
    MemberThrottle.delete_all
    @provider.document["linkedin"]["member_known_browsers"] = true
    assert_not asks.call("alice-4")
    Membership.locked { Membership.revoke!(member.reload) }
    assert asks.call("alice-5")
    MemberThrottle.delete_all
    confirm(self, @provider.messages.last[:token])
    assert_not asks.call("alice-6")
    cookies[Linkedin::KnownBrowser::COOKIE] = "forged"
    assert asks.call("alice-7")
  end

  test "remembering needs the option, and browser, replay, collision and closed registration checks remain" do
    join_member
    assert_no_match(/#{Linkedin::KnownBrowser::COOKIE}/, response.headers["Set-Cookie"].to_s)
    @provider.document["linkedin"]["member_known_browsers"] = true
    callback(self, state: start_linkedin, code: "alice-2")
    MemberThrottle.delete_all
    confirm(self, @provider.messages.last[:token])
    header = Array(response.headers["Set-Cookie"]).join("\n").lines.grep(/#{Linkedin::KnownBrowser::COOKIE}/).first
    %w[httponly secure samesite=lax path=/login/members/linkedin expires=].each { |part| assert_includes header.downcase, part }
    state = start_linkedin
    stranger = linkedin_browser
    assert_equal 422, callback(stranger, state: state)
    assert_equal 422, callback(self, state: start_linkedin, code: "alice-2")
    Member.create!(site: @site, public_id: SecureRandom.uuid, email: "bob@example.invalid", email_key: Membership.digest("bob@example.invalid"),
      email_verified_at: Time.current, email_proof: "mailbox")
    @site.update!(membership_mode: "email_linkedin")
    taken = linkedin_browser
    callback(taken, state: start_linkedin(taken), code: "bob-1")
    confirm(taken, @provider.messages.last[:token])
    taken.assert_response :unprocessable_entity
    taken.assert_includes taken.response.body, "Sign in with your email first."
    @site.update!(member_registration_enabled: false)
    closed = linkedin_browser
    assert_equal 503, callback(closed, state: start_linkedin(closed), code: "carol-1")
    assert_equal 303, callback(self, state: start_linkedin, code: "alice-9")
    assert_redirected_to members_account_path
    refused = linkedin_browser
    assert_equal 422, callback(refused, state: start_linkedin(refused), code: "unverified-1")
    refused.assert_includes refused.response.body, "did not provide a verified email"
  end

  test "sign-in page puts LinkedIn first and hides email behind a choice" do
    get members_login_path
    assert_select "form[action='#{MEMBER}'] .linkedin-button[value='Continue with LinkedIn']"
    assert_select "details.sign-in-email", count: 0
    @site.update!(membership_mode: "email_linkedin")
    get members_login_path
    assert_select "details.sign-in-email:not([open]) form[action='#{members_email_path}']"
    assert_operator response.body.index("linkedin-button"), :<, response.body.index("sign-in-email")
    post MEMBER, params: { authenticity_token: csrf_token_for(self, members_login_path) }
    assert_select "a.linkedin-button[data-linkedin-handoff][href^='https://www.linkedin.com/']"
    assert_select "script[src*='linkedin_handoff']"
    assert_includes response.headers["Content-Security-Policy"], "script-src 'self'"
    @site.update!(membership_mode: "email")
    get members_login_path
    assert_select "details", count: 0
    assert_select "h2", text: "Continue with email"
  end

  test "a member who joined with LinkedIn can delete the email address after a fresh sign-in" do
    @provider.document["linkedin"]["member_known_browsers"] = true
    join_member
    member = Member.order(:id).last
    get members_delete_path
    assert_response :success
    MemberSession.where(member: member).update_all(proof_expires_at: 1.minute.ago)
    post members_delete_path, params: { confirmation: "1", authenticity_token: csrf_token_for(self, "/login/members/login") }
    assert_response :unprocessable_entity
    assert member.reload.email
    callback(self, state: start_linkedin, code: "alice-2")
    post members_delete_path, params: { confirmation: "1", authenticity_token: csrf_token_for(self, "/login/members/login") }
    assert_redirected_to members_login_path
    assert_nil member.reload.email
    assert_equal "closed", member.status
    assert_not LinkedinIdentity.exists?(member: member)
    assert_difference -> { Member.count }, 1 do
      callback(self, state: start_linkedin, code: "alice-3")
      assert_redirected_to member_linkedin_confirmation_path
      confirm(self, @provider.messages.last[:token])
    end
  end

  private

  def join_member
    callback(self, state: start_linkedin)
    assert_equal 303, confirm(self, @provider.messages.last[:token])
    assert_redirected_to members_account_path
  end

  def linkedin_browser
    open_session.tap do |browser|
      browser.https!
      browser.host! URI(@site.canonical_origin).host
    end
  end

  def start_linkedin(browser = self, path = MEMBER, page: nil, **params)
    page ||= path == MEMBER ? "/login/members/login" : "/login"
    browser.post(path, params: params.merge(authenticity_token: csrf_token_for(browser, page)))
    assert_equal 200, browser.response.status
    url = Nokogiri::HTML(browser.response.body).at_css("a[href^='https://www.linkedin.com/']")["href"]
    fields = URI.decode_www_form(URI(url).query).to_h
    assert_equal "openid profile email", fields["scope"]
    assert_not fields.key?("nonce")
    assert_not fields.key?("code_challenge")
    fields.fetch("state")
  end

  def callback(browser, path: MEMBER, state:, code: "alice-1")
    browser.get("#{path}/callback", params: { state: state, code: code })
    browser.response.status
  end

  def confirm(browser, token, path: MEMBER, origin: @site.canonical_origin)
    browser.post("#{path}/confirm", params: { verification_token: token, authenticity_token: csrf_token_for(browser, "#{path}/confirm") },
      headers: { "HTTP_ORIGIN" => origin })
    browser.response.status
  end

  def service_callback(browser)
    url = Linkedin::Flow.start!(audience: "member", browser: browser, address: "synthetic-local")
    state = URI.decode_www_form(URI(url).query).to_h.fetch("state")
    Linkedin::Flow.complete!(audience: "member", browser: browser, state: state, code: "alice-1",
      callback: @site.canonical_origin + MEMBER + "/callback")
  end
end
