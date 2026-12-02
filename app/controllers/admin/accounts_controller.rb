module Admin
  class AccountsController < BaseController
    before_action -> { authorize!(:manage_identity) }
    def show
      load_accounts
    end
    def update
      Membership::Policy.configure!(actor: current_user, revision: params[:revision], fields: params.require(:accounts).permit(:membership_mode, :member_registration_enabled, :member_email_required, :linkedin_staff_enabled).to_h)
      redirect_to admin_accounts_path, notice: "Membership policy saved; existing Member sessions and pending proofs were revoked. Staff accounts are unchanged.", status: :see_other
    rescue Membership::Conflict
      @error = "Accounts changed in another session. Reload, compare and explicitly save your choice. No policy was overwritten."
      load_accounts
      render :show, status: :conflict
    rescue Membership::Invalid, Membership::Unavailable, ActiveRecord::RecordInvalid
      @error = "Membership was not enabled. Choose a valid policy and ask the host operator to verify each selected provider, or leave registration disabled."
      load_accounts
      render :show, status: :unprocessable_entity
    end
    def stage_linkedin
      Identity::Linkedin::PolicyTransition.stage!(actor: current_user, browser_session: Current.user_session,
        proof: session[:linkedin_staff_proof])
      redirect_to admin_accounts_path, notice: "LinkedIn-only transition staged. Review the consequences and confirm in this session.", status: :see_other
    rescue Membership::Conflict, Membership::Invalid, Membership::Unavailable
      transition_refused
    end

    def commit_linkedin
      Identity::Linkedin::PolicyTransition.commit!(actor: current_user, browser_session: Current.user_session,
        proof: session[:linkedin_staff_proof], confirmation: params[:confirmation])
      reset_session
      redirect_to login_path, notice: "LinkedIn-only sign-in is active. Sign in again with LinkedIn.", status: :see_other
    rescue Membership::Conflict, Membership::Invalid, Membership::Unavailable
      transition_refused
    end

    private

    def transition_refused
      @error = "The transition requires a fresh LinkedIn Owner session, linked accounts, a successful operator recovery drill and a current confirmation."
      load_accounts
      render :show, status: :unprocessable_entity
    end

    def load_accounts
      @site = Site.find_by!(singleton_key: 1)
      @delivery_counts = MemberChallenge.where(site: @site).group(:state).count
      @linkedin_readiness = Identity::Linkedin::Readiness.call(@site)
      @linkedin_transition = Identity::Linkedin::PolicyTransition.record(@site)&.payload || {}
      @linkedin_staged_for_session = @linkedin_transition.dig("staged", "session") == Current.user_session&.id
    end
  end
end
