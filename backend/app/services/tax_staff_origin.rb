# frozen_string_literal: true

# Resolves the browser origins used by the shared (Payroll Clerk) staff entrance.
#
# In production the staff entrance can be served from a custom domain alias under
# Payroll's root domain while the public/client portal stays on FRONTEND_URL. Every
# value is env-driven and gated behind PAYROLL_SHARED_STAFF_LOGIN_ENABLED: with the flag
# off (or PAYROLL_STAFF_ALLOWED_ORIGINS unset) this module behaves exactly like the
# single-origin FRONTEND_URL setup.
module TaxStaffOrigin
  DEFAULT_FRONTEND_URL = "http://localhost:5173"

  class << self
    def shared_staff_login_enabled?
      ENV["PAYROLL_SHARED_STAFF_LOGIN_ENABLED"] == "true"
    end

    # Valid, normalized HTTP(S) origins from the comma-separated env var.
    # Blank, malformed, non-HTTP(S), wildcard, and path/query/fragment values are dropped.
    def staff_allowed_origins
      ENV["PAYROLL_STAFF_ALLOWED_ORIGINS"]
        .to_s
        .split(",")
        .filter_map { |raw| normalize_staff_origin(raw) }
        .uniq
    end

    # Origin for staff/admin links (e.g. sign-in and admin return URLs). Falls back to
    # FRONTEND_URL unless shared staff login is enabled and a staff origin is configured.
    def staff_frontend_url
      (shared_staff_login_enabled? && staff_allowed_origins.first) || frontend_url
    end

    # Client portal origin. Never switched to the staff origin.
    def frontend_url
      ENV.fetch("FRONTEND_URL", DEFAULT_FRONTEND_URL)
    end

    # Origins the API accepts cross-origin browser calls from (excluding dev defaults).
    #
    # With shared staff login off this is exactly today's behavior: the raw FRONTEND_URL and
    # nothing else, even if PAYROLL_STAFF_ALLOWED_ORIGINS is pre-staged. With it on, the
    # normalized FRONTEND_URL plus every valid staff origin.
    def cors_allowed_origins
      return [ ENV["FRONTEND_URL"] ].compact unless shared_staff_login_enabled?

      [ normalized_frontend_origin, *staff_allowed_origins ].compact.uniq
    end

    private

    def normalized_frontend_origin
      raw = ENV["FRONTEND_URL"].to_s.strip.sub(%r{/+\z}, "")
      return nil if raw.empty?

      IssuerUrl.normalize_origin(raw) || raw
    end

    def normalize_staff_origin(raw)
      return nil if raw.to_s.include?("*")

      IssuerUrl.normalize_origin(raw.to_s.strip.sub(%r{/+\z}, ""))
    end
  end
end
