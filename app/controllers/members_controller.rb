class MembersController < ApplicationController
  include MemberSurface
  layout "member"
  before_action :load_site
  before_action :require_member, only: %i[show change_email disconnect close confirm_erase erase export]
  rescue_from Membership::Invalid, Membership::Collision, ActiveRecord::RecordNotUnique do
    membership_error("Verification could not be accepted. Use a fresh link or sign in to your existing Member account before linking.", :unprocessable_entity)
  end
  rescue_from Membership::Unavailable do
    membership_error("This member verification method is unavailable or registration is closed. Staff sign-in and Owner recovery remain separate.", :service_unavailable)
  end
  rescue_from Membership::RateLimited do
    membership_error("Too many verification requests. Wait before trying again.", :too_many_requests)
  end
  def new
    load_access
  end
  def request_email
    # A Module page offers this form too. Keep the visitor's choice there with
    # this browser's mailbox attempt so confirming the link returns to it.
    browser = session[:member_email_browser] ||= SecureRandom.hex(32)
    Continuation.begin_attempt(session, site: @site, nonce: params[:member_continuation], browser: browser)
    Membership::EmailVerification.request!(browser: browser, address: params[:email], client: client_address)
    redirect_to members_verify_path, notice: "If this address can sign in here, a link is on its way. It works once.", status: :see_other
  end
  def verify
    @continuation = Continuation.pending(session, site: @site, browser: session[:member_email_browser])
    @stage_artwork = @continuation&.dig("artwork", "mailbox")
  end
  def complete_email
    browser = session[:member_email_browser]
    member, token = Membership::EmailVerification.complete!(browser: browser, token: params[:verification_token], member_session: member_session)
    accept_member(member, token, continuation: Continuation.pending(session, site: @site, browser: browser))
  end
  def start_discord
    current = params[:purpose] == "link" ? member_session : nil
    raise Membership::Invalid if params[:purpose] == "link" && !current
    session[:member_oauth_browser] = SecureRandom.hex(32)
    Continuation.begin_attempt(session, site: @site, nonce: (params[:member_continuation] unless current),
      browser: session[:member_oauth_browser])
    target = Membership::Discord.start!(browser: session[:member_oauth_browser], client: client_address,
      member_session: current, confirmation: params[:confirmation] == "1")
    # A form redirect is itself governed by form-action in Chrome. Keep the
    # strict policy and require an ordinary explicit link from a core handoff.
    response.set_header("Referrer-Policy", "no-referrer")
    response.set_header("Content-Security-Policy", "default-src 'self'; style-src 'self'; script-src 'none'; frame-ancestors 'none'; form-action 'self'; base-uri 'none'")
    @discord_authorization_url = target
    destination = URI.parse(target)
    @discord_destination_host = destination.host
    @discord_email_requested = URI.decode_www_form(destination.query.to_s).to_h.fetch("scope", "").split.include?("email")
    @discord_linking = !current.nil?
    render :discord_handoff
  end
  def discord_callback
    raise Membership::Invalid unless request.base_url == @site.canonical_origin && params[:error].nil?
    browser = session.delete(:member_oauth_browser)
    continuation = Continuation.pending(session, site: @site, browser: browser)
    member, token = Membership::Discord.complete!(state: params[:state], code: params[:code], issuer: params[:iss],
      browser: browser, callback: request.base_url + request.path)
    accept_member(member, token, continuation: continuation)
  end
  def show
    @member = member_session.member
    @erasable = Membership::Erasure.available?(@site)
  end
  def change_email
    session.delete(Continuation::KEY)
    Membership::EmailVerification.request!(browser: (session[:member_email_browser] ||= SecureRandom.hex(32)), address: params[:email], client: client_address, member_session: member_session)
    redirect_to members_verify_path, notice: "Confirm the new mailbox in this same signed-in browser. Fresh account proof is required.", status: :see_other
  end
  def disconnect
    member, token = Membership::Discord.disconnect!(session: member_session, confirmation: params[:confirmation] == "1")
    accept_member(member, token)
  end
  def destroy
    if (record = member_session)
      Membership.locked do
        MemberOauthAttempt.where(member_session_id: record.id).delete_all
        record.destroy!
      end
    end
    reset_session
    redirect_to members_login_path, notice: "Your Member session is signed out.", status: :see_other
  end
  def close
    retired_avatars = []
    Membership.locked do
      record = member_session
      record.lock!
      member = record.member
      member.lock!
      raise Membership::Invalid unless params[:confirmation] == "1" && record.auth_version == member.auth_version && record.fresh_proof?
      Membership.revoke!(member)
      member.update!(status: "closed")
      avatars = AccountAvatar.where(member: member)
      retired_avatars = avatars.pluck(:blob_id)
      avatars.delete_all
    end
    ActiveStorage::Blob.where(id: retired_avatars).find_each(&:purge_later)
    reset_session
    redirect_to members_login_path, notice: "Membership closed and sessions revoked. The documented operator retention policy applies; this is not an instant erasure claim.", status: :see_other
  end
  def confirm_erase
    return redirect_to(members_account_path, status: :see_other) unless Membership::Erasure.available?(@site)
    @member = member_session.member
    @fresh = member_session.fresh_proof?
  end
  def erase
    unless params[:confirmation] == "1" && member_session.fresh_proof?
      @member = member_session.member
      @fresh = member_session.fresh_proof?
      @error = "Tick the box to confirm. Nothing was deleted." if @fresh
      return render :confirm_erase, status: :unprocessable_entity
    end
    Membership::Erasure.erase!(session: member_session, confirmation: true)
    Identity::Linkedin::KnownBrowser.forget!(cookies)
    reset_session
    redirect_to members_login_path, notice: "Your email address was deleted and your membership is closed.", status: :see_other
  end
  def export
    member = member_session.member
    render json: { format: "railpress.member.v1", profile: member.attributes.slice("public_id", "email", "email_verified_at", "email_proof", "status", "created_at"),
      identities: member.member_identities.map { |identity| identity.attributes.slice("provider", "subject") } }
  end
  private

  Continuation = Extensions::MemberContinuation

  def core_headers
    super
    # Same-origin form submissions must send their origin for Rails CSRF verification.
    response.set_header("Referrer-Policy", "no-referrer") if %w[discord_callback export].include?(action_name)
    response.set_header("Content-Security-Policy", "default-src 'self'; style-src 'self'; script-src 'self'; connect-src 'none'; frame-ancestors 'none'; form-action 'self'; base-uri 'none'")
  end
  def load_site
    return if performed?
    @site = Site.find_by!(singleton_key: 1)
  end
  def member_session
    return @member_session if defined?(@member_session)
    @member_session = MemberSession.resolve(session[:member_authentication_token])
  end
  def require_member
    redirect_to members_login_path, status: :see_other unless member_session
  end
  def accept_member(member, token, continuation: nil)
    reset_session
    session[:member_authentication_token] = token
    @member_session = nil
    destination = Continuation.transfer(session, continuation, member, token)
    redirect_to destination || members_account_path, notice: "You are signed in.", status: :see_other
  end
  def membership_error(message, status)
    @error = message
    load_access
    render :new, status: status
  end
  def load_access
    @methods = @site ? Membership::Policy.available_methods(@site) : []
    @signed_in = member_session.present?
    @member_continuation = Continuation.offer(session, site: @site) if @site
  end
end
