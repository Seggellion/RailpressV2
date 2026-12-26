# frozen_string_literal: true

module NeutralProbe
  class Engine < ::Rails::Engine
    isolate_namespace NeutralProbe
    config.root = File.expand_path("../..", __dir__)

    def self.railpress_public_home(site:, at:)
      state = Rails.application.config.x.neutral_public_state
      raise "Synthetic home failure" if state[:failed]
      fields = ::Extensions::PublicContributions
      rows = state[:jobs].first(3).map do |id|
        fields::RowV1.new(title: "Public fixture #{id}", organization: "Fixture business", type: "Full time",
          location: "Canada", compensation: "CAD $10,000 per year", path: "/probe-listings/#{id}",
          published_at: state[:published])
      end
      fields::HomeV1.new(links: [ fields::LinkV1.new(label: "Start fixture", path: "/probe-account/start", role: "candidate") ],
        rows: rows, index_path: "/probe-listings")
    end

    def self.railpress_public_sitemap(site:, at:)
      state = Rails.application.config.x.neutral_public_state
      raise "Synthetic sitemap failure" if state[:failed]
      state[:jobs].map do |id|
        ::Extensions::PublicContributions::SitemapEntryV1.new(path: "/probe-listings/#{id}",
          modified_at: state[:published], expires_at: state[:expires])
      end
    end

    initializer "neutral_probe.worker_identity" do
      if Rails.env.test? && ENV["RAILPRESS_PROCESS_ROLE"] == "worker"
        puts "NEUTRAL_WORKER #{Process.pid} #{Railpress::Extensions.registry.fingerprint}"
        $stdout.flush
      end
    end
  end
end
