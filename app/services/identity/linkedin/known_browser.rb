# frozen_string_literal: true

module Identity
  module Linkedin
    # LinkedIn returns neither a nonce nor an enforced PKCE proof, so a stolen
    # code could be used in someone else's browser. The mailbox confirmation
    # stops that. This remembers where a Member has already confirmed, so only
    # a new browser needs the email. The cookie is encrypted and expires itself.
    module KnownBrowser
      COOKIE = "_railpress_known_browser"
      PATH = "/login/members/linkedin"
      LIFETIME = 90.days
      LIMIT = 5
      module_function

      def read(cookies)
        value = cookies.encrypted[COOKIE]
        value.is_a?(Array) ? value.grep(String).last(LIMIT) : []
      end

      def remember!(cookies, member)
        identity = LinkedinIdentity.find_by(site_id: member.site_id, audience: "member", member: member)
        return unless identity
        marks = (read(cookies) | [ mark(member, identity) ]).last(LIMIT)
        cookies.encrypted[COOKIE] = { value: marks, expires: LIFETIME.from_now, path: PATH, secure: true, httponly: true, same_site: :lax }
      end

      def forget!(cookies) = cookies.delete(COOKIE, path: PATH)

      def include?(marks, member, identity)
        expected = mark(member, identity)
        Array(marks).any? { |value| ActiveSupport::SecurityUtils.secure_compare(value, expected) }
      end

      # The version changes when sessions are revoked, the email address changes
      # or the account closes. The browser then has to confirm again.
      def mark(member, identity)
        Membership.digest([ "linkedin-known-browser:v1", member.site_id, member.public_id, member.auth_version,
          identity.id, identity.client_binding, identity.subject_digest ].to_json)
      end
    end
  end
end
