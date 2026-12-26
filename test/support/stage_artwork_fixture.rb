# frozen_string_literal: true

require Rails.root.join("lib/railpress/theme_fixture")

module StageArtworkFixture
  module_function

  def manifest(manifest, directory, append: 31)
    manifest["schema_version"] = 2
    manifest["compatibility"]["core"] = { "min" => Railpress::Product::VERSION, "max_exclusive" => "3.0.0" }
    manifest["extension_presentation_api"] = 2
    manifest["home_contribution_v1"] = true
    manifest["stage_art_v1"] = { "probe_start" => "probe_0", "probe_mailbox" => "probe_1" }
    FileUtils.mkdir_p(File.join(directory, "templates/slots"))
    manifest["slots"] = Railpress::ThemePackage::SLOTS.to_h do |key|
      path = "templates/slots/#{key}.html.erb"
      Railpress::ThemeFixture.replace(manifest, directory, path, "<p>Fixture slot</p>")
      [ key, path ]
    end
    append.times do |index|
      path = "assets/probe-#{index}.png"
      bytes = transparent_png
      File.binwrite(File.join(directory, path), bytes)
      manifest["files"][path] = Digest::SHA256.hexdigest(bytes)
      manifest["assets"]["probe_#{index}"] = { "file" => path, "sha256" => manifest["files"].fetch(path),
        "byte_size" => bytes.bytesize, "content_type" => "image/png" }
    end
  end

  def transparent_png
    "\x89PNG\r\n\x1a\n".b + chunk("IHDR", [ 1, 1, 8, 6, 0, 0, 0 ].pack("NNCCCCC")) +
      chunk("IDAT", Zlib.deflate("\x00\x11\x22\x33\x60".b)) + chunk("IEND", "".b)
  end

  def chunk(tag, bytes)
    [ bytes.bytesize ].pack("N") + tag.b + bytes + [ Zlib.crc32(tag + bytes) ].pack("N")
  end
end
