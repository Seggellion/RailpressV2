# frozen_string_literal: true

require_relative "public_experience"

module Railpress
  class SiteErrors
    HEADINGS = { 400 => "Invalid request", 403 => "Access denied", 404 => "Page not found",
      406 => "Unsupported request", 422 => "Request could not be processed",
      500 => "Something went wrong", 503 => "Site temporarily unavailable" }.freeze

    def initialize(public_path)
      @public_errors = ActionDispatch::PublicExceptions.new(public_path)
    end

    def call(env)
      request = ActionDispatch::Request.new(env)
      if (credits = PublicExperience.credits) && HEADINGS.key?(request.path_info.delete_prefix("/").to_i) &&
          request.formats.first&.html? && !env["action_dispatch.original_path"].to_s.match?(/\.(?:xml|json|png|webp)(?:\?|$)/i)
        status = request.path_info.delete_prefix("/").to_i
        return [ status, { "content-type" => "text/html; charset=utf-8", "cache-control" => "no-store",
          "x-robots-tag" => "noindex, nofollow", "content-security-policy" => "default-src 'none'; frame-ancestors 'none'" },
          request.head? ? [] : [ self.class.html(status, credits: credits) ] ]
      end
      @public_errors.call(env)
    end

    def self.html(status, credits: PublicExperience.credits)
      heading = HEADINGS.fetch(status)
      footer = PublicExperience.footer(credits)
      <<~HTML
        <!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="robots" content="noindex, nofollow"><title>#{heading}</title></head>
        <body><main><h1>#{heading}</h1></main>#{footer}</body></html>
      HTML
    end
  end
end
