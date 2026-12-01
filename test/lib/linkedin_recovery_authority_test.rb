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

  test "signed recovery rejects older decisions while ignoring pending operator pairing metadata" do
    integrity = Railpress::NativeHost::DatabaseIntegrity.new(nil, "postgresql")
    keys = { "scope_name" => "identity.web_authentication", "key_name" => "site" }
    current = { "phase" => "committed", "owner_id" => 7, "committed_at" => "2026-12-01T00:00:00Z" }
    older = { "phase" => "staged" }
    assert_nil integrity.send(:recovery_authority, [ keys.merge("payload" => JSON.generate(older)) ])
    signed_floor = integrity.send(:recovery_authority, [ keys.merge("payload" => JSON.generate(current)) ])
    assert_equal signed_floor, integrity.send(:recovery_authority, [ keys.merge(
      "payload" => JSON.generate(current.merge("recovery" => { "claimed" => true }))) ])

    revision = { "scope_name" => "module_decision_authority:site:example", "key_name" => "candidate",
      "payload" => '{"revision":"new-decision"}' }
    observed = integrity.send(:recovery_authority, [ keys.merge("payload" => JSON.generate(current)), revision ])
    previous = { "before" => { "users" => {}, "members" => {}, "member_identities" => {} }, "recovery_authority" => signed_floor }
    latest = previous.merge("recovery_authority" => observed)
    assert_equal "protected_recovery_authority_changed", assert_raises(Railpress::Recovery::Error) {
      Railpress::Recovery::Fresh.authority_unchanged!(latest, previous)
    }.message
    assert Railpress::Recovery::Fresh.authority_unchanged!(latest, latest)
  end

  test "credential revocation includes the new attempts table just when present in the verified backup" do
    prior = { "before" => { "member_sessions" => {}, "member_oauth_attempts" => {}, "member_challenges" => {} } }
    later = { "before" => prior.fetch("before").merge("linkedin_oauth_attempts" => {}) }
    refute_includes Railpress::Recovery::Fresh.ephemeral_tables(prior), "linkedin_oauth_attempts"
    assert_includes Railpress::Recovery::Fresh.ephemeral_tables(later), "linkedin_oauth_attempts"
  end
end
