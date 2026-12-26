# frozen_string_literal: true

require "cgi"
require "tzinfo"

module Seo
  class ModuleDocument
    Experience = Railpress::PublicExperience
    Invalid = Experience::Invalid
    PublicV1 = Data.define(:kind, :path, :title, :description, :job)
    JobV1 = Data.define(:organization, :employment_type, :published_at, :expires_at, :mode, :locality, :country,
      :eligible_countries, :worldwide, :pay)
    PayV1 = Data.define(:currency, :minimum, :maximum, :decimals, :unit)
    EMPLOYMENT = %w[FULL_TIME PART_TIME CONTRACTOR TEMPORARY INTERN VOLUNTEER PER_DIEM OTHER].freeze

    attr_reader :site, :family, :canonical, :indexability, :title, :description, :module_schema
    def kind = nil
    def social_image = nil
    def robots = indexability.robots

    def initialize(site:, value:, canonical:, index:, at:)
      raise Invalid unless value.instance_of?(PublicV1) && %i[job_detail job_index].include?(value.kind)
      @site = Policy::SiteSnapshot.new(**Policy::SiteSnapshot.members.to_h { |key| [ key, site.public_send(key) ] })
      @family = value.kind
      @canonical = canonical ? Seo::CanonicalUrl.new(origin: site.canonical_origin).call(value.path) : nil
      @indexability = index && @canonical ? Indexability.index : Indexability.noindex
      @title = Experience.text!(value.title, 100)
      raise Invalid unless value.description.is_a?(String) && value.description.valid_encoding?
      @description = Experience.text!(value.description.gsub(/[\r\n\t]+/, " "), family == :job_detail ? 5_000 : 500)
      if family == :job_detail
        schema = job_schema(value.job, value.description, at)
        @module_schema = @indexability.indexable? ? schema : nil
      else
        raise Invalid if value.job
      end
    end

    private

    def job_schema(job, body, at)
      raise Invalid unless job.instance_of?(JobV1) && Extensions::PublicContributions.valid_time?(job.published_at) &&
        Extensions::PublicContributions.valid_time?(job.expires_at) && job.published_at <= at && job.expires_at > at &&
        EMPLOYMENT.include?(job.employment_type)

      data = { "@context" => "https://schema.org", "@type" => "JobPosting", "url" => canonical, "title" => title,
        "description" => description_html(body), "datePosted" => job.published_at.to_time.getutc.iso8601,
        "validThrough" => job.expires_at.to_time.getutc.iso8601, "employmentType" => job.employment_type,
        "hiringOrganization" => { "@type" => "Organization", "name" => Experience.text!(job.organization, 100) } }
      data["baseSalary"] = pay_schema(job.pay) if job.pay
      case job.mode
      when "onsite", "hybrid"
        raise Invalid unless country?(job.country)
        data["jobLocation"] = { "@type" => "Place", "address" => { "@type" => "PostalAddress",
          "addressLocality" => Experience.text!(job.locality, 100), "addressCountry" => job.country } }
      when "remote"
        countries = job.eligible_countries
        raise Invalid unless countries.is_a?(Array) && countries.length <= 40 && countries.uniq == countries &&
          countries.all? { |country| country?(country) } && (job.worldwide.equal?(true) ? countries.empty? : job.worldwide.equal?(false) && countries.any?)
        # A worldwide posting stays public without a fabricated worksite or country list.
        return if job.worldwide

        names = countries.map { |code| TZInfo::Country.get(code).name }
        data["jobLocationType"] = "TELECOMMUTE"
        data["applicantLocationRequirements"] = names.map { |name| { "@type" => "Country", "name" => name } }
        data["description"] += description_html("Remote in #{names.join(', ')}")
      else
        raise Invalid
      end
      data unless description == title
    end

    def description_html(body)
      body.each_line.filter_map do |line|
        text = line.strip
        "<p>#{CGI.escapeHTML(text)}</p>" unless text.empty?
      end.join
    end

    def country?(value) = value.is_a?(String) && TZInfo::Country.all_codes.include?(value)

    def pay_schema(pay)
      raise Invalid unless pay.instance_of?(PayV1) && pay.currency.is_a?(String) && /\A[A-Z]{3}\z/.match?(pay.currency) &&
        pay.minimum.is_a?(Integer) && pay.maximum.is_a?(Integer) && pay.minimum.between?(0, pay.maximum) &&
        pay.maximum <= 1_000_000_000_000 && pay.decimals.is_a?(Integer) && pay.decimals.between?(0, 4) &&
        %w[HOUR MONTH YEAR].include?(pay.unit)
      scale = 10**pay.decimals
      { "@type" => "MonetaryAmount", "currency" => pay.currency, "value" => { "@type" => "QuantitativeValue",
        "minValue" => pay.minimum.fdiv(scale), "maxValue" => pay.maximum.fdiv(scale), "unitText" => pay.unit } }
    end
  end
end
