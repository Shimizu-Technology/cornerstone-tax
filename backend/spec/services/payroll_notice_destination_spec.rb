# frozen_string_literal: true

require "rails_helper"

RSpec.describe PayrollNoticeDestination do
  include ActiveSupport::Testing::TimeHelpers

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

  before do
    allow(Rails).to receive(:cache).and_return(memory_cache)
    allow(Resolv).to receive(:getaddresses).and_return([ "203.0.113.10" ])
  end

  def stub_http(code:)
    http = instance_double(Net::HTTP)
    allow(Net::HTTP).to receive(:new).and_return(http)
    allow(http).to receive(:ipaddr=)
    allow(http).to receive(:use_ssl=)
    allow(http).to receive(:verify_mode=)
    allow(http).to receive(:open_timeout=)
    allow(http).to receive(:read_timeout=)
    allow(http).to receive(:write_timeout=)
    allow(http).to receive(:max_retries=)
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

  it "probes with certificate checks on, bounded timeouts and no retries" do
    http = stub_http(code: 200)

    described_class.current

    expect(http).to have_received(:use_ssl=).with(true)
    expect(http).to have_received(:verify_mode=).with(OpenSSL::SSL::VERIFY_PEER)
    expect(http).to have_received(:open_timeout=).with(described_class::OPEN_TIMEOUT_SECONDS)
    expect(http).to have_received(:read_timeout=).with(described_class::READ_TIMEOUT_SECONDS)
    expect(http).to have_received(:write_timeout=).with(described_class::WRITE_TIMEOUT_SECONDS)
    expect(http).to have_received(:max_retries=).with(0)
  end

  it "keeps each phase and the whole probe within about two seconds" do
    expect(described_class::OPEN_TIMEOUT_SECONDS).to eq(1)
    expect(described_class::READ_TIMEOUT_SECONDS).to eq(1)
    expect(described_class::WRITE_TIMEOUT_SECONDS).to eq(1)
    expect(described_class::TOTAL_TIMEOUT_SECONDS).to eq(2.0)
  end

  it "stays off, and is cached as unreachable, when the answer takes longer than the total deadline" do
    http = stub_http(code: 200)
    clock = [100.0, 102.5].each
    allow(Process).to receive(:clock_gettime).and_call_original
    allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC) { clock.next }

    expect(described_class.current).to eq(enabled: false, url: nil)
    expect(memory_cache.read("payroll_notice_destination/#{destination}")).to be(false)
    expect(http).to have_received(:request).once
  end

  it "accepts an answer that lands exactly on the total deadline" do
    stub_http(code: 200)
    clock = [100.0, 102.0].each
    allow(Process).to receive(:clock_gettime).and_call_original
    allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC) { clock.next }

    expect(described_class.current[:enabled]).to be(true)
  end

  it "does not follow a redirect" do
    http = stub_http(code: 301)

    described_class.current

    expect(http).to have_received(:request).once
  end

  it "treats the whole 200-399 range as reachable" do
    [200, 204, 399].each do |code|
      memory_cache.clear
      stub_http(code: code)

      expect(described_class.current[:enabled]).to be(true), "expected #{code} to be reachable"
    end
  end

  it "stays off for a zero, informational or error status" do
    [0, 100, 101, 199, 400, 404, 500].each do |code|
      memory_cache.clear
      stub_http(code: code)

      expect(described_class.current).to eq(enabled: false, url: nil), "expected #{code} to be unreachable"
    end
  end

  it "rejects an address that already carries a path, so the page path is never doubled" do
    ["https://payroll.example.com/app", "https://payroll.example.com/app/agency-notices",
     "https://payroll.example.com//", "https://payroll.example.com/x/"].each do |value|
      ENV["PAYROLL_APP_URL"] = value
      expect(Net::HTTP).not_to receive(:new)

      expect(described_class.current).to eq(enabled: false, url: nil), "expected #{value} to be rejected"
    end
  end

  it "rejects an address with a fragment" do
    ENV["PAYROLL_APP_URL"] = "https://payroll.example.com#section"
    expect(Net::HTTP).not_to receive(:new)

    expect(described_class.current[:enabled]).to be(false)
  end

  it "keeps a non-default port in the destination" do
    ENV["PAYROLL_APP_URL"] = "https://payroll.example.com:8443"
    stub_http(code: 200)

    expect(described_class.current[:url]).to eq("https://payroll.example.com:8443/app/agency-notices")
  end

  describe "private and loopback hosts" do
    %w[
      https://127.0.0.1 https://127.1.2.3 https://[::1] https://localhost https://app.localhost
      https://10.0.0.5 https://172.16.4.2 https://192.168.1.10 https://169.254.169.254
      https://[fe80::1] https://[fd00::1] https://0.0.0.0
    ].each do |value|
      it "is refused outside development: #{value}" do
        ENV["PAYROLL_APP_URL"] = value
        expect(Net::HTTP).not_to receive(:new)

        expect(described_class.current).to eq(enabled: false, url: nil)
      end
    end

    it "still accepts a public IP address" do
      ENV["PAYROLL_APP_URL"] = "https://203.0.113.10"
      stub_http(code: 200)

      expect(described_class.current[:url]).to eq("https://203.0.113.10/app/agency-notices")
    end
  end

  describe "local development" do
    before { allow(Rails.env).to receive(:development?).and_return(true) }

    it "allows plain http to localhost" do
      ENV["PAYROLL_APP_URL"] = "http://localhost:5174"
      http = stub_http(code: 200)

      expect(described_class.current).to eq(enabled: true, url: "http://localhost:5174/app/agency-notices")
      expect(http).to have_received(:use_ssl=).with(false)
      expect(http).not_to have_received(:verify_mode=)
    end

    it "allows plain http to 127.0.0.1" do
      ENV["PAYROLL_APP_URL"] = "http://127.0.0.1:5174"
      stub_http(code: 200)

      expect(described_class.current[:enabled]).to be(true)
    end

    it "still rejects plain http to any other host" do
      ENV["PAYROLL_APP_URL"] = "http://payroll.example.com"
      expect(Net::HTTP).not_to receive(:new)

      expect(described_class.current[:enabled]).to be(false)
    end
  end

  describe "caching" do
    it "writes the reachable answer with the 5 minute expiry and the unreachable one with 1 minute" do
      allow(memory_cache).to receive(:write).and_call_original

      stub_http(code: 200)
      described_class.current
      expect(memory_cache).to have_received(:write)
        .with("payroll_notice_destination/#{destination}", true, expires_in: 5.minutes)

      memory_cache.clear
      stub_http(code: 503)
      described_class.current
      expect(memory_cache).to have_received(:write)
        .with("payroll_notice_destination/#{destination}", false, expires_in: 1.minute)
    end

    it "checks an unreachable page again after a minute, and recovers" do
      http = stub_http(code: 503)

      travel_to(Time.current) do
        expect(described_class.current[:enabled]).to be(false)
        described_class.current
        expect(http).to have_received(:request).once

        travel 61.seconds
        allow(http).to receive(:request).and_return(instance_double(Net::HTTPResponse, code: "200"))

        expect(described_class.current[:enabled]).to be(true)
      end
    end

    it "keeps a reachable answer past a minute" do
      http = stub_http(code: 200)

      travel_to(Time.current) do
        described_class.current
        travel 61.seconds
        described_class.current
      end

      expect(http).to have_received(:request).once
    end
  end

  describe "in-flight deadline and IPv4-mapped IPv6 rejection" do
    it "rejects IPv4-mapped IPv6 loopback/link-local literals outside development" do
      %w[https://[::ffff:127.0.0.1] https://[::ffff:169.254.169.254]].each do |bad_url|
        ENV["PAYROLL_APP_URL"] = bad_url
        expect(Net::HTTP).not_to receive(:new)
        expect(described_class.current).to eq(enabled: false, url: nil)
      end
    end

    it "enforces TOTAL_TIMEOUT_SECONDS in-flight via Timeout.timeout" do
      allow(Timeout).to receive(:timeout).with(described_class::TOTAL_TIMEOUT_SECONDS).and_raise(Timeout::Error)
      stub_http(code: 200)

      expect(described_class.current).to eq(enabled: false, url: nil)
    end

    it "rejects hostnames resolving to private or loopback addresses before connecting" do
      %w[10.0.0.5 127.0.0.1 ::1 ::ffff:169.254.169.254].each do |addr|
        memory_cache.clear
        allow(Resolv).to receive(:getaddresses).with("payroll.example.com").and_return([ addr ])
        expect(Net::HTTP).not_to receive(:new)

        expect(described_class.current).to eq(enabled: false, url: nil)
      end
    end

    it "rejects mixed public/private DNS results, empty lookups, and resolver errors" do
      [ [ "203.0.113.10", "10.0.0.5" ], [] ].each do |addrs|
        memory_cache.clear
        allow(Resolv).to receive(:getaddresses).with("payroll.example.com").and_return(addrs)
        expect(Net::HTTP).not_to receive(:new)

        expect(described_class.current).to eq(enabled: false, url: nil)
      end

      memory_cache.clear
      allow(Resolv).to receive(:getaddresses).with("payroll.example.com").and_raise(Resolv::ResolvError)
      expect(Net::HTTP).not_to receive(:new)

      expect(described_class.current).to eq(enabled: false, url: nil)
    end

    it "pins the resolved public IP on Net::HTTP while preserving hostname TLS verification" do
      http = stub_http(code: 200)

      expect(described_class.current).to eq(enabled: true, url: destination)
      expect(Net::HTTP).to have_received(:new).with("payroll.example.com", 443)
      expect(http).to have_received(:ipaddr=).with("203.0.113.10")
      expect(http).to have_received(:verify_mode=).with(OpenSSL::SSL::VERIFY_PEER)
    end

    it "passes bracket-free IPv6 literals to Net::HTTP while returning the bracketed link" do
      ENV["PAYROLL_APP_URL"] = "https://[2606:4700:4700::1111]"
      http = stub_http(code: 200)

      expect(described_class.current).to eq(enabled: true, url: "https://[2606:4700:4700::1111]/app/agency-notices")
      expect(Net::HTTP).to have_received(:new).with("2606:4700:4700::1111", 443)
      expect(http).to have_received(:ipaddr=).with("2606:4700:4700::1111")
    end
  end
end
