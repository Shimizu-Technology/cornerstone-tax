# frozen_string_literal: true

require "rails_helper"
require "openssl"

RSpec.describe ClerkAuth do
  describe ".verify" do
    let(:rsa_key) { OpenSSL::PKey::RSA.generate(2048) }
    let(:jwk) { JWT::JWK.new(rsa_key) }
    let(:jwks) { { "keys" => [jwk.export.stringify_keys] } }

    around do |example|
      original_issuer = ENV["CLERK_ISSUER"]
      ENV["CLERK_ISSUER"] = "https://tax.clerk.accounts.dev/"
      example.run
    ensure
      original_issuer.nil? ? ENV.delete("CLERK_ISSUER") : ENV["CLERK_ISSUER"] = original_issuer
    end

    before do
      allow(described_class).to receive(:fetch_jwks).and_return(jwks)
    end

    it "accepts a valid RS256 JWT whose iss matches normalized CLERK_ISSUER" do
      token = JWT.encode(
        { sub: "user_tax_1", iss: "https://tax.clerk.accounts.dev", exp: 10.minutes.from_now.to_i },
        rsa_key,
        "RS256",
        { kid: jwk.kid }
      )

      payload = described_class.verify(token)
      expect(payload).to include("sub" => "user_tax_1", "iss" => "https://tax.clerk.accounts.dev")
    end

    it "rejects a validly signed JWT whose iss does not match CLERK_ISSUER" do
      token = JWT.encode(
        { sub: "user_payroll_1", iss: "https://payroll.clerk.accounts.dev", exp: 10.minutes.from_now.to_i },
        rsa_key,
        "RS256",
        { kid: jwk.kid }
      )

      expect(described_class.verify(token)).to be_nil
    end
  end
end
