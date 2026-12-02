class ApplicationMailer < ActionMailer::Base
  default from: "from@example.com"
  layout "mailer"
  after_action :apply_core_email_settings

  def default_url_options
    site = Site.find_by(singleton_key: 1)
    return super unless site
    uri = URI.parse(Railpress::SiteOrigin.new(site.canonical_origin).to_s)
    { host: uri.host, protocol: uri.scheme, port: uri.port }
  end

  private

  def apply_core_email_settings
    configuration = EmailDelivery::Configuration.new
    settings = configuration.settings
    return unless settings

    sender = settings.fetch("sender")
    address = Mail::Address.new(sender)
    address.display_name = settings["sender_name"].presence
    message.from = address.format
    message.smtp_envelope_from = sender
    message.reply_to = settings["reply_to"] if settings["reply_to"].present? && message.reply_to.blank?
    domain = default_url_options.fetch(:host)
    message.delivery_method(EmailDelivery::Smtp, settings.merge(operator: configuration.operator?, domain:))
    message.raise_delivery_errors = true
  end
end
