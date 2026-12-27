# frozen_string_literal: true

require "test_helper"
require_relative "../support/extension_test_support"

class PublicExperienceTest < ActionDispatch::IntegrationTest
  include IdentityTestSupport
  include ExtensionTestSupport

  CREDITS = {
    "host" => "Fixture Hosting", "product" => "Built in Railpress",
    "product_url" => "https://railpress.org/", "privacy_path" => "/privacy",
    "independence" => "Fixture Network is an independent community. It is not affiliated with, endorsed by, or sponsored by any employer."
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

  test "site icons stay on visitor pages while staff sign-in and administration use Railpress icons" do
    brand = {
      "ico" => "/brand/site-0123456789abcdef.ico",
      "png" => "/brand/site-0123456789abcdef.png",
      "touch" => "/brand/touch-0123456789abcdef.png",
      "fonts" => "/brand/fonts-0123456789abcdef.css"
    }
    ENV["RAILPRESS_PUBLIC_EXPERIENCE"] = JSON.generate("branding" => brand)
    https!
    host! URI(@extension_site.canonical_origin).host

    [ "/", "/login/members/login" ].each do |path|
      get path
      assert_response :ok
      assert_equal brand.values_at("ico", "png", "touch"),
        css_select('head link[rel="icon"], head link[rel="apple-touch-icon"]').map { |link| link["href"] }
      assert_select "head link[rel='stylesheet'][href='#{brand.fetch("fonts")}']", 1
    end

    get "/login"
    assert_response :ok
    assert_railpress_icons
    sign_in
    get "/admin"
    assert_response :ok
    assert_railpress_icons
  end

  test "a theme footer retains its links and receives the configured credits exactly once" do
    footer = <<~HTML
      <footer data-site-credits>
        <a href="/privacy">Privacy</a>
        <p data-site-disclosure>Placeholder</p>
        <div data-site-attribution>Placeholder</div>
      </footer>
    HTML
    rendered = ApplicationController.helpers.site_credit_footer(theme_footer: footer)
    fragment = Nokogiri::HTML5.fragment(rendered)
    assert_select fragment, "[data-site-disclosure]", text: CREDITS.fetch("independence")
    assert_select fragment, "[data-site-attribution] p", text: CREDITS.fetch("host"), count: 1
    assert_select fragment, "a[href='https://railpress.org/']", text: CREDITS.fetch("product"), count: 1
    assert_select fragment, "a[href='/privacy']", 1
    refute_includes rendered, "Placeholder"

    incomplete = "<footer data-site-credits><p data-site-disclosure></p></footer>"
    fallback = ApplicationController.helpers.site_credit_footer(theme_footer: incomplete)
    assert_select Nokogiri::HTML5.fragment(fallback), "footer.site-credits", 1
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

  def assert_railpress_icons
    icons = css_select('head link[rel="icon"], head link[rel="apple-touch-icon"]')
    assert_equal [ CoreBrandHelper::ICO_ICON, CoreBrandHelper::PNG_ICON, CoreBrandHelper::TOUCH_ICON ],
      icons.map { |link| link["href"] }
  end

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
