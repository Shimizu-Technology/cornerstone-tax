# frozen_string_literal: true

require "ipaddr"
require "net/http"
require "openssl"
require "resolv"
require "timeout"
require "uri"

# Where Notice Response sends an employer payroll notice (941, W-1, SSA, W-2):
# Cornerstone Payroll's Agency Notices page. The cue is shown only when staff
# have turned routing on (PAYROLL_NOTICE_ROUTING_ENABLED, set after checking
# the page with an authorized staff account) and the page answers right now.
# Anything else (off, no URL, plain http, timeout) returns disabled, so
# practice notice records and tasks never depend on Payroll being up.
class PayrollNoticeDestination
  PATH = "/app/agency-notices"
  OPEN_TIMEOUT_SECONDS = 1
  READ_TIMEOUT_SECONDS = 1
  WRITE_TIMEOUT_SECONDS = 1
  # Each phase has its own timeout, so also cap the whole probe: a slow answer
  # that took longer than this isn't cached as reachable.
  TOTAL_TIMEOUT_SECONDS = 2.0
  REACHABLE_TTL = 5.minutes
  UNREACHABLE_TTL = 1.minute

  DISABLED = { enabled: false, url: nil }.freeze

  class << self
    def current
      return DISABLED unless routing_enabled?

      url = destination_url
      return DISABLED unless url

      reachable?(url) ? { enabled: true, url: url } : DISABLED
    end

    # The validated Payroll origin (no path, query or credentials) from
    # PAYROLL_APP_URL, or nil. Other Payroll links (time handoff routes) are
    # built from this and never from the raw value.
    def app_origin
      app_origin_uri&.to_s&.chomp("/")
    end

    private

    # A fresh URI each call so callers may set a path on it.
    def app_origin_uri
      base = ENV["PAYROLL_APP_URL"].to_s.strip
      return nil if base.blank?

      base_uri = URI.parse(base)
      host = base_uri.host&.downcase
      return nil if host.blank? || base_uri.userinfo.present? || !base_uri.query.nil? || !base_uri.fragment.nil?
      return nil unless base_uri.path.blank? || base_uri.path == "/"

      scheme = base_uri.scheme&.downcase
      local_dev = scheme == "http" && Rails.env.development? && %w[localhost 127.0.0.1].include?(host)
      return nil unless scheme == "https" || local_dev
      return nil unless Rails.env.development? || public_host?(host)

      base_uri.dup
    rescue URI::InvalidURIError
      nil
    end

    def routing_enabled?
      ENV["PAYROLL_NOTICE_ROUTING_ENABLED"].to_s.strip.downcase == "true"
    end

    def destination_url
      origin = app_origin_uri
      return nil unless origin

      origin.path = PATH
      origin.to_s
    end

    # Outside development the probe runs from our server, so refuse anything
    # that points back at it or at a private network.
    def public_host?(host)
      bare = host.delete_prefix("[").delete_suffix("]")
      return false if bare == "localhost" || bare.end_with?(".localhost")

      public_ip?(bare)
    rescue IPAddr::InvalidAddressError
      true
    end

    def public_ip?(address)
      ip = IPAddr.new(address)
      ip = ip.native if ip.ipv4_mapped?
      !(ip.loopback? || ip.link_local? || ip.private? || ip.to_i.zero?)
    end

    def resolve_public_ip(hostname)
      begin
        return public_ip?(hostname) ? hostname : nil
      rescue IPAddr::InvalidAddressError
        # Hostname, not an IP literal — resolve and verify every address.
      end

      addresses = Resolv.getaddresses(hostname)
      return nil if addresses.empty?
      return nil unless addresses.all? { |addr| public_ip?(addr) }

      addresses.first
    rescue IPAddr::InvalidAddressError, Resolv::ResolvError
      nil
    end

    def reachable?(url)
      cache_key = "payroll_notice_destination/#{url}"
      cached = Rails.cache.read(cache_key)
      return cached unless cached.nil?

      probe(url).tap do |reachable|
        Rails.cache.write(cache_key, reachable, expires_in: reachable ? REACHABLE_TTL : UNREACHABLE_TTL)
      end
    end

    # The page sits behind sign-in, so any 2xx or 3xx answer (the app shell or a
    # redirect to sign-in) means the destination is up. Redirects aren't followed.
    def probe(url)
      uri = URI.parse(url)
      hostname = uri.hostname
      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      response = Timeout.timeout(TOTAL_TIMEOUT_SECONDS) do
        resolved_ip = Rails.env.development? ? nil : resolve_public_ip(hostname)
        return false if !Rails.env.development? && resolved_ip.nil?

        http = Net::HTTP.new(hostname, uri.port)
        http.ipaddr = resolved_ip if resolved_ip
        secure = uri.scheme == "https"
        http.use_ssl = secure
        http.verify_mode = OpenSSL::SSL::VERIFY_PEER if secure
        http.open_timeout = OPEN_TIMEOUT_SECONDS
        http.read_timeout = READ_TIMEOUT_SECONDS
        http.write_timeout = WRITE_TIMEOUT_SECONDS
        http.max_retries = 0

        http.request(Net::HTTP::Get.new(uri.request_uri, "Accept" => "text/html"))
      end
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at
      if elapsed > TOTAL_TIMEOUT_SECONDS
        Rails.logger.warn("PayrollNoticeDestination probe too slow")
        return false
      end

      (200..399).cover?(response.code.to_i)
    rescue Net::OpenTimeout, Net::ReadTimeout, Timeout::Error, SocketError, SystemCallError,
           Net::HTTPBadResponse, OpenSSL::SSL::SSLError, EOFError, IOError => e
      Rails.logger.warn("PayrollNoticeDestination probe failed: #{e.class}")
      false
    end
  end
end
