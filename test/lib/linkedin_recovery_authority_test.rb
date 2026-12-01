# frozen_string_literal: true

require "test_helper"
require "railpress/recovery"

class LinkedinRecoveryAuthorityTest < ActiveSupport::TestCase
  test "fresh recovery refuses a predecessor that loses linked identity or avatar authority" do
    untouched = { "users" => {}, "members" => {}, "member_identities" => {} }
    source = { "before" => untouched.merge("linkedin_identities" => { "count" => 1 }, "account_avatars" => { "count" => 1 }) }
    point = { "before" => untouched }
    assert_equal "credential_authority_changed", assert_raises(Railpress::Recovery::Error) {
      Railpress::Recovery::Fresh.authority_unchanged!(source, point)
    }.message
    assert Railpress::Recovery::Fresh.authority_unchanged!(source, source)
    assert Railpress::Recovery::Fresh.authority_unchanged!(point, point)
  end

  test "credential revocation includes the new attempts table just when present in the verified backup" do
    prior = { "before" => { "member_sessions" => {}, "member_oauth_attempts" => {}, "member_challenges" => {} } }
    later = { "before" => prior.fetch("before").merge("linkedin_oauth_attempts" => {}) }
    refute_includes Railpress::Recovery::Fresh.ephemeral_tables(prior), "linkedin_oauth_attempts"
    assert_includes Railpress::Recovery::Fresh.ephemeral_tables(later), "linkedin_oauth_attempts"
  end
end
