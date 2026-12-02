# frozen_string_literal: true

require "test_helper"
require_relative "../support/extension_test_support"

class PublicExperienceTest < ActionDispatch::IntegrationTest
  include IdentityTestSupport
  include ExtensionTestSupport

  CREDITS = {
    "host" => "AngryServers Web and Game hosting Services", "product" => "Built in Railpress",
    "product_url" => "https://railpress.org/", "privacy_path" => "/privacy",
    "independence" => "WeWorkedAtShop.com is an independent alumni network and recruiting platform. It is not affiliated with, endorsed by, or sponsored by Shopify Inc."
  }.freeze

  setup do
    prepare_extension_site
    @extension_site.update!(indexing_enabled: true)
    @previous_settings = ENV["RAILPRESS_PUBLIC_EXPERIENCE"]
    ENV["RAILPRESS_PUBLIC_EXPERIENCE"] = JSON.generate("credits" => CREDITS, "home_module" => MODULE_ID,
      "measurement" => { "version" => "public-v1", "pages" => { "/" => "homepage", "/fixture-information" => "information" },
        "job_detail" => true })
  end

  teardown do
    ENV["RAILPRESS_PUBLIC_EXPERIENCE"] = @previous_settings
    LinkedinOauthAttempt.where(site: @extension_site).delete_all
    LinkedinIdentity.where(site: @extension_site).delete_all
    cleanup_extension_site
  end

  test "signed mounted fixture exercises current homepage, metadata and sitemap HTTP validators" do
    article = Editorial::Workflow.create!(actor: @owner, kind: "Page", attributes: {
      "title" => "Fixture information", "slug" => "fixture-information", "body" => "An ordinary CMS page",
      "visibility" => "public", "template_key" => "standard"
    })
    Editorial::Workflow.update!(content: article, actor: @owner, event: "publish",
      attributes: {}, expected_version: article.lock_version)
    https!
    host! URI(@extension_site.canonical_origin).host
    get "/"
    assert_response :ok
    assert_select "footer.site-credits", 1
    assert_select "a", text: "Start fixture", count: 0
    create_probe
    assert_equal true, process_probe("PublicExperienceProbe.public_readback").fetch("probe")
  end

  test "normal Member LinkedIn endpoints preserve signed mounted intent with strict and mailbox proof" do
    @extension_site.update!(membership_mode: "linkedin", linkedin_staff_enabled: true,
      member_registration_enabled: true, member_email_required: false)
    create_probe
    assert_equal true, process_probe("PublicExperienceProbe.identity_readback").fetch("probe")
  end

  test "configured non-Rails failure and static maintenance share one escaped footer" do
    app = Rails.application.config.exceptions_app
    [ 403, 404, 422, 500, 503 ].each do |code|
      status, headers, body = app.call(Rack::MockRequest.env_for("/#{code}", "HTTP_ACCEPT" => "text/html"))
      assert_equal code, status
      assert_equal "no-store", headers["cache-control"]
      assert_select Nokogiri::HTML(body.join), "footer.site-credits", 1
    end
    html, errors, status = Open3.capture3(RbConfig.ruby, Rails.root.join("bin/railpress-render-maintenance").to_s)
    assert status.success?, errors
    assert_select Nokogiri::HTML(html), "footer a[href='https://railpress.org/']", text: "Built in Railpress"
    assert_select Nokogiri::HTML(html), "footer a[href='/privacy']", text: "Privacy"
    assert_select Nokogiri::HTML(html), "footer a", text: CREDITS.fetch("host"), count: 0
    assert_includes html, CREDITS.fetch("independence")
    assets = app.call(Rack::MockRequest.env_for("/404", "HTTP_ACCEPT" => "application/json"))
    refute_includes assets.last.join, CREDITS.fetch("host")

    ENV.delete("RAILPRESS_PUBLIC_EXPERIENCE")
    https!
    host! URI(@extension_site.canonical_origin).host
    get "/"
    assert_response :ok
    assert_select "footer.core-footer", 1
    assert_select "footer.site-credits", 0
    assert_select "[data-railpress-measurement]", 0
  end

  private

  def create_probe
    source = Rails.root.join("test/fixtures/extensions/neutral_probe/config/u05_routes.rb").binread
    row, = stage_package(version: "1.0.0", manifest_changes: {
      "provides" => %w[forms member_continuation public_home public_documents public_sitemap].map { |feature| "#{MODULE_ID}.#{feature}" },
      "routes" => { "admin" => false, "navigation" => nil, "public" => true,
        "public_roots" => %w[/probe-account /probe-listings], "public_document_root" => "/probe-listings" }
    }, file_changes: { "config/routes.rb" => source })
    registry = load_extension_set([ row ])
    entry = registry.entries.fetch(MODULE_ID)
    ExtensionInstallation.create!(site: @extension_site, module_id: MODULE_ID, enabled: true,
      package_state: "installed", version: entry.version, package_sha256: entry.package_sha256,
      manifest_sha256: entry.manifest.digest, activation_generation: 1, engine_generation: registry.generation,
      engine_fingerprint: registry.fingerprint, module_schema: 1, job_revision: 1)
  end

  def process_probe(source)
    super("begin; require Rails.root.join('test/support/public_experience_probe'); #{source}; end")
  end
end
