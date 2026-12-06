# frozen_string_literal: true

require "json"
require "net/http"
require "uri"

# Authoritative server-to-server verification client for Cornerstone Payroll
# shared staff access. Fails closed on any configuration, transport, parsing,
# or payload validation error and never caches grants.
class PayrollStaffAuthClient
  VERIFY_PATH = "/api/v1/internal/tax_staff_access/verify"
  MIN_SHARED_SECRET_BYTES = 32
  OPEN_TIMEOUT_SECONDS = 2
  READ_TIMEOUT_SECONDS = 5
  ALLOWED_TAX_ROLES = %w[admin employee].freeze

  Result = Struct.new(
    :authorized,
    :status,
    :code,
    :error,
    :issuer,
    :clerk_id,
    :payroll_user_id,
    :organization_id,
    :grant_id,
    :tax_role,
    :tax_user_id,
    :email,
    :name,
    :mfa_verified,
    keyword_init: true
  ) do
    def authorized?
      authorized == true
    end
  end

  class << self
    def normalize_issuer(raw)
      value = raw.to_s.strip
      return nil if value.blank?

      uri = URI.parse(value)
      return nil unless %w[http https].include?(uri.scheme&.downcase) && uri.host.present?

      scheme = uri.scheme.downcase
      host = uri.host.downcase
      port = default_port?(scheme, uri.port) ? nil : uri.port
      path = uri.path.to_s.sub(%r{/+\z}, "")

      origin = +"#{scheme}://#{host}"
      origin << ":#{port}" if port
      origin << path unless path.empty?
      origin
    rescue URI::InvalidURIError
      nil
    end

    def normalize_origin(raw)
      value = raw.to_s.strip
      return nil if value.blank?

      uri = URI.parse(value)
      return nil unless %w[http https].include?(uri.scheme&.downcase) && uri.host.present?
      return nil if uri.path.present? && uri.path != "/"
      return nil if uri.query.present? || uri.fragment.present?

      scheme = uri.scheme.downcase
      host = uri.host.downcase
      port = default_port?(scheme, uri.port) ? nil : uri.port

      origin = +"#{scheme}://#{host}"
      origin << ":#{port}" if port
      origin
    rescue URI::InvalidURIError
      nil
    end

    def verify(token:, origin: nil)
      return deny(:unauthorized, "invalid_token", "Invalid or missing Payroll token") if token.blank?

      base_url = ENV["PAYROLL_API_BASE_URL"].to_s.strip.sub(%r{/+\z}, "")
      shared_secret = ENV["TAX_STAFF_AUTH_SHARED_SECRET"].to_s
      expected_issuer = normalize_issuer(ENV["PAYROLL_CLERK_ISSUER"])

      if base_url.blank? || shared_secret.bytesize < MIN_SHARED_SECRET_BYTES || expected_issuer.blank?
        return deny(:service_unavailable, "verification_not_configured", "Payroll staff verification is not configured")
      end

      verify_uri = build_verify_uri(base_url)
      unless verify_uri
        return deny(:service_unavailable, "verification_not_configured", "Payroll API base URL is invalid")
      end

      response = post_verify(verify_uri, shared_secret: shared_secret, token: token, origin: origin)
      parse_and_validate_response(response, expected_issuer: expected_issuer)
    rescue Net::OpenTimeout, Net::ReadTimeout, Timeout::Error, SocketError, Errno::ECONNREFUSED,
           Errno::ECONNRESET, Errno::EHOSTUNREACH, OpenSSL::SSL::SSLError, EOFError, IOError => e
      Rails.logger.warn("PayrollStaffAuthClient network error: #{e.class}")
      deny(:service_unavailable, "payroll_verification_unavailable", "Unable to verify Payroll staff authorization")
    end

    private

    def default_port?(scheme, port)
      port.nil? || (scheme == "http" && port == 80) || (scheme == "https" && port == 443)
    end

    def build_verify_uri(base_url)
      uri = URI.parse("#{base_url}#{VERIFY_PATH}")
      scheme = uri.scheme&.downcase
      host = uri.host&.downcase
      return nil if host.blank?
      return uri if scheme == "https"
      return uri if scheme == "http" && Rails.env.development? && %w[localhost 127.0.0.1].include?(host)

      nil
    rescue URI::InvalidURIError
      nil
    end

    def post_verify(uri, shared_secret:, token:, origin:)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme.downcase == "https"
      http.open_timeout = OPEN_TIMEOUT_SECONDS
      http.read_timeout = READ_TIMEOUT_SECONDS

      request = Net::HTTP::Post.new(uri.request_uri)
      request["Content-Type"] = "application/json"
      request["Accept"] = "application/json"
      request["X-Shared-Secret"] = shared_secret

      payload = { token: token }
      payload[:origin] = origin if origin.present?
      request.body = JSON.generate(payload)

      http.request(request)
    end

    def parse_and_validate_response(response, expected_issuer:)
      http_code = response.code.to_i
      body = parse_json_object(response.body)

      unless body
        return deny(:service_unavailable, "invalid_verification_response", "Invalid response from Payroll verification service")
      end

      unless http_code == 200
        status = map_denial_status(http_code)
        code = body["code"].to_s.strip.presence || default_denial_code(status)
        error = body["error"].to_s.strip.presence || "Payroll staff authorization denied"
        return deny(status, code, error)
      end

      validate_authorized_payload(body, expected_issuer: expected_issuer)
    end

    def validate_authorized_payload(body, expected_issuer:)
      unless body["authorized"] == true
        return deny(:forbidden, body["code"].presence || "unauthorized", body["error"].presence || "Payroll staff authorization denied")
      end

      unless body["mfa_verified"] == true
        return deny(:forbidden, "mfa_required", "Multi-factor authentication is required for Tax staff access")
      end

      normalized_issuer = normalize_issuer(body["issuer"])
      unless normalized_issuer.present? && normalized_issuer == expected_issuer
        return deny(:unauthorized, "invalid_issuer", "Payroll token issuer does not match configuration")
      end

      clerk_id = body["clerk_id"].to_s.strip
      if clerk_id.blank? || clerk_id.start_with?("pending_")
        return deny(:forbidden, "payroll_account_unbound", "Invalid Payroll subject identifier")
      end

      tax_role = body["tax_role"].to_s
      unless ALLOWED_TAX_ROLES.include?(tax_role)
        return deny(:forbidden, "tax_grant_missing", "Payroll grant does not specify an approved Tax staff role")
      end

      raw_tax_user_id = body["tax_user_id"]
      tax_user_id = nil
      unless raw_tax_user_id.nil?
        unless raw_tax_user_id.is_a?(Integer) && raw_tax_user_id.positive?
          return deny(:service_unavailable, "invalid_verification_response", "Invalid tax_user_id in Payroll verification response")
        end

        tax_user_id = raw_tax_user_id
      end

      Result.new(
        authorized: true,
        status: :ok,
        issuer: normalized_issuer,
        clerk_id: clerk_id,
        payroll_user_id: body["payroll_user_id"],
        organization_id: body["organization_id"],
        grant_id: body["grant_id"],
        tax_role: tax_role,
        tax_user_id: tax_user_id,
        email: body["email"],
        name: body["name"],
        mfa_verified: true
      )
    end

    def parse_json_object(raw_body)
      return nil if raw_body.blank?

      parsed = JSON.parse(raw_body)
      parsed.is_a?(Hash) ? parsed : nil
    rescue JSON::ParserError
      nil
    end

    def map_denial_status(http_code)
      case http_code
      when 401 then :unauthorized
      when 403 then :forbidden
      else :service_unavailable
      end
    end

    def default_denial_code(status)
      case status
      when :unauthorized then "invalid_token"
      when :forbidden then "access_denied"
      else "payroll_verification_unavailable"
      end
    end

    def deny(status, code, error)
      Result.new(
        authorized: false,
        status: status,
        code: code,
        error: error
      )
    end
  end
end
