# frozen_string_literal: true

class EmailSettingsMailer < ApplicationMailer
  layout false

  def test_email(address)
    mail(to: address, subject: "Railpress email settings test", content_type: "text/plain",
      body: "This message tests transactional mail for this Railpress site. No action is required.")
  end
end
