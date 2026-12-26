# frozen_string_literal: true

module Membership
  # A Member deletes their own email address and account data. The bare Member
  # row stays, because consent and withdrawal records point at it.
  module Erasure
    CAPABILITY = "member_erasure"
    HOOK = :railpress_member_erase
    BATCH = 50
    module_function

    # Every installed Module must be able to erase its part. Otherwise the
    # button is not offered, so that it never promises more than it does.
    def available?(site, registry: Railpress::Extensions.registry)
      installed(site).all? { |id| engine_for(site, id, registry) }
    end

    def erase!(session:, confirmation:)
      raise Invalid unless session && confirmation
      Membership.locked do |site|
        session.lock!
        member = session.member
        member.lock!
        raise Invalid unless member.active? && session.auth_version == member.auth_version && session.fresh_proof?
        raise Unavailable unless available?(site)
        erase_locked!(site, member)
      end
    end

    # A restored backup can bring back a Member who was erased after it was
    # made. The Module's replayed withdrawals name them, so erase them again.
    def replay!(registry: Railpress::Extensions.registry)
      Membership.locked do |site|
        next 0 unless registry.site == site.install_id && available?(site, registry: registry)
        installed(site).sum do |id|
          subjects = Railpress::Extensions::CandidateWithdrawals.subjects(site.install_id, id)
          Member.where(site: site, public_id: subjects).where("status = 'active' OR email IS NOT NULL")
            .order(:id).limit(BATCH).lock.to_a.each { |member| erase_locked!(site, member, registry: registry) }.size
        end
      end
    end

    def erase_locked!(site, member, registry: Railpress::Extensions.registry)
      installed(site).each { |id| engine_for(site, id, registry).public_send(HOOK, site: site, member: member) }
      challenges = MemberChallenge.where(member_id: member.id)
      challenges = challenges.or(MemberChallenge.where(site_id: site.id, email_key: member.email_key)) if member.email_key
      challenges.delete_all
      LinkedinOauthAttempt.where(member_session_id: member.member_sessions.select(:id)).delete_all
      Membership.revoke!(member)
      LinkedinIdentity.where(site: site, audience: "member", member: member).delete_all
      member.member_identities.delete_all
      avatars = AccountAvatar.where(member: member)
      images = avatars.pluck(:blob_id)
      avatars.delete_all
      member.update!(email: nil, email_key: nil, email_verified_at: nil, email_proof: nil, status: "closed")
      ActiveRecord.after_all_transactions_commit { ActiveStorage::Blob.where(id: images).find_each(&:purge_later) } if images.any?
      member
    end

    def installed(site)
      ExtensionInstallation.where(site: site, package_state: "installed").order(:module_id).pluck(:module_id)
    end

    def engine_for(site, id, registry)
      return unless registry.site == site.install_id && registry.capability?(id, CAPABILITY)
      engine = registry.engines[id]
      engine if engine.respond_to?(HOOK)
    end
  end
end
