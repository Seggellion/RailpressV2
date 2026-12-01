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

  private

  def signed(changed = {}, key: @key)
    base = { "iss" => Identity::Linkedin::Client::ISSUER, "sub" => "provider-fixture", "aud" => @application,
      "nonce" => @nonce, "iat" => @now - 1, "exp" => @now + 120 }
    JWT.encode(base.merge(changed), key, "RS256", kid: "fixture")
  end

  def verify(token)
    @client.validate(token, @keys, client_id: @application, nonce: @nonce, now: @now)
  end
end
