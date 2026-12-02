# frozen_string_literal: true

class LinkedinSessionsController < ApplicationController
  before_action -> { response.set_header("Referrer-Policy", "no-referrer") }, only: %i[create show]
  before_action :load_attested_origin

  rescue_from Membership::Invalid, Membership::Collision do
    reject_linkedin("LinkedIn identity could not be accepted. Start again. If you already have an account, sign in to it before linking.", :unprocessable_entity)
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
    session.delete(confirmation_key)
    session[browser_key] = browser
    render :handoff
  end

  def show
    browser = session.delete(browser_key)
    result = Identity::Linkedin::Flow.complete!(audience: audience, browser: browser,
      state: params[:state], code: params[:code], issuer: params[:iss], denied: params.key?(:error),
      callback: request.base_url + request.path, principal_session: current_principal_session,
      replacing: session[:authentication_token])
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
  end

  def confirm
    result = Identity::Linkedin::EmailConfirmation.complete!(audience: audience, browser: session[confirmation_key],
      token: params[:verification_token], principal_session: current_principal_session, replacing: session[:authentication_token])
    finish_sign_in(result)
  end

  private

  def finish_sign_in(result)
    principal, token, picture = result
    if audience == "member"
      reset_session
      session[:member_authentication_token] = token
      if Identity::Linkedin::Settings.avatar_import_allowed?
        AccountAvatars::Linkedin.refresh(principal, picture)
      end
      redirect_to members_account_path, status: :see_other, notice: "LinkedIn Member sign-in accepted."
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
    @return_path = audience == "member" ? members_login_path : login_path
    render :unavailable, status: status
  end
end
