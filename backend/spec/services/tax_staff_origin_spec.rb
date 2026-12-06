# frozen_string_literal: true

require "rails_helper"
require_relative "../support/env_helpers"

RSpec.describe TaxStaffOrigin do
  include EnvHelpers

  let(:base_env) do
    {
      "FRONTEND_URL" => "https://client.example.com/",
      "PAYROLL_SHARED_STAFF_LOGIN_ENABLED" => "true",
      "PAYROLL_STAFF_ALLOWED_ORIGINS" => "https://staff.example.com/, https://second.example.com"
    }
  end

  describe ".staff_allowed_origins" do
    it "normalizes valid HTTP(S) origins and drops blank, malformed, non-HTTP(S), wildcard, and path values" do
      raw = [
        " https://Staff.Example.com/ ", "", "not a url", "ftp://files.example.com", "*",
        "https://*.example.com", "https://staff.example.com/path", "https://staff.example.com?x=1",
        "https://staff.example.com:443", "http://localhost:5173"
      ].join(",")

      with_env("PAYROLL_STAFF_ALLOWED_ORIGINS" => raw) do
        expect(described_class.staff_allowed_origins).to eq(
          %w[https://staff.example.com http://localhost:5173]
        )
      end
    end

    it "rejects a doubled trailing slash instead of silently accepting it, and keeps the next valid entry" do
      with_env(base_env.merge("PAYROLL_STAFF_ALLOWED_ORIGINS" => "https://retired.example.com//,https://staff.example.com")) do
        expect(described_class.staff_allowed_origins).to eq(%w[https://staff.example.com])
        expect(described_class.staff_frontend_url).to eq("https://staff.example.com")
        expect(TaxRequestAuthenticator.allowed_payroll_origins).to eq(%w[https://staff.example.com])
      end
    end

    it "is empty when unset" do
      with_env("PAYROLL_STAFF_ALLOWED_ORIGINS" => nil) do
        expect(described_class.staff_allowed_origins).to eq([])
      end
    end
  end

  describe "TaxRequestAuthenticator parity" do
    it "normalizes PAYROLL_STAFF_ALLOWED_ORIGINS exactly like the CORS allow-list (no // or trailing-slash drift)" do
      raw = " https://Staff.Example.com//, https://staff.example.com/ , *, https://second.example.com "

      with_env(base_env.merge("PAYROLL_STAFF_ALLOWED_ORIGINS" => raw)) do
        expect(TaxRequestAuthenticator.allowed_payroll_origins).to eq(described_class.staff_allowed_origins)
        expect(TaxRequestAuthenticator.allowed_payroll_origins).to eq(
          %w[https://staff.example.com https://second.example.com]
        )
        expect(TaxRequestAuthenticator.shared_staff_login_enabled?).to eq(described_class.shared_staff_login_enabled?)
      end
    end
  end

  describe ".staff_frontend_url" do
    it "uses the first valid staff origin when shared staff login is enabled" do
      with_env(base_env.merge("PAYROLL_STAFF_ALLOWED_ORIGINS" => "garbage, https://staff.example.com/")) do
        expect(described_class.staff_frontend_url).to eq("https://staff.example.com")
      end
    end

    it "falls back to FRONTEND_URL when shared staff login is disabled" do
      with_env(base_env.merge("PAYROLL_SHARED_STAFF_LOGIN_ENABLED" => "false")) do
        expect(described_class.staff_frontend_url).to eq("https://client.example.com/")
      end
    end

    it "falls back to FRONTEND_URL when no valid staff origin is configured" do
      with_env(base_env.merge("PAYROLL_STAFF_ALLOWED_ORIGINS" => "*, nope")) do
        expect(described_class.staff_frontend_url).to eq("https://client.example.com/")
      end
    end

    it "defaults to localhost when neither is configured" do
      with_env("FRONTEND_URL" => nil, "PAYROLL_STAFF_ALLOWED_ORIGINS" => nil) do
        expect(described_class.staff_frontend_url).to eq("http://localhost:5173")
      end
    end
  end

  describe ".cors_allowed_origins" do
    it "combines the normalized FRONTEND_URL with every valid staff origin when the flag is on" do
      with_env(base_env) do
        expect(described_class.cors_allowed_origins).to eq(
          %w[https://client.example.com https://staff.example.com https://second.example.com]
        )
      end
    end

    it "is just FRONTEND_URL when staff origins are unset (backwards compatible)" do
      with_env(base_env.merge("PAYROLL_STAFF_ALLOWED_ORIGINS" => nil)) do
        expect(described_class.cors_allowed_origins).to eq(%w[https://client.example.com])
      end
    end

    it "is exactly the raw FRONTEND_URL when the flag is off, even with staff origins pre-staged" do
      [ "false", nil, "", "TRUE" ].each do |flag|
        with_env(base_env.merge("PAYROLL_SHARED_STAFF_LOGIN_ENABLED" => flag)) do
          expect(described_class.cors_allowed_origins).to eq([ "https://client.example.com/" ])
        end
      end
    end

    it "is empty when FRONTEND_URL is unset and the flag is off" do
      with_env("FRONTEND_URL" => nil, "PAYROLL_SHARED_STAFF_LOGIN_ENABLED" => nil,
               "PAYROLL_STAFF_ALLOWED_ORIGINS" => "https://staff.example.com") do
        expect(described_class.cors_allowed_origins).to eq([])
      end
    end
  end
end
