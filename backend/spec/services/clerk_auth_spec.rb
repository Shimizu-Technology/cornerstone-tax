# frozen_string_literal: true

require "rails_helper"
require "openssl"

RSpec.describe ClerkAuth do
  describe ".configured_issuer" do
    around do |example|
      original_issuer = ENV["CLERK_ISSUER"]
      original_jwks = ENV["CLERK_JWKS_URL"]
      example.run
    ensure
      original_issuer.nil? ? ENV.delete("CLERK_ISSUER") : ENV["CLERK_ISSUER"] = original_issuer
      original_jwks.nil? ? ENV.delete("CLERK_JWKS_URL") : ENV["CLERK_JWKS_URL"] = original_jwks
    end

    it "derives issuer from a standard CLERK_JWKS_URL when CLERK_ISSUER is unset" do
      ENV.delete("CLERK_ISSUER")
      ENV["CLERK_JWKS_URL"] = "https://tax.clerk.accounts.dev/.well-known/jwks.json"

      expect(described_class.configured_issuer).to eq("https://tax.clerk.accounts.dev")
    end

    it "logs a warning and returns nil when CLERK_JWKS_URL cannot derive an issuer" do
      ENV.delete("CLERK_ISSUER")
      ENV["CLERK_JWKS_URL"] = "https://tax.clerk.accounts.dev/custom/jwks.json?v=1"
      allow(Rails.logger).to receive(:warn)

      expect(described_class.configured_issuer).to be_nil
      expect(Rails.logger).to have_received(:warn).with(/set CLERK_ISSUER explicitly/)
    end
  end

  describe ".verify" do
    let(:rsa_key) { OpenSSL::PKey::RSA.generate(2048) }
    let(:jwk) { JWT::JWK.new(rsa_key) }
    let(:jwks) { { "keys" => [ jwk.export.stringify_keys ] } }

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
