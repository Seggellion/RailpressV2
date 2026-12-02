# frozen_string_literal: true

require "test_helper"
require_relative "../support/theme_test_support"
require_relative "../support/stage_artwork_fixture"

class StageArtworkPackageTest < ActiveSupport::TestCase
  include ThemeTestSupport

  test "signed artwork-only profile accepts 32 assets and 51 total files" do
    directory = package_directory(mutate: StageArtworkFixture.method(:manifest))
    bundle = Railpress::ThemePackage.load(directory, trusted_keys: @keys)
    assert_equal 32, bundle.manifest.fetch("assets").size
    assert_equal 51, bundle.files.size
    assert_equal "probe_0", bundle.manifest.fetch("stage_art_v1").fetch("probe_start")
  end

  test "unchanged guards reject legacy excess, named non-image, bad PNG and inventory over the hard ceiling" do
    mutations = [
      ->(m, _d) { m.delete("stage_art_v1") },
      ->(m, _d) { m["stage_art_v1"]["probe_start"] = "public" },
      ->(m, d) { Railpress::ThemeFixture.replace(m, d, "assets/probe-0.png", "invalid") },
      ->(m, d) { StageArtworkFixture.manifest(m, d, append: 32) }
    ]
    mutations.each do |finish|
      directory = package_directory(mutate: ->(manifest, dir) { StageArtworkFixture.manifest(manifest, dir); finish.call(manifest, dir) })
      assert_raises(Railpress::ThemePackage::Invalid) { Railpress::ThemePackage.load(directory, trusted_keys: @keys) }
    end
  end
end
