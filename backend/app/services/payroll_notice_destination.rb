# frozen_string_literal: true

require "net/http"
require "uri"

# Where Notice Response sends an employer payroll notice (941, W-1, SSA, W-2):
# Cornerstone Payroll's Agency Notices page. The cue is shown only when staff
# have turned routing on (PAYROLL_NOTICE_ROUTING_ENABLED, set after checking
# the page with an authorized staff account) and the page answers right now.
# Anything else (off, no URL, plain http, timeout) returns disabled, so
# practice notice records and tasks never depend on Payroll being up.
class PayrollNoticeDestination
  PATH = "/app/agency-notices"
  OPEN_TIMEOUT_SECONDS = 2
  READ_TIMEOUT_SECONDS = 2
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

    private

    def routing_enabled?
      ENV["PAYROLL_NOTICE_ROUTING_ENABLED"].to_s.strip.downcase == "true"
    end

    def destination_url
      base = ENV["PAYROLL_APP_URL"].to_s.strip.sub(%r{/+\z}, "")
      return nil if base.blank?

      uri = URI.parse("#{base}#{PATH}")
      host = uri.host&.downcase
      return nil if host.blank? || uri.userinfo.present? || uri.query.present? || uri.fragment.present?

      secure = uri.scheme&.downcase == "https"
      local_dev = uri.scheme&.downcase == "http" && Rails.env.development? && %w[localhost 127.0.0.1].include?(host)
      return nil unless secure || local_dev

      uri.to_s
    rescue URI::InvalidURIError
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

    # The page sits behind sign-in, so any answer below 400 (the app shell or a
    # redirect to sign-in) means the destination is up. Redirects aren't followed.
    def probe(url)
      uri = URI.parse(url)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == "https"
      http.open_timeout = OPEN_TIMEOUT_SECONDS
      http.read_timeout = READ_TIMEOUT_SECONDS

      response = http.request(Net::HTTP::Get.new(uri.request_uri, "Accept" => "text/html"))
      response.code.to_i < 400
    rescue Net::OpenTimeout, Net::ReadTimeout, Timeout::Error, SocketError, SystemCallError,
           Net::HTTPBadResponse, OpenSSL::SSL::SSLError, EOFError, IOError => e
      Rails.logger.warn("PayrollNoticeDestination probe failed: #{e.class}")
      false
    end
  end
end
