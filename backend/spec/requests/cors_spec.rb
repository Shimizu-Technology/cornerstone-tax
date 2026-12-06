# frozen_string_literal: true

require "rails_helper"
require_relative "../support/env_helpers"

RSpec.describe "CORS for the shared staff entrance", type: :request do
  include EnvHelpers

  let(:client_origin) { "https://client.example.com" }
  let(:staff_origin) { "https://staff.example.com" }

  def preflight(origin)
    process :options, "/api/v1/auth/me", headers: {
      "Origin" => origin,
      "Access-Control-Request-Method" => "GET",
      "Access-Control-Request-Headers" => "authorization"
    }
  end

  around do |example|
    with_env(
      "FRONTEND_URL" => "#{client_origin}/",
      "PAYROLL_SHARED_STAFF_LOGIN_ENABLED" => "true",
      "PAYROLL_STAFF_ALLOWED_ORIGINS" => "#{staff_origin}, not-a-url, *"
    ) { example.run }
  end

  it "allows a configured PAYROLL_STAFF_ALLOWED_ORIGINS origin with credentials" do
    preflight(staff_origin)

    expect(response.headers["Access-Control-Allow-Origin"]).to eq(staff_origin)
    expect(response.headers["Access-Control-Allow-Credentials"]).to eq("true")
  end

  it "keeps allowing FRONTEND_URL" do
    preflight(client_origin)

    expect(response.headers["Access-Control-Allow-Origin"]).to eq(client_origin)
    expect(response.headers["Access-Control-Allow-Credentials"]).to eq("true")
  end

  it "adds CORS headers to actual requests from the staff origin" do
    get "/up", headers: { "Origin" => staff_origin }

    expect(response.headers["Access-Control-Allow-Origin"]).to eq(staff_origin)
    expect(response.headers["Access-Control-Allow-Credentials"]).to eq("true")
  end

  it "rejects unlisted origins" do
    preflight("https://evil.example.com")

    expect(response.headers["Access-Control-Allow-Origin"]).to be_nil
  end

  it "does not treat wildcard or malformed entries as allowed origins" do
    preflight("*")
    expect(response.headers["Access-Control-Allow-Origin"]).to be_nil

    preflight("not-a-url")
    expect(response.headers["Access-Control-Allow-Origin"]).to be_nil
  end

  it "stops allowing the staff origin when PAYROLL_STAFF_ALLOWED_ORIGINS is unset" do
    with_env("PAYROLL_STAFF_ALLOWED_ORIGINS" => nil) do
      preflight(staff_origin)
      expect(response.headers["Access-Control-Allow-Origin"]).to be_nil

      preflight(client_origin)
      expect(response.headers["Access-Control-Allow-Origin"]).to eq(client_origin)
    end
  end

  context "with shared staff login off (live behavior must not change)" do
    let(:live_origin) { "https://client.example.com" }

    around do |example|
      with_env(
        "FRONTEND_URL" => live_origin,
        "PAYROLL_SHARED_STAFF_LOGIN_ENABLED" => "false",
        "PAYROLL_STAFF_ALLOWED_ORIGINS" => staff_origin
      ) { example.run }
    end

    it "keeps allowing FRONTEND_URL" do
      preflight(live_origin)

      expect(response.headers["Access-Control-Allow-Origin"]).to eq(live_origin)
      expect(response.headers["Access-Control-Allow-Credentials"]).to eq("true")
    end

    it "rejects a pre-staged PAYROLL_STAFF_ALLOWED_ORIGINS origin" do
      preflight(staff_origin)

      expect(response.headers["Access-Control-Allow-Origin"]).to be_nil
    end

    it "rejects the staff origin when the flag is unset" do
      with_env("PAYROLL_SHARED_STAFF_LOGIN_ENABLED" => nil) do
        preflight(staff_origin)

        expect(response.headers["Access-Control-Allow-Origin"]).to be_nil
      end
    end
  end
end
