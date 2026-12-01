# frozen_string_literal: true

class LinkedinOauthAttempt < ApplicationRecord
  include SecurityDeadline
  LIFETIME = 5.minutes
  belongs_to :site

  def self.invalidate_pending!(site)
    where(site: site, used_at: nil).update_all(used_at: Time.current)
    where(site: site).where.not(confirmation_digest: nil).update_all(
      confirmation_digest: nil, confirmation_ciphertext: nil, confirmation_delivered_at: nil)
  end
end
