# frozen_string_literal: true

require "rails_helper"

RSpec.describe PayrollStaffAuthClient do
  let(:payroll_base_url) { "https://payroll-api.example.com" }
  let(:payroll_issuer) { "https://payroll.clerk.accounts.dev" }
  let(:shared_secret) { "s" * 40 }
  let(:origin) { "https://tax.example.com" }

  around do |example|
    original = {
      "PAYROLL_API_BASE_URL" => ENV["PAYROLL_API_BASE_URL"],
      "PAYROLL_CLERK_ISSUER" => ENV["PAYROLL_CLERK_ISSUER"],
      "TAX_STAFF_AUTH_SHARED_SECRET" => ENV["TAX_STAFF_AUTH_SHARED_SECRET"]
    }
    ENV["PAYROLL_API_BASE_URL"] = payroll_base_url
    ENV["PAYROLL_CLERK_ISSUER"] = payroll_issuer
    ENV["TAX_STAFF_AUTH_SHARED_SECRET"] = shared_secret
    example.run
  ensure
    original.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
  end

  def stub_http_response(code:, body:)
    response = instance_double(Net::HTTPResponse, code: code.to_s, body: body.is_a?(String) ? body : JSON.generate(body))
    http = instance_double(Net::HTTP)
    allow(Net::HTTP).to receive(:new).and_return(http)
    allow(http).to receive(:use_ssl=)
    allow(http).to receive(:open_timeout=)
    allow(http).to receive(:read_timeout=)
    allow(http).to receive(:write_timeout=)
    allow(http).to receive(:request).and_return(response)
    http
  end

  it "authorizes a valid 200 verification payload and sends X-Shared-Secret and origin" do
    http = stub_http_response(
      code: 200,
      body: {
        authorized: true,
        issuer: "#{payroll_issuer}/",
        clerk_id: "user_payroll_123",
        payroll_user_id: 55,
        organization_id: 1,
        grant_id: 9,
        tax_role: "admin",
        tax_user_id: 77,
        email: "staff@example.com",
        name: "Alex Tax",
        mfa_verified: true
      }
    )

    result = described_class.verify(token: "jwt-token", origin: origin)

    expect(result).to be_authorized
    expect(result.issuer).to eq(payroll_issuer)
    expect(result.clerk_id).to eq("user_payroll_123")
    expect(result.payroll_user_id).to eq(55)
    expect(result.grant_id).to eq(9)
    expect(result.tax_role).to eq("admin")
    expect(result.tax_user_id).to eq(77)
    expect(result.mfa_verified).to eq(true)

    expect(http).to have_received(:request) do |req|
      expect(req["X-Shared-Secret"]).to eq(shared_secret)
      expect(req["Content-Type"]).to eq("application/json")
      expect(JSON.parse(req.body)).to eq("token" => "jwt-token", "origin" => origin)
    end
  end

  it "fails locally with 403 origin_required when origin is blank" do
    expect(Net::HTTP).not_to receive(:new)

    result = described_class.verify(token: "jwt-token", origin: "  ")

    expect(result).not_to be_authorized
    expect(result.status).to eq(:forbidden)
    expect(result.code).to eq("origin_required")
    expect(result.error).to eq(described_class::DENIAL_MESSAGES["origin_required"])
  end

  it "fails closed when shared secret is shorter than 32 bytes" do
    ENV["TAX_STAFF_AUTH_SHARED_SECRET"] = "too-short"
    result = described_class.verify(token: "jwt-token", origin: origin)

    expect(result).not_to be_authorized
    expect(result.status).to eq(:service_unavailable)
    expect(result.code).to eq("verification_not_configured")
  end

  it "fails closed when PAYROLL_API_BASE_URL is missing" do
    ENV.delete("PAYROLL_API_BASE_URL")
    result = described_class.verify(token: "jwt-token", origin: origin)

    expect(result).not_to be_authorized
    expect(result.status).to eq(:service_unavailable)
    expect(result.code).to eq("verification_not_configured")
  end

  it "rejects plain http:// PAYROLL_API_BASE_URL before opening any HTTP connection" do
    ENV["PAYROLL_API_BASE_URL"] = "http://payroll-api.example.com"
    expect(Net::HTTP).not_to receive(:new)

    result = described_class.verify(token: "jwt-token", origin: origin)

    expect(result).not_to be_authorized
    expect(result.status).to eq(:service_unavailable)
    expect(result.code).to eq("verification_not_configured")

    ENV["PAYROLL_API_BASE_URL"] = "http://localhost:3000"
    local_result = described_class.verify(token: "jwt-token", origin: origin)
    expect(local_result).not_to be_authorized
    expect(local_result.status).to eq(:service_unavailable)
    expect(local_result.code).to eq("verification_not_configured")
  end

  it "fails closed on network timeouts and transport errors" do
    [
      Net::ReadTimeout,
      Net::WriteTimeout,
      Errno::ETIMEDOUT,
      Errno::ENETUNREACH,
      Errno::EPIPE,
      Errno::ECONNABORTED,
      Net::HTTPBadResponse
    ].each do |error_class|
      http = instance_double(Net::HTTP)
      allow(Net::HTTP).to receive(:new).and_return(http)
      allow(http).to receive(:use_ssl=)
      allow(http).to receive(:open_timeout=)
      allow(http).to receive(:read_timeout=)
      allow(http).to receive(:write_timeout=)
      allow(http).to receive(:request).and_raise(error_class)

      result = described_class.verify(token: "jwt-token", origin: origin)

      expect(result).not_to be_authorized
      expect(result.status).to eq(:service_unavailable)
      expect(result.code).to eq("payroll_verification_unavailable")
      expect(http).to have_received(:write_timeout=).with(described_class::WRITE_TIMEOUT_SECONDS)
    end
  end

  it "fails closed on malformed JSON" do
    stub_http_response(code: 200, body: "not-json")

    result = described_class.verify(token: "jwt-token", origin: origin)

    expect(result).not_to be_authorized
    expect(result.status).to eq(:service_unavailable)
    expect(result.code).to eq("invalid_verification_response")
  end

  it "uses Tax-owned denial messages for known 403 codes without leaking Payroll wording" do
    stub_http_response(
      code: 403,
      body: { authorized: false, code: "mfa_enrollment_required", error: "Internal Payroll MFA prompt text" }
    )

    result = described_class.verify(token: "jwt-token", origin: origin)

    expect(result).not_to be_authorized
    expect(result.status).to eq(:forbidden)
    expect(result.code).to eq("mfa_enrollment_required")
    expect(result.error).to eq(described_class::DENIAL_MESSAGES["mfa_enrollment_required"])
    expect(result.error).not_to include("Internal Payroll")
  end

  it "maps Payroll 403 feature_disabled to 403 shared_staff_login_disabled with a Tax-owned message" do
    stub_http_response(
      code: 403,
      body: { authorized: false, code: "feature_disabled", error: "Organization tax_staff_shared_login_enabled is false" }
    )

    result = described_class.verify(token: "jwt-token", origin: origin)

    expect(result).not_to be_authorized
    expect(result.status).to eq(:forbidden)
    expect(result.code).to eq("shared_staff_login_disabled")
    expect(result.error).to eq(described_class::DENIAL_MESSAGES["shared_staff_login_disabled"])
    expect(result.error).not_to include("tax_staff_shared_login_enabled")
  end

  it "maps Payroll 503 verification_unavailable to 503 payroll_verification_unavailable" do
    stub_http_response(
      code: 503,
      body: { authorized: false, code: "verification_unavailable", error: "Upstream Clerk timeout" }
    )

    result = described_class.verify(token: "jwt-token", origin: origin)

    expect(result).not_to be_authorized
    expect(result.status).to eq(:service_unavailable)
    expect(result.code).to eq("payroll_verification_unavailable")
    expect(result.error).to eq(described_class::GENERIC_UNAVAILABLE_MESSAGE)
    expect(result.error).not_to include("Upstream Clerk")
  end

  it "maps invalid_shared_secret to 503 verification_not_configured without leaking internal wording" do
    stub_http_response(
      code: 401,
      body: { authorized: false, code: "invalid_shared_secret", error: "Invalid shared secret" }
    )

    result = described_class.verify(token: "jwt-token", origin: origin)

    expect(result).not_to be_authorized
    expect(result.status).to eq(:service_unavailable)
    expect(result.code).to eq("verification_not_configured")
    expect(result.error).to eq(described_class::GENERIC_CONFIG_ERROR_MESSAGE)
    expect(result.error).not_to include("Invalid shared secret")
  end

  it "maps allowed_origins_not_configured to 503 verification_not_configured without leaking internal wording" do
    stub_http_response(
      code: 503,
      body: { authorized: false, code: "allowed_origins_not_configured", error: "PAYROLL_ALLOWED_ORIGINS is empty" }
    )

    result = described_class.verify(token: "jwt-token", origin: origin)

    expect(result).not_to be_authorized
    expect(result.status).to eq(:service_unavailable)
    expect(result.code).to eq("verification_not_configured")
    expect(result.error).to eq(described_class::GENERIC_CONFIG_ERROR_MESSAGE)
    expect(result.error).not_to include("PAYROLL_ALLOWED_ORIGINS")
  end

  it "maps unexpected 401 and 5xx errors to 503 verification_not_configured and uses generic fallback for unknown 403 codes" do
    stub_http_response(
      code: 401,
      body: { authorized: false, code: "unexpected_s2s_error", error: "Upstream secret header failed" }
    )
    unexpected_401 = described_class.verify(token: "jwt-token", origin: origin)
    expect(unexpected_401.status).to eq(:service_unavailable)
    expect(unexpected_401.code).to eq("verification_not_configured")
    expect(unexpected_401.error).not_to include("Upstream secret")

    stub_http_response(
      code: 500,
      body: { error: "PG::ConnectionBad stack detail" }
    )
    server_err = described_class.verify(token: "jwt-token", origin: origin)
    expect(server_err.status).to eq(:service_unavailable)
    expect(server_err.code).to eq("verification_not_configured")
    expect(server_err.error).not_to include("PG::ConnectionBad")

    stub_http_response(
      code: 403,
      body: { authorized: false, code: "some_internal_payroll_code", error: "Internal Payroll debug string" }
    )
    unknown_403 = described_class.verify(token: "jwt-token", origin: origin)
    expect(unknown_403.status).to eq(:forbidden)
    expect(unknown_403.code).to eq("access_denied")
    expect(unknown_403.error).to eq(described_class::GENERIC_DENIAL_MESSAGE)
    expect(unknown_403.error).not_to include("Internal Payroll")
  end

  it "maps known 401 invalid_token and invalid_identity with a Tax-owned message" do
    stub_http_response(
      code: 401,
      body: { authorized: false, code: "invalid_token", error: "Raw JWT verify error" }
    )

    result = described_class.verify(token: "jwt-token", origin: origin)

    expect(result.status).to eq(:unauthorized)
    expect(result.code).to eq("invalid_token")
    expect(result.error).to eq(described_class::DENIAL_MESSAGES["invalid_token"])
    expect(result.error).not_to include("Raw JWT")

    stub_http_response(
      code: 401,
      body: { authorized: false, code: "invalid_identity", error: "Missing Clerk subject claim" }
    )

    identity_result = described_class.verify(token: "jwt-token", origin: origin)

    expect(identity_result.status).to eq(:unauthorized)
    expect(identity_result.code).to eq("invalid_token")
    expect(identity_result.error).to eq(described_class::DENIAL_MESSAGES["invalid_token"])
    expect(identity_result.error).not_to include("Missing Clerk subject")
  end

  it "fails closed when 200 response omits mfa_verified=true" do
    stub_http_response(
      code: 200,
      body: {
        authorized: true,
        issuer: payroll_issuer,
        clerk_id: "user_payroll_123",
        tax_role: "employee",
        mfa_verified: false
      }
    )

    result = described_class.verify(token: "jwt-token", origin: origin)

    expect(result).not_to be_authorized
    expect(result.status).to eq(:forbidden)
    expect(result.code).to eq("mfa_required")
  end

  it "fails closed when 200 response issuer mismatches PAYROLL_CLERK_ISSUER" do
    stub_http_response(
      code: 200,
      body: {
        authorized: true,
        issuer: "https://other.clerk.accounts.dev",
        clerk_id: "user_payroll_123",
        tax_role: "employee",
        mfa_verified: true
      }
    )

    result = described_class.verify(token: "jwt-token", origin: origin)

    expect(result).not_to be_authorized
    expect(result.status).to eq(:unauthorized)
    expect(result.code).to eq("invalid_issuer")
  end

  it "fails closed when 200 response has pending clerk_id or invalid tax_role" do
    stub_http_response(
      code: 200,
      body: {
        authorized: true,
        issuer: payroll_issuer,
        clerk_id: "pending_123",
        tax_role: "admin",
        mfa_verified: true
      }
    )
    expect(described_class.verify(token: "jwt-token", origin: origin)).not_to be_authorized

    stub_http_response(
      code: 200,
      body: {
        authorized: true,
        issuer: payroll_issuer,
        clerk_id: "user_payroll_123",
        tax_role: "client",
        mfa_verified: true
      }
    )
    expect(described_class.verify(token: "jwt-token", origin: origin)).not_to be_authorized

    stub_http_response(
      code: 200,
      body: {
        authorized: true,
        issuer: payroll_issuer,
        clerk_id: "payroll_only_forged_1",
        tax_role: "employee",
        mfa_verified: true
      }
    )
    sentinel_result = described_class.verify(token: "jwt-token", origin: origin)
    expect(sentinel_result).not_to be_authorized
    expect(sentinel_result.code).to eq("payroll_account_unbound")
  end

  it "accepts an independently valid Tax grant when the user has no Payroll application role" do
    stub_http_response(
      code: 200,
      body: {
        authorized: true,
        mfa_verified: true,
        issuer: payroll_issuer,
        clerk_id: "user_payroll_tax_only",
        payroll_user_id: 88,
        payroll_role: nil,
        tax_role: "employee",
        tax_user_id: 19
      }
    )

    result = described_class.verify(token: "jwt-token", origin: origin)

    expect(result).to be_authorized
    expect(result.status).to eq(:ok)
    expect(result.clerk_id).to eq("user_payroll_tax_only")
    expect(result.tax_role).to eq("employee")
    expect(result.tax_user_id).to eq(19)
  end

  it "fails closed when 200 response includes an invalid grant_id" do
    [ "not-an-int", 0, -4 ].each do |bad_grant_id|
      stub_http_response(
        code: 200,
        body: {
          authorized: true,
          mfa_verified: true,
          issuer: payroll_issuer,
          clerk_id: "user_payroll_123",
          payroll_user_id: 55,
          grant_id: bad_grant_id,
          tax_role: "employee",
          tax_user_id: 19
        }
      )

      result = described_class.verify(token: "jwt-token", origin: origin)

      expect(result).not_to be_authorized
      expect(result.status).to eq(:service_unavailable)
      expect(result.code).to eq("invalid_verification_response")
    end
  end
end
