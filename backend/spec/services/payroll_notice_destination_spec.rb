# frozen_string_literal: true

require "rails_helper"

RSpec.describe PayrollNoticeDestination do
  let(:app_url) { "https://payroll.example.com" }
  let(:destination) { "https://payroll.example.com/app/agency-notices" }
  let(:memory_cache) { ActiveSupport::Cache::MemoryStore.new }

  around do |example|
    keys = %w[PAYROLL_APP_URL PAYROLL_NOTICE_ROUTING_ENABLED]
    original = keys.index_with { |k| ENV[k] }
    ENV["PAYROLL_APP_URL"] = app_url
    ENV["PAYROLL_NOTICE_ROUTING_ENABLED"] = "true"
    example.run
  ensure
    original.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
  end

  before { allow(Rails).to receive(:cache).and_return(memory_cache) }

  def stub_http(code:)
    http = instance_double(Net::HTTP)
    allow(Net::HTTP).to receive(:new).and_return(http)
    allow(http).to receive(:use_ssl=)
    allow(http).to receive(:open_timeout=)
    allow(http).to receive(:read_timeout=)
    allow(http).to receive(:request).and_return(instance_double(Net::HTTPResponse, code: code.to_s))
    http
  end

  it "enables the cue when routing is on and the Agency Notices page answers" do
    http = stub_http(code: 200)

    expect(described_class.current).to eq(enabled: true, url: destination)
    expect(http).to have_received(:request) do |request|
      expect(request.path).to eq("/app/agency-notices")
    end
  end

  it "treats a redirect to sign-in as reachable" do
    stub_http(code: 302)

    expect(described_class.current).to eq(enabled: true, url: destination)
  end

  it "strips a trailing slash from the configured address" do
    ENV["PAYROLL_APP_URL"] = "#{app_url}/"
    stub_http(code: 200)

    expect(described_class.current[:url]).to eq(destination)
  end

  it "stays off, without any network call, when routing is not turned on" do
    ENV["PAYROLL_NOTICE_ROUTING_ENABLED"] = "false"
    expect(Net::HTTP).not_to receive(:new)

    expect(described_class.current).to eq(enabled: false, url: nil)
  end

  it "stays off when routing is unset" do
    ENV.delete("PAYROLL_NOTICE_ROUTING_ENABLED")
    expect(Net::HTTP).not_to receive(:new)

    expect(described_class.current[:enabled]).to be(false)
  end

  it "stays off when the Payroll address is missing" do
    ENV.delete("PAYROLL_APP_URL")
    expect(Net::HTTP).not_to receive(:new)

    expect(described_class.current).to eq(enabled: false, url: nil)
  end

  it "rejects plain http outside local development" do
    ENV["PAYROLL_APP_URL"] = "http://payroll.example.com"
    expect(Net::HTTP).not_to receive(:new)

    expect(described_class.current[:enabled]).to be(false)
  end

  it "rejects an address carrying credentials or a query" do
    ["https://user:pw@payroll.example.com", "https://payroll.example.com?next=/x"].each do |value|
      ENV["PAYROLL_APP_URL"] = value
      expect(Net::HTTP).not_to receive(:new)

      expect(described_class.current[:enabled]).to be(false)
    end
  end

  it "rejects a malformed address" do
    ENV["PAYROLL_APP_URL"] = "https://bad host"

    expect(described_class.current[:enabled]).to be(false)
  end

  it "stays off when the page answers with an error" do
    stub_http(code: 503)

    expect(described_class.current).to eq(enabled: false, url: nil)
  end

  it "stays off when Payroll times out" do
    http = stub_http(code: 200)
    allow(http).to receive(:request).and_raise(Net::ReadTimeout)

    expect(described_class.current).to eq(enabled: false, url: nil)
  end

  it "checks the page once, then reuses the answer" do
    http = stub_http(code: 200)

    2.times { described_class.current }

    expect(http).to have_received(:request).once
  end
end
