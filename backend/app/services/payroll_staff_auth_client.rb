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
  WRITE_TIMEOUT_SECONDS = 5
  ALLOWED_TAX_ROLES = %w[admin employee].freeze

  CONFIG_ERROR_CODES = %w[
    invalid_shared_secret
    allowed_origins_not_configured
    verification_not_configured
  ].freeze

  KNOWN_UNAUTHORIZED_CODES = %w[
    invalid_token
    invalid_identity
    invalid_issuer
    session_revoked
    session_predates_reactivation
    mfa_required
  ].freeze

  DENIAL_MESSAGES = {
    "invalid_token" => "Your Payroll session could not be verified. Please sign in again.",
    "invalid_issuer" => "Payroll token issuer does not match configuration.",
    "shared_staff_login_disabled" => "Shared staff sign-in is currently disabled.",
    "mfa_enrollment_required" => "Multi-factor authentication enrollment is required for Cornerstone Tax staff access.",
    "mfa_required" => "Multi-factor authentication is required for Cornerstone Tax staff access.",
    "tax_grant_missing" => "Your Payroll account does not have an active Cornerstone Tax staff grant.",
    "tax_grant_revoked" => "Your Cornerstone Tax staff access grant has been revoked.",
    "account_inactive" => "Your Payroll account is inactive. Contact an administrator for help.",
    "session_revoked" => "Your Payroll session is no longer active. Please sign in again.",
    "session_predates_reactivation" => "Your session predates account reactivation. Please sign in again.",
    "origin_not_allowed" => "Request origin is not allowed for shared staff access.",
    "origin_required" => "Request origin is required for shared staff access.",
    "staging_tester_required" => "Staging staff access is restricted to approved testers.",
    "payroll_account_unbound" => "Your Payroll account is not linked to an active login."
  }.freeze

  GENERIC_CONFIG_ERROR_MESSAGE = "Payroll staff verification is not configured."
  GENERIC_DENIAL_MESSAGE = "Payroll staff authorization denied."
  GENERIC_UNAVAILABLE_MESSAGE = "Unable to verify Payroll staff authorization."

  Result = Struct.new(
    :authorized,
    :status,
    :code,
    :error,
    :issuer,
    :clerk_id,
    :payroll_user_id,
    :grant_id,
    :tax_role,
    :tax_user_id,
    :mfa_verified,
    keyword_init: true
  ) do
    def authorized?
      authorized == true
    end
  end

  class << self
    def verify(token:, origin:)
      return deny(:unauthorized, "invalid_token", DENIAL_MESSAGES.fetch("invalid_token")) if token.blank?
      return deny(:forbidden, "origin_required", DENIAL_MESSAGES.fetch("origin_required")) if origin.blank?

      base_url = ENV["PAYROLL_API_BASE_URL"].to_s.strip.sub(%r{/+\z}, "")
      shared_secret = ENV["TAX_STAFF_AUTH_SHARED_SECRET"].to_s
      expected_issuer = IssuerUrl.normalize_issuer(ENV["PAYROLL_CLERK_ISSUER"])

      if base_url.blank? || shared_secret.bytesize < MIN_SHARED_SECRET_BYTES || expected_issuer.blank?
        return deny(:service_unavailable, "verification_not_configured", GENERIC_CONFIG_ERROR_MESSAGE)
      end

      verify_uri = build_verify_uri(base_url)
      unless verify_uri
        return deny(:service_unavailable, "verification_not_configured", GENERIC_CONFIG_ERROR_MESSAGE)
      end

      response = post_verify(verify_uri, shared_secret: shared_secret, token: token, origin: origin)
      parse_and_validate_response(response, expected_issuer: expected_issuer)
    rescue Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout, Timeout::Error, SocketError,
           SystemCallError, Net::HTTPBadResponse, OpenSSL::SSL::SSLError, EOFError, IOError => e
      Rails.logger.warn("PayrollStaffAuthClient network error: #{e.class}")
      deny(:service_unavailable, "payroll_verification_unavailable", GENERIC_UNAVAILABLE_MESSAGE)
    end

    private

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
      http.write_timeout = WRITE_TIMEOUT_SECONDS

      request = Net::HTTP::Post.new(uri.request_uri)
      request["Content-Type"] = "application/json"
      request["Accept"] = "application/json"
      request["X-Shared-Secret"] = shared_secret

      payload = { token: token, origin: origin }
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
        return map_denial_response(http_code: http_code, body: body)
      end

      validate_authorized_payload(body, expected_issuer: expected_issuer)
    end

    def map_denial_response(http_code:, body:)
      raw_code = body["code"].to_s.strip.presence

      if CONFIG_ERROR_CODES.include?(raw_code)
        return deny(:service_unavailable, "verification_not_configured", GENERIC_CONFIG_ERROR_MESSAGE)
      end

      case http_code
      when 401
        if KNOWN_UNAUTHORIZED_CODES.include?(raw_code)
          mapped_code = raw_code == "invalid_identity" ? "invalid_token" : raw_code
          deny(:unauthorized, mapped_code, DENIAL_MESSAGES.fetch(mapped_code))
        else
          deny(:service_unavailable, "verification_not_configured", GENERIC_CONFIG_ERROR_MESSAGE)
        end
      when 403
        mapped_code = raw_code == "feature_disabled" ? "shared_staff_login_disabled" : raw_code
        if DENIAL_MESSAGES.key?(mapped_code)
          deny(:forbidden, mapped_code, DENIAL_MESSAGES.fetch(mapped_code))
        else
          deny(:forbidden, "access_denied", GENERIC_DENIAL_MESSAGE)
        end
      else
        if %w[payroll_verification_unavailable verification_unavailable].include?(raw_code)
          deny(:service_unavailable, "payroll_verification_unavailable", GENERIC_UNAVAILABLE_MESSAGE)
        else
          deny(:service_unavailable, "verification_not_configured", GENERIC_CONFIG_ERROR_MESSAGE)
        end
      end
    end

    def validate_authorized_payload(body, expected_issuer:)
      unless body["authorized"] == true
        return map_denial_response(http_code: 403, body: body)
      end

      unless body["mfa_verified"] == true
        return deny(:forbidden, "mfa_required", DENIAL_MESSAGES.fetch("mfa_required"))
      end

      normalized_issuer = IssuerUrl.normalize_issuer(body["issuer"])
      unless normalized_issuer.present? && normalized_issuer == expected_issuer
        return deny(:unauthorized, "invalid_issuer", DENIAL_MESSAGES.fetch("invalid_issuer"))
      end

      clerk_id = body["clerk_id"].to_s.strip
      if clerk_id.blank? ||
         clerk_id.start_with?(User::PENDING_CLERK_ID_PREFIX) ||
         clerk_id.start_with?(User::PAYROLL_ONLY_CLERK_ID_PREFIX)
        return deny(:forbidden, "payroll_account_unbound", DENIAL_MESSAGES.fetch("payroll_account_unbound"))
      end

      tax_role = body["tax_role"].to_s
      unless ALLOWED_TAX_ROLES.include?(tax_role)
        return deny(:forbidden, "tax_grant_missing", DENIAL_MESSAGES.fetch("tax_grant_missing"))
      end

      tax_user_id = parse_optional_positive_integer(body["tax_user_id"])
      if tax_user_id == :invalid
        return deny(:service_unavailable, "invalid_verification_response", "Invalid tax_user_id in Payroll verification response")
      end

      payroll_user_id = parse_optional_positive_integer(body["payroll_user_id"])
      if payroll_user_id == :invalid
        return deny(:service_unavailable, "invalid_verification_response", "Invalid payroll_user_id in Payroll verification response")
      end

      grant_id = parse_optional_positive_integer(body["grant_id"])
      if grant_id == :invalid
        return deny(:service_unavailable, "invalid_verification_response", "Invalid grant_id in Payroll verification response")
      end

      Result.new(
        authorized: true,
        status: :ok,
        issuer: normalized_issuer,
        clerk_id: clerk_id,
        payroll_user_id: payroll_user_id,
        grant_id: grant_id,
        tax_role: tax_role,
        tax_user_id: tax_user_id,
        mfa_verified: true
      )
    end

    def parse_optional_positive_integer(raw_value)
      return nil if raw_value.nil?
      return raw_value if raw_value.is_a?(Integer) && raw_value.positive?

      :invalid
    end

    def parse_json_object(raw_body)
      return nil if raw_body.blank?

      parsed = JSON.parse(raw_body)
      parsed.is_a?(Hash) ? parsed : nil
    rescue JSON::ParserError
      nil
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
