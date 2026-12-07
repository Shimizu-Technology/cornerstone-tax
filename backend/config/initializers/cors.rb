# Be sure to restart your server when you modify this file.

# Avoid CORS issues when API is called from the frontend app.
# Handle Cross-Origin Resource Sharing (CORS) in order to accept cross-origin Ajax requests.

# Read more: https://github.com/cyu/rack-cors

Rails.application.config.middleware.insert_before 0, Rack::Cors do
  allow do
    # CST-15: Only allow configured origins; fail-safe in production
    if ENV["FRONTEND_URL"].blank? && !(Rails.env.development? || Rails.env.test?)
      raise "FRONTEND_URL must be set in non-development environments"
    end

    dev_origins =
      if Rails.env.development? || Rails.env.test?
        [ "http://localhost:5173", "http://127.0.0.1:5173" ]
      else
        []
      end

    # FRONTEND_URL, plus the shared staff entrance origins (PAYROLL_STAFF_ALLOWED_ORIGINS)
    # only while PAYROLL_SHARED_STAFF_LOGIN_ENABLED=true. Resolved per request so the
    # allow-list always reflects the current environment; flag off == the old behavior.
    origins do |source, _env|
      allowed = TaxStaffOrigin.cors_allowed_origins
      allowed = [ TaxStaffOrigin::DEFAULT_FRONTEND_URL ] if allowed.empty?
      (allowed + dev_origins).include?(source)
    end

    resource "*",
      headers: :any,
      expose: [ "Content-Disposition" ],
      methods: [:get, :post, :put, :patch, :delete, :options, :head],
      credentials: true
  end
end
