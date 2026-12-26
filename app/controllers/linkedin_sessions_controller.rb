# frozen_string_literal: true

class LinkedinSessionsController < ApplicationController
  include MemberSurface
  layout -> { member_surface? ? "member" : "core" }
  before_action -> { response.set_header("Referrer-Policy", "no-referrer") }, only: %i[create show]
  before_action :load_attested_origin

  rescue_from Membership::Invalid, Membership::Collision do
    reject_linkedin("LinkedIn identity could not be accepted. Start again. If you already have an account, sign in to it before linking.", :unprocessable_entity)
  end
  rescue_from Identity::Linkedin::Flow::EmailInUse do
    message = if Membership::Policy.method_allowed?(@site, "email")
      "You already have an account with this email address. Sign in with your email first. Then you can connect LinkedIn on your account page."
    else
      "An account with this email address already exists, so LinkedIn could not create a new one."
    end
    reject_linkedin(message, :unprocessable_entity)
  end
  rescue_from Membership::Unavailable do
    reject_linkedin("LinkedIn sign-in is unavailable or registration is closed.", :service_unavailable)
  end
  rescue_from Membership::RateLimited do
    reject_linkedin("Too many requests. Wait before trying again.", :too_many_requests)
  end

  rescue_from Identity::Linkedin::EmailConfirmation::MissingVerifiedEmail do
    reject_linkedin("LinkedIn did not provide a verified email address. Verify a mailbox on your LinkedIn account, then start again.", :unprocessable_entity)
  end

  rescue_from Identity::Linkedin::EmailConfirmation::DeliveryUnavailable do
    reject_linkedin("The confirmation email could not be sent in time. Start LinkedIn sign-in again to request a new email.", :service_unavailable)
  end

  def recovery
    raise Membership::Unavailable unless Identity::Linkedin::Settings.ready?(origin: @site.canonical_origin, audience: "staff")
  end

  def create
    linking = params[:purpose] == "link"
    principal_session = current_principal_session if linking
    raise Membership::Invalid if linking && !principal_session
    browser = SecureRandom.hex(32)
    @linkedin_authorization_url = Identity::Linkedin::Flow.start!(audience: audience, browser: browser,
      address: client_address, principal_session: principal_session,
      proof: audience == "member" ? params[:confirmation] : params[:password], recovery_code: params[:recovery_code])
    if audience == "member"
      retire_member_attempt(session[confirmation_key] || session[browser_key]) if session[Continuation::KEY]
      Continuation.begin_attempt(session, site: @site, nonce: linking ? nil : params[:member_continuation], browser: browser)
      member_stage(Continuation.pending(session, site: @site, browser: browser), "handoff")
    end
    session.delete(confirmation_key)
    session[browser_key] = browser
    if audience == "member"
      response.set_header("Content-Security-Policy",
        "default-src 'self'; style-src 'self'; script-src 'self'; connect-src 'none'; frame-ancestors 'none'; form-action 'self'; base-uri 'none'")
    end
    render :handoff
  end

  def show
    browser = session.delete(browser_key)
    @continuation = member_pending(browser)
    result = Identity::Linkedin::Flow.complete!(audience: audience, browser: browser,
      state: params[:state], code: params[:code], issuer: params[:iss], denied: params.key?(:error),
      callback: request.base_url + request.path, principal_session: current_principal_session,
      replacing: session[:authentication_token],
      known_browser: (Identity::Linkedin::KnownBrowser.read(cookies) if audience == "member"))
    if result.is_a?(Identity::Linkedin::EmailConfirmation::Required)
      session[confirmation_key] = browser
      redirect_to confirmation_path, status: :see_other
    else
      finish_sign_in(result)
    end
  end

  def confirmation
    response.set_header("Content-Security-Policy",
      "default-src 'self'; style-src 'self'; script-src 'self'; connect-src 'none'; frame-ancestors 'none'; form-action 'self'; base-uri 'none'")
    @confirmation_path = confirmation_path
    @confirmation_pending = session[confirmation_key].present?
    @known_browsers = audience == "member" && @confirmation_pending &&
      Identity::Linkedin::Settings.load!(origin: @site.canonical_origin, audience: "member")["known_browsers"]
    @continuation = member_pending(session[confirmation_key])
    member_stage(@continuation, "mailbox")
  end

  def confirm
    @continuation = member_pending(session[confirmation_key])
    result = Identity::Linkedin::EmailConfirmation.complete!(audience: audience, browser: session[confirmation_key],
      token: params[:verification_token], principal_session: current_principal_session, replacing: session[:authentication_token])
    if audience == "member" && Identity::Linkedin::Settings.load!(origin: @site.canonical_origin, audience: "member")["known_browsers"]
      Identity::Linkedin::KnownBrowser.remember!(cookies, result.first)
    end
    finish_sign_in(result)
  end

  def cancel
    browser = session[confirmation_key] || session[browser_key]
    continuation = member_pending(browser)
    retire_member_attempt(browser)
    session.delete(confirmation_key)
    session.delete(browser_key)
    session.delete(Continuation::KEY)
    redirect_to continuation&.fetch("start") || members_login_path, status: :see_other
  end

  private

  Continuation = Extensions::MemberContinuation

  def member_surface? = audience == "member"

  def retire_member_attempt(browser)
    return unless Identity::Linkedin::Flow::TOKEN_PATTERN.match?(browser.to_s)
    Membership.locked do |site|
      LinkedinOauthAttempt.where(site: site, audience: "member", browser_digest: Membership.digest(browser)).update_all(
        deadline_expired_at: Time.current, confirmation_digest: nil, confirmation_ciphertext: nil, confirmation_delivered_at: nil)
    end
  end

  def member_pending(browser)
    Continuation.pending(session, site: @site, browser: browser) if audience == "member"
  end

  def member_stage(row, step)
    @stage_artwork = row&.dig("artwork", step)
  end

  def finish_sign_in(result)
    principal, token, picture = result
    if audience == "member"
      reset_session
      session[:member_authentication_token] = token
      if Identity::Linkedin::Settings.avatar_import_allowed?
        AccountAvatars::Linkedin.refresh(principal, picture)
      end
      destination = Continuation.transfer(session, @continuation, principal, token)
      redirect_to destination || members_account_path, status: :see_other, notice: "You are signed in."
    else
      handoff = if principal.owner? && (intent = session[:module_catalog_intent])
        Extensions::CatalogHandoff.sign_in_return(intent, site: @site, base_url: request.base_url)
      end
      reset_session
      session[:authentication_token] = token
      session[:linkedin_staff_proof] = Identity::Linkedin::PolicyTransition.staff_proof(token, site: @site)
      redirect_to(handoff ? admin_module_catalog_path(handoff) : admin_path, status: :see_other,
        notice: "LinkedIn staff sign-in accepted.")
    end
  end

  def confirmation_path = Identity::Linkedin::Client::CONFIRMATIONS.fetch(audience)
  def confirmation_key = "linkedin_#{audience}_email_browser"
  def audience = request.path_parameters.fetch(:audience)
  def browser_key = "linkedin_#{audience}_browser"

  def current_principal_session
    if audience == "member"
      MemberSession.resolve(session[:member_authentication_token])
    else
      current_user
      Current.user_session
    end
  end

  def load_attested_origin
    @site = Site.find_by!(singleton_key: 1)
    raise Membership::Invalid unless request.base_url == @site.canonical_origin
  end

  def reject_linkedin(message, status)
    @message = message
    if audience == "member"
      @continuation ||= member_pending(session[confirmation_key] || session[browser_key])
      @return_path = @continuation&.fetch("start") || members_login_path
      member_stage(@continuation, "recovery")
    else
      @return_path = login_path
    end
    render :unavailable, status: status
  end
end
