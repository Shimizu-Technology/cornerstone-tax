# frozen_string_literal: true

require "rails_helper"

# End to end: an existing legacy Tax admin, linked with the operator service,
# before / after the shared staff login flag flips and after a rollback.
# The flag is PAYROLL_SHARED_STAFF_LOGIN_ENABLED in Tax (TaxStaffOrigin).
RSpec.describe "Legacy staff shared login migration", type: :request do
  let(:tax_issuer) { "https://tax.clerk.accounts.dev" }
  let(:payroll_issuer) { "https://payroll.clerk.accounts.dev" }
  let(:allowed_origin) { "https://tax.cornerstone.example.com" }

  around do |example|
    env_keys = %w[
      CLERK_ISSUER CLERK_JWKS_URL PAYROLL_CLERK_ISSUER PAYROLL_SHARED_STAFF_LOGIN_ENABLED
      PAYROLL_STAFF_ALLOWED_ORIGINS PAYROLL_API_BASE_URL TAX_STAFF_AUTH_SHARED_SECRET
    ]
    original = env_keys.index_with { |key| ENV[key] }

    ENV["CLERK_ISSUER"] = tax_issuer
    ENV.delete("CLERK_JWKS_URL")
    ENV["PAYROLL_CLERK_ISSUER"] = payroll_issuer
    ENV["PAYROLL_SHARED_STAFF_LOGIN_ENABLED"] = "false"
    ENV["PAYROLL_STAFF_ALLOWED_ORIGINS"] = allowed_origin
    ENV["PAYROLL_API_BASE_URL"] = "https://payroll-api.example.com"
    ENV["TAX_STAFF_AUTH_SHARED_SECRET"] = "s" * 40

    example.run
  ensure
    original.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
  end

  let!(:legacy_admin) do
    create(:user, :admin, clerk_id: "user_tax_legacy_admin", email: "legacy.admin@example.com")
  end

  let(:payroll_clerk_id) { "user_payroll_legacy_admin" }
  let(:legacy_token) { jwt_with_issuer(tax_issuer, sub: "user_tax_legacy_admin") }
  let(:payroll_token) { jwt_with_issuer(payroll_issuer, sub: payroll_clerk_id) }
  let(:legacy_headers) { { "Authorization" => "Bearer #{legacy_token}" } }
  let(:payroll_headers) { { "Authorization" => "Bearer #{payroll_token}", "Origin" => allowed_origin } }

  def jwt_with_issuer(issuer, sub:)
    JWT.encode({ iss: issuer, sub: sub, exp: 10.minutes.from_now.to_i }, nil, "none")
  end

  def payroll_verification(tax_role: "admin")
    PayrollStaffAuthClient::Result.new(
      authorized: true,
      status: :ok,
      issuer: payroll_issuer,
      clerk_id: payroll_clerk_id,
      payroll_user_id: 501,
      grant_id: 601,
      tax_role: tax_role,
      tax_user_id: legacy_admin.id,
      mfa_verified: true
    )
  end

  def link_legacy_admin!
    Admin::LinkLegacyStaffPayrollIdentityService.call(
      tax_user_id: legacy_admin.id,
      payroll_user_id: 501,
      payroll_grant_id: 601,
      payroll_clerk_id: payroll_clerk_id,
      expected_tax_role: "admin",
      reason: "Request spec link"
    )
  end

  def response_code
    JSON.parse(response.body)["code"]
  end

  before do
    allow(ClerkAuth).to receive(:verify)
      .with(legacy_token)
      .and_return({ "sub" => "user_tax_legacy_admin", "email" => legacy_admin.email })
    allow(PayrollStaffAuthClient).to receive(:verify)
      .with(token: payroll_token, origin: allowed_origin)
      .and_return(payroll_verification)
  end

  it "reproduces the pre-link failure: an unlinked legacy admin cannot use the shared login" do
    ENV["PAYROLL_SHARED_STAFF_LOGIN_ENABLED"] = "true"

    get "/api/v1/auth/me", headers: payroll_headers

    expect(response).to have_http_status(:forbidden)
    expect(response_code).to eq("tax_staff_link_missing")
    expect(legacy_admin.reload.has_payroll_shared_identity?).to be(false)
  end

  it "keeps legacy sign-in working pre-flip, switches to the shared login post-flip, and keeps legacy sign-in after rollback" do
    link_legacy_admin!

    # Pre-flip (flag off): the legacy Tax JWT still works, the Payroll JWT is refused.
    get "/api/v1/auth/me", headers: legacy_headers
    expect(response).to have_http_status(:ok)
    expect(JSON.parse(response.body).dig("user", "role")).to eq("admin")

    get "/api/v1/auth/me", headers: payroll_headers
    expect(response).to have_http_status(:forbidden)
    expect(response_code).to eq("shared_staff_login_disabled")

    # Post-flip (flag on): shared Payroll login works, legacy Tax JWT is fenced.
    ENV["PAYROLL_SHARED_STAFF_LOGIN_ENABLED"] = "true"

    get "/api/v1/auth/me", headers: payroll_headers
    expect(response).to have_http_status(:ok)
    body = JSON.parse(response.body)
    expect(body.dig("user", "id")).to eq(legacy_admin.id)
    expect(body.dig("user", "role")).to eq("admin")
    expect(body.dig("user", "auth_issuer")).to eq("payroll")

    get "/api/v1/admin/users", headers: payroll_headers
    expect(response).to have_http_status(:ok)

    get "/api/v1/auth/me", headers: legacy_headers
    expect(response).to have_http_status(:forbidden)
    expect(response_code).to eq("legacy_staff_auth_fenced")
    expect(response.headers["Cache-Control"]).to include("no-store")

    # Rollback (flag off again): the preserved legacy clerk_id signs straight back in.
    ENV["PAYROLL_SHARED_STAFF_LOGIN_ENABLED"] = "false"

    get "/api/v1/auth/me", headers: legacy_headers
    expect(response).to have_http_status(:ok)
    expect(JSON.parse(response.body).dig("user", "role")).to eq("admin")
    expect(legacy_admin.reload.clerk_id).to eq("user_tax_legacy_admin")

    get "/api/v1/auth/me", headers: payroll_headers
    expect(response).to have_http_status(:forbidden)
    expect(response_code).to eq("shared_staff_login_disabled")
  end

  it "still refuses a Payroll grant whose role differs from the Tax role after linking" do
    link_legacy_admin!
    ENV["PAYROLL_SHARED_STAFF_LOGIN_ENABLED"] = "true"
    allow(PayrollStaffAuthClient).to receive(:verify)
      .with(token: payroll_token, origin: allowed_origin)
      .and_return(payroll_verification(tax_role: "employee"))

    get "/api/v1/auth/me", headers: payroll_headers

    expect(response).to have_http_status(:forbidden)
    expect(response_code).to eq("tax_role_mismatch")
  end

  it "refuses a Payroll grant that names a different Tax user id after linking" do
    link_legacy_admin!
    ENV["PAYROLL_SHARED_STAFF_LOGIN_ENABLED"] = "true"
    other = create(:user, :admin, clerk_id: "user_tax_other_admin")
    mismatched = payroll_verification
    mismatched.tax_user_id = other.id
    allow(PayrollStaffAuthClient).to receive(:verify)
      .with(token: payroll_token, origin: allowed_origin)
      .and_return(mismatched)

    get "/api/v1/auth/me", headers: payroll_headers

    expect(response).to have_http_status(:forbidden)
    expect(response_code).to eq("tax_staff_link_mismatch")
  end

  it "keeps a linked employee on the same pre-flip, post-flip, and rollback path" do
    employee = create(:user, :employee, clerk_id: "user_tax_legacy_employee", email: "legacy.employee@example.com")
    employee_clerk_id = "user_payroll_legacy_employee"
    employee_token = jwt_with_issuer(payroll_issuer, sub: employee_clerk_id)
    employee_legacy_token = jwt_with_issuer(tax_issuer, sub: "user_tax_legacy_employee")
    employee_headers = { "Authorization" => "Bearer #{employee_token}", "Origin" => allowed_origin }
    employee_legacy_headers = { "Authorization" => "Bearer #{employee_legacy_token}" }
    allow(ClerkAuth).to receive(:verify)
      .with(employee_legacy_token)
      .and_return({ "sub" => "user_tax_legacy_employee", "email" => employee.email })
    allow(PayrollStaffAuthClient).to receive(:verify)
      .with(token: employee_token, origin: allowed_origin)
      .and_return(
        PayrollStaffAuthClient::Result.new(
          authorized: true, status: :ok, issuer: payroll_issuer, clerk_id: employee_clerk_id,
          payroll_user_id: 502, grant_id: 602, tax_role: "employee", tax_user_id: employee.id, mfa_verified: true
        )
      )

    Admin::LinkLegacyStaffPayrollIdentityService.call(
      tax_user_id: employee.id, payroll_user_id: 502, payroll_grant_id: 602,
      payroll_clerk_id: employee_clerk_id, expected_tax_role: "employee"
    )

    get "/api/v1/auth/me", headers: employee_legacy_headers
    expect(response).to have_http_status(:ok)

    ENV["PAYROLL_SHARED_STAFF_LOGIN_ENABLED"] = "true"

    get "/api/v1/auth/me", headers: employee_headers
    expect(response).to have_http_status(:ok)
    expect(JSON.parse(response.body).dig("user", "id")).to eq(employee.id)
    expect(JSON.parse(response.body).dig("user", "role")).to eq("employee")

    get "/api/v1/auth/me", headers: employee_legacy_headers
    expect(response).to have_http_status(:forbidden)
    expect(response_code).to eq("legacy_staff_auth_fenced")

    ENV["PAYROLL_SHARED_STAFF_LOGIN_ENABLED"] = "false"

    get "/api/v1/auth/me", headers: employee_legacy_headers
    expect(response).to have_http_status(:ok)
    expect(employee.reload.clerk_id).to eq("user_tax_legacy_employee")
  end
end
