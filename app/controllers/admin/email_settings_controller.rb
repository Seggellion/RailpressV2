# frozen_string_literal: true

module Admin
  class EmailSettingsController < BaseController
    before_action -> { authorize!(:manage_identity) }
    before_action :protect_settings

    def show
      @settings = configuration.summary
      @preset = params[:preset] == "brevo" ? EmailDelivery::Configuration::PRESET : {}
    end

    def update
      values = params.require(:email_settings).permit(:host, :port, :sender, :sender_name, :reply_to,
        :smtp_username, :smtp_password, :revision)
      with_owner_lock do
        configuration.save!(values.to_h.except("revision", "smtp_username", "smtp_password").merge(
          "username" => values[:smtp_username], "password" => values[:smtp_password]), revision: values[:revision])
      end
      redirect_to admin_email_settings_path, notice: "Email settings saved.", status: :see_other
    rescue EmailDelivery::Configuration::Invalid => error
      refuse(error.message)
    end

    def test_delivery
      address = with_owner_lock do
        raise EmailDelivery::Configuration::Invalid, "Add an email address to your Owner account before testing." if current_user.email.blank?
        configuration.reserve_test!
        current_user.email
      end
      delivery = EmailSettingsMailer.test_email(address)
      unless delivery.message.delivery_method.is_a?(EmailDelivery::Smtp)
        raise EmailDelivery::Configuration::Invalid, "SMTP settings changed. Review the relay and try again."
      end
      delivery.deliver_now
      redirect_to admin_email_settings_path, notice: "Test email accepted by the SMTP relay. Check your inbox to confirm delivery.", status: :see_other
    rescue EmailDelivery::Configuration::Invalid, EmailDelivery::Smtp::Refused => error
      refuse(error.message)
    end

    private

    def configuration = EmailDelivery::Configuration.new

    def with_owner_lock
      current_user.with_lock do
        Identity::Capabilities.require!(current_user, :manage_identity)
        yield
      end
    end

    def protect_settings
      response.set_header("Cache-Control", "no-store")
    end

    def refuse(message)
      @error = message
      @settings = configuration.summary
      @preset = {}
      render :show, status: :unprocessable_entity
    end
  end
end
