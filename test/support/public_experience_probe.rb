# frozen_string_literal: true

require Rails.root.join("lib/railpress/theme_fixture")
require Rails.root.join("lib/railpress/dusk_package")
require Rails.root.join("test/support/stage_artwork_fixture")

class PublicExperienceProbe
  class Failure < StandardError; end
  MEMBER = "/login/members/linkedin"

  def self.public_readback = new.public_readback
  def self.identity_readback = new.identity_readback

  def initialize
    @site = Site.sole
    @registry = Railpress::Extensions.registry
    @client = browser
    @state = { jobs: %w[first second], published: 10.minutes.ago, expires: 2.minutes.from_now }
    Rails.application.config.x.neutral_public_state = @state
  end

  def public_readback
    Rails.cache = ActiveSupport::Cache::MemoryStore.new
    get("/", 200)
    check(html.css("footer.site-credits").size == 1, "configured public footer")
    check(html.css("a[href='/probe-listings/first']").size == 1 &&
      html.css("a[href='/probe-account/start?role=candidate']").size == 1, "public job and role-aware contribution")
    check(html.at_css("[data-railpress-measurement]")["data-railpress-measurement"] == "homepage" &&
      @client.response.headers["Content-Security-Policy"].include?("connect-src 'self'"), "home classification and final CSP")
    export_for_chrome("home")
    settings = ENV.delete("RAILPRESS_PUBLIC_EXPERIENCE")
    get("/", 200)
    check(!html.at_css("footer.site-credits, #module-recent, [data-railpress-measurement]"), "enabled Module, unconfigured site")
    get("/probe-account/private", 200)
    ENV["RAILPRESS_PUBLIC_EXPERIENCE"] = settings
    get("/fixture-information", 200)
    check(html.at_css("h1").text == "Fixture information", "ordinary published CMS page")
    check(html.at_css("[data-railpress-measurement]").present?, "configured CMS page measurement")
    export_for_chrome("information")

    get("/probe-listings/first", 200)
    job = JSON.parse(html.at_css("script[type='application/ld+json']").text)
    check(job["@type"] == "JobPosting" && job["baseSalary"]["value"]["minValue"] == 10000, "typed detail JSON-LD")
    check(@client.response.headers["X-Robots-Tag"] == "index, follow", "HTTP robots header")
    check(html.at_css("link[rel='canonical']")["href"] == "#{@site.canonical_origin}/probe-listings/first", "canonical job URL")
    check(html.at_css("[data-railpress-measurement]")["data-railpress-measurement"] == "job_detail", "generic job measurement category")
    export_for_chrome("detail")

    @state[:title] = "Escape </script><script>fixture"
    get("/probe-listings/first", 200)
    check(html.css("script[type='application/ld+json']").length == 1 && !@client.response.body.include?("</script><script>fixture"), "JSON escaping")
    @state.delete(:title)
    get("/probe-listings/first?filter=fixture", 200)
    @client.head("/probe-listings/first")
    check(@client.response.status == 200 && @client.response.headers["X-Robots-Tag"] == "index, follow", "public HEAD")
    get("/probe-listings/first?filter=fixture", 200)
    check(!html.at_css("script[type='application/ld+json'], link[rel='canonical'], [data-railpress-measurement]"), "query exclusion")
    get("/probe-listings", 200)
    check(!html.at_css("script[type='application/ld+json'], [data-railpress-measurement]"), "list has no JobPosting or measurement")
    get("/probe-account/private", 200)
    check(!html.at_css("[data-railpress-measurement]") && @client.response.headers["X-Robots-Tag"].include?("noindex"), "private exclusion")
    export_for_chrome("private")
    get("/search?q=private-test", 200)
    check(!html.at_css("[data-railpress-measurement]") &&
      @client.response.headers["Content-Security-Policy"].include?("connect-src 'none'"), "search has no measurement or collector CSP")
    export_for_chrome("search")
    get("/login", 200)
    check(html.css("footer.site-credits").length == 1 && !html.at_css("[data-railpress-measurement]"), "auth footer and measurement denial")
    export_for_chrome("auth")
    token = csrf
    @client.post("/login", params: { identifier: "owner", password: "synthetic-owner-phrase-2026!", authenticity_token: token })
    get("/admin", 200)
    check(html.css("footer.site-credits").length == 1 && !html.at_css("[data-railpress-measurement]"), "Admin footer and measurement denial")
    export_for_chrome("admin")
    get("/", 200)
    check(!html.at_css("[data-railpress-measurement]"), "signed-in home excluded")
    @client = browser

    get("/sitemap.xml", 200)
    previous = etag
    check(sitemap.include?("/fixture-information") && sitemap.include?("/probe-listings/first"), "CMS and Module in initial XML")
    get("/sitemap.xml", 304, headers: { "If-None-Match" => previous })
    @state[:jobs] = [ "second" ]
    get("/sitemap.xml", 200, headers: { "If-None-Match" => previous })
    check(!sitemap.include?("/probe-listings/first") && sitemap.include?("/probe-listings/second"), "warm XML withdrew first job")
    get("/probe-listings/first", 404)
    check(!html.at_css("script[type='application/ld+json'], [data-railpress-measurement]"), "withdrawn detail unavailable")

    long_expiry = @state[:expires]
    @state[:expires] = 2.seconds.from_now
    get("/sitemap.xml", 200)
    previous = etag
    check(sitemap.include?("/probe-listings/second"), "second fixture cached before expiry")
    sleep [ @state[:expires] - Time.current + 0.05, 0 ].max
    get("/sitemap.xml", 200, headers: { "If-None-Match" => previous })
    check(sitemap.include?("/fixture-information") && !sitemap.include?("/probe-listings/"), "expiry without an edit removed XML")
    get("/probe-listings/second", 404)
    @state[:expires] = long_expiry

    @state[:jobs] = []
    get("/", 200)
    check(!html.at_css("#module-recent") && html.at_css("a[href='/probe-account/start?role=candidate']"), "healthy empty home")
    @state[:jobs] = [ "first" ]
    get("/sitemap.xml", 200)
    previous = etag
    @state[:failed] = true
    get("/sitemap.xml", 200, headers: { "If-None-Match" => previous })
    check(sitemap.include?("/fixture-information") && !sitemap.include?("/probe-listings/"), "failed provider clean CMS XML")
    get("/", 200)
    check(!html.at_css("#module-recent"), "failed provider fallback")
    @state[:failed] = false
    get("/sitemap.xml", 200)
    previous = etag
    Extensions::Activation.change!(actor: @site.owner, module_id: "neutral-probe", generation: 1, enabled: false, registry: @registry)
    get("/sitemap.xml", 200, headers: { "If-None-Match" => previous })
    check(!sitemap.include?("/probe-listings/"), "disabled provider clean XML")
    get("/", 200)
    check(!html.at_css("#module-recent") && html.css("footer.site-credits").length == 1, "disabled provider fallback")
    get("/probe-listings/first", 404, headers: { "Accept" => "text/html" })
    check(html.css("footer.site-credits").length == 1, "disabled Module HTML fallback has one footer")
    true
  end

  def identity_readback
    adapter = Membership::Providers.new
    origin = @site.canonical_origin
    document = {
      "linkedin" => { "client_id" => "fixture-client", "client_secret" => "fixture-secret", "oidc_product_verified" => true,
        "callbacks" => Identity::Linkedin::Client::CALLBACKS.transform_values { |path| origin + path } },
      "email" => { "verified" => true, "sender" => "mail@example.invalid", "host" => "mail.example.invalid",
        "port" => 587, "username" => "fixture", "password" => "fixture" }
    }
    messages = []
    adapter.define_singleton_method(:document) { document }
    adapter.define_singleton_method(:deliver_linkedin_confirmation) { |**mail| messages << mail; true }
    provider = Identity::Linkedin::Client.new
    provider.define_singleton_method(:exchange) do |settings, code:, nonce:, verifier:|
      strict = Identity::Linkedin::Settings.profile(settings) == Identity::Linkedin::Settings::STRICT
      raise "wrong proof mode" unless (strict ? nonce&.match?(/\A[0-9a-f]{64}\z/) : nonce.nil?) && verifier.nil?
      Identity::Linkedin::Client::Claims.new(subject: code, verified_email: "#{code}@example.invalid", picture: nil)
    end
    Rails.application.config.x.membership_provider_adapter = adapter
    Rails.application.config.x.linkedin_client = provider

    get("/probe-account/start", 200)
    check(!html.at_css(".core-stage-art"), "missing artwork leaves the Core form")
    export_for_chrome("onboarding")
    enable_test_theme("dusk")
    get("/probe-account/start", 200)
    check(!html.at_css(".core-stage-art") && html.at_css("form[action='#{MEMBER}']"), "Dusk retains neutral Core controls")
    harbor = enable_test_theme("harbor")
    preview = browser
    preview.get("/login")
    csrf_token = Nokogiri::HTML(preview.response.body).at_css("meta[name='csrf-token']")["content"]
    preview.post("/login", params: { identifier: "owner", password: "synthetic-owner-phrase-2026!", authenticity_token: csrf_token })
    preview.get("/admin/themes")
    csrf_token = Nokogiri::HTML(preview.response.body).at_css("meta[name='csrf-token']")["content"]
    preview.post("/admin/themes/#{harbor.id}/preview", params: { overlay_id: harbor.theme_overlays.first.id, authenticity_token: csrf_token })
    check(preview.response.status == 303, "stock authentic owner preview")
    preview.get("/")
    check(Nokogiri::HTML(preview.response.body).css("footer.site-credits").length == 1 &&
      preview.response.headers["Cache-Control"] == "no-store", "preview footer and privacy")
    preview.get("/probe-account/start")
    preview_art = Nokogiri::HTML(preview.response.body).at_css("img[src^='/theme-preview-assets/']")
    check(preview_art, "private digest URL for named preview artwork")
    preview.get(preview_art["src"])
    check(preview.response.status == 200, "owner-bound preview artwork")
    get(preview_art["src"], 404)
    get("/probe-account/start", 200)
    image = html.at_css("img.core-stage-art")
    check(image && image["alt"] == "" && image["width"] == "1" && image["height"] == "1", "selected decorative PNG")
    get(image["src"], 200)
    check(@client.response.headers["Content-Type"] == "image/png" && !@client.response.body.include?("<footer"), "digest PNG serves as binary")
    state = start_linkedin
    @client.get("#{MEMBER}/callback", params: { state: state, code: "strict-fixture" })
    redirect("/probe-account/resume")
    get("/probe-account/resume", 200)
    check(@client.response.body == "fixture_intent", "strict verified Member receives intent")
    get("/login/members/account", 200)
    check(html.css("footer.site-credits").length == 1 && !html.at_css("[data-railpress-measurement]"), "Member footer and privacy")
    export_for_chrome("member")
    @client.post("/probe-account/resume", params: { authenticity_token: csrf })
    check(@client.response.body == "fixture_intent", "Module can consume intent from CSRF POST")
    get("/probe-account/resume", 200)
    check(@client.response.body == "No intent", "intent consumed")
    @client.get("#{MEMBER}/callback", params: { state: state, code: "strict-fixture" })
    check(@client.response.status == 422, "strict callback replay")
    @client = browser
    document.fetch("linkedin")["authentication_profile"] = Identity::Linkedin::Settings::WEB_EMAIL
    state = start_linkedin
    baseline = MemberSession.count
    @client.get("#{MEMBER}/callback", params: { state: state, code: "mailbox-fixture" })
    redirect("#{MEMBER}/confirm")
    check(MemberSession.count == baseline && messages.size == 1, "pending mailbox creates no Member session")
    get("#{MEMBER}/confirm", 200)
    check(html.css("footer.site-credits").length == 1 && !html.at_css("[data-railpress-measurement]") &&
      html.at_css("img[src$='probe-1.png']"), "mailbox credits, privacy and named artwork")
    @client.post("#{MEMBER}/confirm", params: { authenticity_token: csrf, verification_token: "c" * 64 })
    check(@client.response.status == 422 && MemberSession.count == baseline, "wrong mailbox proof remains pending")
    get("#{MEMBER}/confirm", 200)
    @client.post("#{MEMBER}/confirm", params: { authenticity_token: csrf, verification_token: messages.last.fetch(:token) })
    redirect("/probe-account/resume")
    get("/probe-account/resume", 200)
    check(@client.response.body == "fixture_intent", "mailbox retry retains intent")

    email_continuation(messages, adapter)

    @client = browser
    state = start_linkedin
    @client.get("#{MEMBER}/callback", params: { state: state, code: "cancel-fixture" })
    redirect("#{MEMBER}/confirm")
    get("#{MEMBER}/confirm", 200)
    @client.post("#{MEMBER}/cancel", params: { authenticity_token: csrf })
    redirect("/probe-account/start")
    check(LinkedinOauthAttempt.find_by!(state_digest: Membership.digest(state)).confirmation_digest.nil?, "cancel revokes stored browser proof")
    state = start_linkedin
    LinkedinOauthAttempt.find_by!(state_digest: Membership.digest(state)).update_columns(deadline_expired_at: Time.current)
    @client.get("#{MEMBER}/callback", params: { state: state, code: "expired-fixture" })
    check(@client.response.status == 422 && html.at_css("a[href='/probe-account/start']"), "expired proof offers safe restart")
    true
  end

  private

  def enable_test_theme(id)
    root = File.join(ENV.fetch("RAILPRESS_PRIVATE_STATE_ROOT"), "u05-theme-trust")
    ENV["RAILPRESS_THEME_ROOT"] = root
    signer = OpenSSL::PKey.generate_key("ED25519")
    public_id = Digest::SHA256.hexdigest(signer.public_to_der)
    existing = File.join(Themes::Storage.root, "trusted-keys.json")
    keys = File.file?(existing) ? JSON.parse(File.read(existing)) : {}
    File.write(existing, JSON.generate(keys.merge(public_id => signer.public_to_pem)), perm: 0o600)
    directory = File.join(root, "fixture-#{id}")
    if id == "dusk"
      Railpress::DuskPackage.build(directory, root: Rails.root, signer: signer)
    else
      Railpress::ThemeFixture.build(directory, root: Rails.root, signer: signer, mutate: StageArtworkFixture.method(:manifest))
    end
    package = Themes::Manager.stage!(actor: @site.owner, directory: directory)
    Themes::Manager.activate!(actor: @site.owner, installation: package, overlay: package.theme_overlays.first,
      version: ThemeState.sole.lock_version, require_preview: false)
    package
  end

  # The same choice survives an email link, once, in the browser that made it.
  def email_continuation(messages, adapter)
    adapter.define_singleton_method(:deliver_email) { |**mail| messages << mail; true }
    @site.reload.update_columns(membership_mode: "email_linkedin", title: "Harbor Notes")
    @client = browser
    get("/probe-account/start", 200)
    check(html.at_css("body.member-surface") && !html.at_css(".brand-mark, link[rel*='icon']") &&
      !html.at_css("title").text.include?("Railpress") && html.at_css("footer.site-credits a[href^='http']").nil?, "Module form carries no product mark")
    nonce = html.at_css("input[name='member_continuation']")["value"]
    get("/login/members/login", 200)
    check(html.at_css("form[action='/login/members/email'] input[name='member_continuation']")["value"] == nonce, "ordinary sign-in page keeps the choice")
    @client.post("/login/members/email", params: { authenticity_token: csrf, email: "chooser@example.invalid", member_continuation: nonce })
    redirect("/login/members/verify")
    get("/login/members/verify", 200)
    check(html.at_css("img[src$='probe-1.png']"), "mailbox artwork for email")
    stranger = browser
    stranger.get("/login/members/verify")
    other = Nokogiri::HTML(stranger.response.body).at_css("meta[name='csrf-token']")["content"]
    stranger.post("/login/members/verify", params: { authenticity_token: other, verification_token: messages.last.fetch(:token) })
    check(stranger.response.status == 422, "another browser cannot use the link or the choice")
    @client.post("/login/members/verify", params: { authenticity_token: csrf, verification_token: messages.last.fetch(:token) })
    redirect("/probe-account/resume")
    get("/probe-account/resume", 200)
    check(@client.response.body == "fixture_intent", "email Member receives intent")

    # A plain sign-in, or a choice the browser never made, goes to the account.
    [ nil, "f" * 32 ].each_with_index do |value, index|
      @client = browser
      get("/login/members/login", 200)
      @client.post("/login/members/email", params: { authenticity_token: csrf, email: "plain#{index}@example.invalid", member_continuation: value }.compact)
      get("/login/members/verify", 200)
      @client.post("/login/members/verify", params: { authenticity_token: csrf, verification_token: messages.last.fetch(:token) })
      redirect("/login/members/account")
    end
  end

  def start_linkedin
    get("/probe-account/start", 200)
    token = html.at_css("input[name='member_continuation']")["value"]
    @client.post(MEMBER, params: { authenticity_token: csrf, member_continuation: token })
    check(@client.response.status == 200, "stock LinkedIn start")
    href = html.at_css("a[href^='https://www.linkedin.com/']")["href"]
    URI.decode_www_form(URI(href).query).to_h.fetch("state")
  end

  def browser
    value = ActionDispatch::Integration::Session.new(Rails.application)
    value.https!
    value.host! URI(@site.canonical_origin).host
    value
  end

  def get(path, status, headers: {})
    @client.get(path, headers: headers)
    check(@client.response.status == status, "#{path} expected #{status}, received #{@client.response.status}")
  end

  def redirect(path)
    check(@client.response.status == 303 && URI(@client.response.location).path == path, "redirect to #{path}")
  end

  def html = Nokogiri::HTML(@client.response.body)
  def csrf = html.at_css("meta[name='csrf-token']")["content"]
  def etag = @client.response.headers.fetch("ETag")
  def sitemap = @client.response.body

  def check(condition, message)
    raise Failure, message unless condition
  end

  def export_for_chrome(name)
    root = ENV["RAILPRESS_U05_CHROME_FIXTURE"]
    return unless root && root.start_with?(Rails.root.join(".local").to_s + "/")
    FileUtils.mkdir_p(root, mode: 0o700)
    source = html.at_css("script[src*='public_measurement']")&.[]("src")
    File.write(File.join(root, "#{name}.json"), JSON.generate({
      html: @client.response.body, script: source, csp: @client.response.headers["Content-Security-Policy"]
    }))
  end
end
