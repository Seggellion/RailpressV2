# frozen_string_literal: true

require "cgi"
require "json"
require "uri"

module Railpress
  module PublicExperience
    class Invalid < StandardError; end

    LINK = %r{\A/(?:[a-z0-9-]+(?:/[a-z0-9-]+){0,7})?\z}
    KEY = /\A[a-z][a-z0-9_-]{0,31}\z/
    Credits = Data.define(:host, :product, :product_url, :privacy_path, :independence)
    Measurement = Data.define(:version, :pages, :job_detail)

    module_function

    def path!(value)
      raise Invalid unless value.is_a?(String) && value.bytesize <= 200 && LINK.match?(value)
      value.dup.freeze
    end

    def text!(value, limit)
      raise Invalid unless value.is_a?(String) && value.valid_encoding? &&
        value.length.between?(1, limit) && !value.match?(/[\u0000-\u001f\u007f]/)

      value.dup.freeze
    end

    def settings(raw = ENV["RAILPRESS_PUBLIC_EXPERIENCE"])
      settings!(raw)
    rescue Invalid
      {}
    end

    def settings!(raw = ENV["RAILPRESS_PUBLIC_EXPERIENCE"])
      return {} if raw.nil?
      raise Invalid unless raw.is_a?(String) && raw.bytesize.between?(2, 16_384)
      object = JSON.parse(raw, max_nesting: 8)
      raise Invalid unless object.is_a?(Hash) && (object.keys - %w[credits home_module measurement branding]).empty?
      object
    rescue JSON::ParserError
      raise Invalid, "public_experience_configuration", cause: nil
    end

    # Only operator-published, content-addressed local brand files are accepted.
    def branding(raw = settings["branding"])
      return unless raw.is_a?(Hash) && (raw.keys - %w[ico png touch fonts]).empty?
      return unless %w[ico png touch].all? { |key| raw.key?(key) }
      extensions = { "ico" => "ico", "png" => "png", "touch" => "png", "fonts" => "css" }
      raw.each do |key, value|
        return unless value.is_a?(String) && value.match?(%r{\A/brand/[a-z0-9-]{1,48}-[0-9a-f]{16}\.#{extensions.fetch(key)}\z})
      end
      raw.freeze
    end

    def home_module
      value = settings["home_module"]
      value if value.is_a?(String) && value.match?(/\A[a-z][a-z0-9]*(?:-[a-z0-9]+)*\z/) && value.bytesize <= 30
    end

    def credits(raw = settings["credits"])
      return unless raw.is_a?(Hash) && raw.keys.sort == Credits.members.map(&:to_s).sort
      url = URI.parse(text!(raw["product_url"], 200))
      raise Invalid unless url.is_a?(URI::HTTPS) && url.host && !url.userinfo && !url.fragment && !url.query
      Credits.new(host: text!(raw["host"], 120), product: text!(raw["product"], 80),
        product_url: url.to_s.freeze, privacy_path: path!(raw["privacy_path"]),
        independence: text!(raw["independence"], 300))
    rescue Invalid, URI::InvalidURIError
      nil
    end

    def footer(credits, product_link: true)
      return unless credits
      host, product, url, path, independence = credits.deconstruct.map { |value| CGI.escapeHTML(value) }
      link = %(<p><a href="#{url}">#{product}</a></p>) if product_link
      %(<footer class="core-footer site-credits"><p>#{independence}</p><p><a href="#{path}">Privacy</a></p><p>#{host}</p>#{link}</footer>)
    end

    def measurement
      raw = settings["measurement"]
      return unless raw.is_a?(Hash) && raw.keys.sort == %w[job_detail pages version]
      raise Invalid unless raw["version"].is_a?(String) && KEY.match?(raw["version"])
      raise Invalid unless [ true, false ].include?(raw["job_detail"])
      pages = raw["pages"]
      raise Invalid unless pages.is_a?(Hash) && pages.length.between?(0, 8)
      normalized = pages.to_h do |path, category|
        raise Invalid unless category.is_a?(String) && KEY.match?(category)
        # Only the public home and an explicitly configured public CMS page may use this list.
        [ path!(path), category.dup.freeze ]
      end
      Measurement.new(version: raw["version"].dup.freeze, pages: normalized.freeze, job_detail: raw["job_detail"])
    rescue Invalid
      nil
    end
  end
end
