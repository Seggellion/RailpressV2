# frozen_string_literal: true

require Rails.root.join("lib/railpress/public_experience")

module Extensions
  module PublicContributions
    Experience = Railpress::PublicExperience
    Invalid = Experience::Invalid
    HomeV1 = Data.define(:links, :rows, :index_path)
    LinkV1 = Data.define(:label, :path, :role) do
      def initialize(label:, path:, role: nil)
        super(label: label, path: path, role: role)
      end
    end
    RowV1 = Data.define(:title, :organization, :type, :location, :compensation, :path, :published_at)
    SitemapEntryV1 = Data.define(:path, :modified_at, :expires_at)
    Snapshot = Data.define(:entries, :fingerprint, :deadline)

    module_function

    def home(site:)
      id = Experience.home_module
      return unless id
      registry = Railpress::Extensions.registry
      engine = engine_for(registry, site, id, "public_home", :railpress_public_home)
      return unless engine && (at = qualified_at)

      value = engine.railpress_public_home(site: site.install_id, at: at)
      raise Invalid unless value.instance_of?(HomeV1) && value.rows.is_a?(Array) &&
        value.rows.size <= 3 && value.links.is_a?(Array) && value.links.size <= 2

      links = value.links.map do |link|
        raise Invalid unless link.instance_of?(LinkV1)
        role = link.role
        raise Invalid unless role.nil? || (role.is_a?(String) && Experience::KEY.match?(role))
        path = owned_path!(registry, id, link.path)
        path = "#{path}?#{URI.encode_www_form(role: role)}".freeze if role
        LinkV1.new(label: Experience.text!(link.label, 40), path: path, role: role&.dup&.freeze)
      end
      rows = value.rows.map do |row|
        raise Invalid unless row.instance_of?(RowV1) && valid_time?(row.published_at) && row.published_at <= at
        RowV1.new(title: Experience.text!(row.title, 100), organization: Experience.text!(row.organization, 100),
          type: Experience.text!(row.type, 40), location: Experience.text!(row.location, 120),
          compensation: Experience.text!(row.compensation, 64), path: owned_path!(registry, id, row.path),
          published_at: row.published_at.to_time.getutc.freeze)
      end
      index_path = owned_path!(registry, id, value.index_path) unless rows.empty?
      HomeV1.new(links: links.freeze, rows: rows.freeze, index_path: index_path)
    rescue StandardError => error
      report("home", error)
      nil
    end

    def sitemap(site:)
      registry = Railpress::Extensions.registry
      return snapshot([]) if registry.site != site.install_id || !registry.entries.keys.any? { |id| registry.capability?(id, "public_sitemap") }
      at = qualified_at
      return snapshot([]) unless at
      entries = registry.entries.keys.sort.flat_map do |id|
        engine = engine_for(registry, site, id, "public_sitemap", :railpress_public_sitemap)
        engine ? sitemap_for(engine, registry, id, site, at) : []
      end
      snapshot(entries)
    end

    def sitemap_for(engine, registry, id, site, at)
      rows = engine.railpress_public_sitemap(site: site.install_id, at: at)
      raise Invalid unless rows.is_a?(Array) && rows.size <= 500
      rows.filter_map do |row|
        raise Invalid unless row.instance_of?(SitemapEntryV1) && valid_time?(row.modified_at) &&
          valid_time?(row.expires_at) && row.modified_at <= at
        path = owned_path!(registry, id, row.path)
        raise Invalid unless registry.public_document_path?(id, path, detail: true)
        next if row.expires_at <= at
        SitemapEntryV1.new(path: path, modified_at: row.modified_at.to_time.getutc.freeze,
          expires_at: row.expires_at.to_time.getutc.freeze)
      end
    rescue StandardError => error
      report("sitemap", error)
      []
    end

    def snapshot(entries)
      rows = entries.sort_by(&:path).freeze
      fingerprint = Digest::SHA256.hexdigest(JSON.generate(rows.map do |row|
        [ row.path, row.modified_at.iso8601(6), row.expires_at.iso8601(6) ]
      end))
      Snapshot.new(entries: rows, fingerprint: fingerprint, deadline: rows.map(&:expires_at).min)
    end

    def engine_for(registry, site, id, capability, method)
      return unless registry.site == site.install_id && registry.capability?(id, capability)
      engine = registry.engines[id]
      engine if engine&.respond_to?(method) && Activation.enabled?(id, registry: registry)
    end

    def owned_path!(registry, id, value)
      path = Experience.path!(value)
      raise Invalid unless registry.ordinary_public_owned?(id, path)
      path
    end

    def qualified_at = Railpress::SecurityClock.for_application.scheduling_instant

    def valid_time?(value) = value.is_a?(Time) || value.is_a?(ActiveSupport::TimeWithZone)

    def report(surface, error)
      Rails.logger.warn("Module public #{surface} contribution rejected (#{error.class.name})")
    end
  end
end
