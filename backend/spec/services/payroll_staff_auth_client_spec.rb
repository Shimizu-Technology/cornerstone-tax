# frozen_string_literal: true

require "rails_helper"

RSpec.describe PayrollStaffAuthClient do
  let(:payroll_base_url) { "https://payroll-api.example.com" }
  let(:payroll_issuer) { "https://payroll.clerk.accounts.dev" }
  let(:shared_secret) { "s" * 40 }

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

    result = described_class.verify(token: "jwt-token", origin: "https://tax.example.com")

    expect(result).to be_authorized
    expect(result.issuer).to eq(payroll_issuer)
    expect(result.clerk_id).to eq("user_payroll_123")
    expect(result.tax_role).to eq("admin")
    expect(result.tax_user_id).to eq(77)
    expect(result.mfa_verified).to eq(true)

    expect(http).to have_received(:request) do |req|
      expect(req["X-Shared-Secret"]).to eq(shared_secret)
      expect(req["Content-Type"]).to eq("application/json")
      expect(JSON.parse(req.body)).to eq("token" => "jwt-token", "origin" => "https://tax.example.com")
    end
  end

  it "fails closed when shared secret is shorter than 32 bytes" do
    ENV["TAX_STAFF_AUTH_SHARED_SECRET"] = "too-short"
    result = described_class.verify(token: "jwt-token")

    expect(result).not_to be_authorized
    expect(result.status).to eq(:service_unavailable)
    expect(result.code).to eq("verification_not_configured")
  end

  it "fails closed when PAYROLL_API_BASE_URL is missing" do
    ENV.delete("PAYROLL_API_BASE_URL")
    result = described_class.verify(token: "jwt-token")

    expect(result).not_to be_authorized
    expect(result.status).to eq(:service_unavailable)
    expect(result.code).to eq("verification_not_configured")
  end

  it "rejects plain http:// PAYROLL_API_BASE_URL before opening any HTTP connection" do
    ENV["PAYROLL_API_BASE_URL"] = "http://payroll-api.example.com"
    expect(Net::HTTP).not_to receive(:new)

    result = described_class.verify(token: "jwt-token")

    expect(result).not_to be_authorized
    expect(result.status).to eq(:service_unavailable)
    expect(result.code).to eq("verification_not_configured")

    ENV["PAYROLL_API_BASE_URL"] = "http://localhost:3000"
    local_result = described_class.verify(token: "jwt-token")
    expect(local_result).not_to be_authorized
    expect(local_result.status).to eq(:service_unavailable)
    expect(local_result.code).to eq("verification_not_configured")
  end

  it "fails closed on network timeouts" do
    http = instance_double(Net::HTTP)
    allow(Net::HTTP).to receive(:new).and_return(http)
    allow(http).to receive(:use_ssl=)
    allow(http).to receive(:open_timeout=)
    allow(http).to receive(:read_timeout=)
    allow(http).to receive(:request).and_raise(Net::ReadTimeout)

    result = described_class.verify(token: "jwt-token")

    expect(result).not_to be_authorized
    expect(result.status).to eq(:service_unavailable)
    expect(result.code).to eq("payroll_verification_unavailable")
  end

  it "fails closed on malformed JSON" do
    stub_http_response(code: 200, body: "not-json")

    result = described_class.verify(token: "jwt-token")

    expect(result).not_to be_authorized
    expect(result.status).to eq(:service_unavailable)
    expect(result.code).to eq("invalid_verification_response")
  end

  it "propagates denial status and code on 403 responses" do
    stub_http_response(
      code: 403,
      body: { authorized: false, code: "mfa_enrollment_required", error: "Enroll in MFA first" }
    )

    result = described_class.verify(token: "jwt-token")

    expect(result).not_to be_authorized
    expect(result.status).to eq(:forbidden)
    expect(result.code).to eq("mfa_enrollment_required")
    expect(result.error).to eq("Enroll in MFA first")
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

    result = described_class.verify(token: "jwt-token")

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

    result = described_class.verify(token: "jwt-token")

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
    expect(described_class.verify(token: "jwt-token")).not_to be_authorized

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
    expect(described_class.verify(token: "jwt-token")).not_to be_authorized
  end
end
