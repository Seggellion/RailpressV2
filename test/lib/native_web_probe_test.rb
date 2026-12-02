# frozen_string_literal: true

require "test_helper"
require "railpress/native_web_probe"

class NativeWebProbeTest < ActiveSupport::TestCase
  test "disabled additive staff sign-in matches the predecessor site fingerprint" do
    predecessor = { "id" => 1, "membership_mode" => "email", "membership_version" => 2 }
    migrated = predecessor.merge("linkedin_staff_enabled" => false)

    assert_equal site_fingerprint(predecessor), site_fingerprint(migrated)
    assert_not_equal site_fingerprint(predecessor), site_fingerprint(migrated.merge("linkedin_staff_enabled" => true))
    assert_not_equal site_fingerprint(predecessor), site_fingerprint(migrated.merge("membership_mode" => "email_linkedin"))
    assert_not_equal site_fingerprint(predecessor), site_fingerprint(migrated.merge("membership_version" => 3))
  end

  private

  def site_fingerprint(attributes)
    selected = Railpress::NativeWebProbe.send(:business_attributes, "Site", attributes)
    Digest::SHA256.hexdigest(Railpress::Releases.canonical([ selected ]))
  end
end
