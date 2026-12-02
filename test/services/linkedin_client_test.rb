# frozen_string_literal: true

require "test_helper"
require "jwt"

class LinkedinClientTest < ActiveSupport::TestCase
  setup do
    @application = "fixture-client"
    @now = 1_800_000_000
    @nonce = "fixture-nonce"
    @key = OpenSSL::PKey::RSA.generate(2048)
    public_jwk = JWT::JWK.new(@key.public_key, kid: "fixture").export.transform_keys(&:to_s)
    @keys = { "keys" => [ public_jwk ] }
    @client = Identity::Linkedin::Client.new
  end

  test "valid signed identity keeps missing and unverified email separate from the subject" do
    verified = verify(signed({ "email" => "fixture@example.invalid", "email_verified" => true }))
    assert_equal "provider-fixture", verified.subject
    assert_equal "fixture@example.invalid", verified.verified_email
    assert_nil verify(signed({ "email" => "fixture@example.invalid", "email_verified" => false })).verified_email
    assert_nil verify(signed).picture
  end

  test "wrong nonce issuer audience lifetime and key are refused" do
    [
      { "nonce" => "different" }, { "iss" => "https://example.invalid/oauth" },
      { "aud" => "another-client" }, { "exp" => @now }, { "iat" => @now - 500 }
    ].each do |changed|
      assert_raises(Membership::Invalid) { verify(signed(changed)) }
    end
    assert_raises(Membership::Invalid) { verify(signed({}, key: OpenSSL::PKey::RSA.generate(2048))) }
  end

  test "uses S256 only for a configured capable web app" do
    settings = { "client_id" => @application, "callback" => "https://fixture.invalid/login/members/linkedin/callback" }
    plain = @client.authorization(settings, state: "fixture-state", nonce: @nonce, verifier: nil, email: false)
    fields = URI.decode_www_form(URI(plain).query).to_h
    assert_equal "openid profile", fields.fetch("scope")
    assert_equal @nonce, fields.fetch("nonce")
    assert_not fields.key?("code_challenge")
    pkce = @client.authorization(settings, state: "fixture-state", nonce: @nonce, verifier: "fixture-verifier", email: true)
    fields = URI.decode_www_form(URI(pkce).query).to_h
    assert_equal "S256", fields.fetch("code_challenge_method")
    assert_equal "openid profile email", fields.fetch("scope")
  end

  test "missing nonce fails strict verification and also fails when explicitly requested in the web-email profile" do
    strict_token = signed({}, omit_nonce: true)
    assert_raises(Membership::Invalid) { verify(strict_token) }
    profile = Identity::Linkedin::Settings::WEB_EMAIL
    assert_raises(Membership::Invalid) { verify(strict_token, profile: profile) }
    assert_raises(Membership::Invalid) { verify(signed({ "nonce" => "different" }), profile: profile) }
    assert_raises(Membership::Invalid) { verify(signed, profile: profile, nonce: nil) }
    assert_equal "provider-fixture", verify(strict_token, profile: profile, nonce: nil).subject
    assert_raises(Membership::Invalid) do
      verify(signed({ "iss" => "https://www.linkedin.com" }, omit_nonce: true), profile: profile, nonce: nil)
    end
  end

  test "optional UserInfo can supply only a verified mailbox for the exact signed subject" do
    claims = Identity::Linkedin::Client::Claims.new(subject: "subject-1", verified_email: nil, picture: nil)
    transport = Object.new
    result = { "sub" => "subject-1", "email" => "user@example.invalid", "email_verified" => true }
    transport.define_singleton_method(:request) do |url, bearer:|
      raise "unexpected fixture request" unless url == Identity::Linkedin::Client::USERINFO && bearer == "synthetic-bearer"
      result
    end
    client = Identity::Linkedin::Client.new(userinfo_transport: transport)
    token = { "access_token" => "synthetic-bearer" }
    assert_equal "user@example.invalid", client.send(:verified_userinfo, claims, token).verified_email
    result["email_verified"] = false
    assert_nil client.send(:verified_userinfo, claims, token).verified_email
    result["sub"] = "another-subject"
    assert_raises(Membership::Invalid) { client.send(:verified_userinfo, claims, token) }
  end

  private

  def signed(changed = {}, key: @key, omit_nonce: false)
    base = { "iss" => Identity::Linkedin::Client::ISSUER, "sub" => "provider-fixture", "aud" => @application,
      "nonce" => @nonce, "iat" => @now - 1, "exp" => @now + 120 }
    base.delete("nonce") if omit_nonce
    JWT.encode(base.merge(changed), key, "RS256", kid: "fixture")
  end

  def verify(token, nonce: @nonce, profile: Identity::Linkedin::Settings::STRICT)
    @client.validate(token, @keys, client_id: @application, nonce: nonce, now: @now, profile: profile)
  end
end
