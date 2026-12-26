# Expired sign-in links hold an email address, so they must not wait for the
# next visitor. Erasures replayed after a restore are applied again here.
class MembershipCleanupJob < ApplicationJob
  def perform
    return unless Site.exists?(singleton_key: 1)
    Membership.cleanup!
    Membership::Erasure.replay!
  end
end
