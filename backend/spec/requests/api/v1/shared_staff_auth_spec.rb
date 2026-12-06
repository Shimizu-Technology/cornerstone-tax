# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Shared Payroll staff entrance & issuer dispatch", type: :request do
  let(:tax_issuer) { "https://tax.clerk.accounts.dev" }
  let(:payroll_issuer) { "https://payroll.clerk.accounts.dev" }
  let(:allowed_origin) { "https://tax.cornerstone.example.com" }

  around do |example|
    env_keys = %w[
      CLERK_ISSUER
      CLERK_JWKS_URL
      PAYROLL_CLERK_ISSUER
      PAYROLL_SHARED_STAFF_LOGIN_ENABLED
      PAYROLL_STAFF_ALLOWED_ORIGINS
      PAYROLL_API_BASE_URL
      TAX_STAFF_AUTH_SHARED_SECRET
    ]
    original = env_keys.index_with { |k| ENV[k] }

    ENV["CLERK_ISSUER"] = tax_issuer
    ENV["PAYROLL_CLERK_ISSUER"] = payroll_issuer
    ENV["PAYROLL_SHARED_STAFF_LOGIN_ENABLED"] = "true"
    ENV["PAYROLL_STAFF_ALLOWED_ORIGINS"] = allowed_origin
    ENV["PAYROLL_API_BASE_URL"] = "https://payroll-api.example.com"
    ENV["TAX_STAFF_AUTH_SHARED_SECRET"] = "s" * 40

    example.run
  ensure
    original.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
  end

  def jwt_with_issuer(issuer, sub: "user_any")
    JWT.encode({ iss: issuer, sub: sub, exp: 10.minutes.from_now.to_i }, nil, "none")
  end

  def payroll_ok_result(user:, tax_role: "employee", tax_user_id: user.id, payroll_user_id: user.payroll_user_id)
    PayrollStaffAuthClient::Result.new(
      authorized: true,
      status: :ok,
      issuer: payroll_issuer,
      clerk_id: user.payroll_clerk_id,
      payroll_user_id: payroll_user_id,
      tax_role: tax_role,
      tax_user_id: tax_user_id,
      mfa_verified: true
    )
  end

  describe "feature flag OFF by default" do
    before do
      ENV["PAYROLL_SHARED_STAFF_LOGIN_ENABLED"] = "false"
    end

    it "rejects Payroll-issuer tokens on /auth/me and protected endpoints" do
      token = jwt_with_issuer(payroll_issuer, sub: "user_payroll_off")

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("shared_staff_login_disabled")
      expect(response.headers["Cache-Control"]).to include("no-store")

      get "/api/v1/service_types", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("shared_staff_login_disabled")
    end

    it "allows a migrated staff user on the legacy path when the flag is OFF (rollback safety)" do
      staff = create(
        :user,
        :employee,
        clerk_id: "user_tax_legacy_rollback",
        payroll_clerk_id: "user_payroll_rollback",
        payroll_issuer: payroll_issuer,
        payroll_user_id: 101,
        shared_staff_login_migrated_at: 1.day.ago
      )
      token = jwt_with_issuer(tax_issuer, sub: staff.clerk_id)
      allow(ClerkAuth).to receive(:verify).with(token).and_return({ "sub" => staff.clerk_id, "email" => staff.email })

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{token}" }
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body).dig("user", "id")).to eq(staff.id)
    end

    it "allows valid Tax tokens when PAYROLL_CLERK_ISSUER collides with CLERK_ISSUER while flag is OFF" do
      ENV["PAYROLL_CLERK_ISSUER"] = tax_issuer
      staff = create(:user, :employee, clerk_id: "user_tax_colliding_rollback")
      token = jwt_with_issuer(tax_issuer, sub: staff.clerk_id)
      allow(ClerkAuth).to receive(:verify).with(token).and_return({ "sub" => staff.clerk_id, "email" => staff.email })

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{token}" }
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body).dig("user", "id")).to eq(staff.id)
    end

    it "allows valid legacy Tax tokens when CLERK_ISSUER is unset and CLERK_JWKS_URL is non-derivable while flag is OFF" do
      ENV.delete("CLERK_ISSUER")
      ENV["CLERK_JWKS_URL"] = "https://api.clerk.com/v1/jwks"

      staff = create(:user, :employee, clerk_id: "user_tax_nonderivable_jwks")
      tax_token = jwt_with_issuer(tax_issuer, sub: staff.clerk_id)
      allow(ClerkAuth).to receive(:verify).with(tax_token).and_return({ "sub" => staff.clerk_id, "email" => staff.email })

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{tax_token}" }
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body).dig("user", "id")).to eq(staff.id)

      # Distinct Payroll issuer tokens are still rejected with shared_staff_login_disabled
      payroll_token = jwt_with_issuer(payroll_issuer, sub: "user_payroll_blocked")
      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{payroll_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("shared_staff_login_disabled")
    end

    it "preserves pending staff email binding when flag is OFF" do
      pending_staff = create(:user, :employee, clerk_id: "pending_staff_flag_off", email: "pending.off@example.com")
      token = jwt_with_issuer(tax_issuer, sub: "user_tax_bound_off")
      allow(ClerkAuth).to receive(:verify).with(token).and_return({ "sub" => "user_tax_bound_off", "email" => pending_staff.email })

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{token}" }
      expect(response).to have_http_status(:ok)
      expect(pending_staff.reload.clerk_id).to eq("user_tax_bound_off")
    end
  end

  describe "issuer configuration guards when enabled" do
    it "fails closed with 503 invalid_issuer_configuration when PAYROLL_CLERK_ISSUER equals CLERK_ISSUER" do
      ENV["PAYROLL_CLERK_ISSUER"] = tax_issuer
      token = jwt_with_issuer(tax_issuer, sub: "user_any")

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:service_unavailable)
      expect(JSON.parse(response.body)["code"]).to eq("invalid_issuer_configuration")
    end

    it "fails closed with 503 invalid_issuer_configuration when CLERK_ISSUER cannot be resolved" do
      ENV.delete("CLERK_ISSUER")
      ENV["CLERK_JWKS_URL"] = "https://api.clerk.com/v1/jwks"
      token = jwt_with_issuer(tax_issuer, sub: "user_client_any")

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:service_unavailable)
      expect(JSON.parse(response.body)["code"]).to eq("invalid_issuer_configuration")
    end
  end

  describe "Payroll issuer branch" do
    let!(:staff_user) do
      create(
        :user,
        :admin,
        clerk_id: "user_legacy_staff_1",
        email: "alex@example.com",
        payroll_clerk_id: "user_payroll_1",
        payroll_issuer: payroll_issuer,
        payroll_user_id: 201,
        shared_staff_login_migrated_at: 1.hour.ago
      )
    end

    it "authorizes valid Payroll staff on /auth/me with Cache-Control: no-store and on protected endpoints" do
      token = jwt_with_issuer(payroll_issuer, sub: staff_user.payroll_clerk_id)
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: token, origin: allowed_origin)
        .and_return(payroll_ok_result(user: staff_user, tax_role: "admin"))

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("no-store")
      body = JSON.parse(response.body)
      expect(body.dig("user", "id")).to eq(staff_user.id)
      expect(body.dig("user", "role")).to eq("admin")
      expect(body.dig("user", "is_admin")).to eq(true)
      expect(body.dig("user", "auth_issuer")).to eq("payroll")

      get "/api/v1/admin/users", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:ok)
    end

    it "applies authoritative verified tax_role rather than persisted DB role" do
      token = jwt_with_issuer(payroll_issuer, sub: staff_user.payroll_clerk_id)
      # Persisted DB role is 'admin', but Payroll grant says 'employee'
      allow(PayrollStaffAuthClient).to receive(:verify)
        .and_return(payroll_ok_result(user: staff_user, tax_role: "employee"))

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:ok)
      body = JSON.parse(response.body)
      expect(body.dig("user", "role")).to eq("employee")
      expect(body.dig("user", "is_admin")).to eq(false)
      expect(body.dig("user", "is_staff")).to eq(true)

      # Admin-only endpoint must be denied even though users.role == 'admin'
      get "/api/v1/admin/users", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("admin_required")

      # Staff endpoint is still permitted
      get "/api/v1/service_types", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:ok)
    end

    it "denies the next protected request immediately when Payroll revokes the grant (no caching)" do
      token = jwt_with_issuer(payroll_issuer, sub: staff_user.payroll_clerk_id)
      allow(PayrollStaffAuthClient).to receive(:verify).and_return(
        payroll_ok_result(user: staff_user, tax_role: "employee"),
        PayrollStaffAuthClient::Result.new(
          authorized: false,
          status: :forbidden,
          code: "tax_grant_revoked",
          error: "Tax staff grant has been revoked"
        )
      )

      get "/api/v1/service_types", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:ok)

      get "/api/v1/service_types", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("tax_grant_revoked")
    end

    it "fails closed when Payroll verification is unavailable" do
      token = jwt_with_issuer(payroll_issuer, sub: staff_user.payroll_clerk_id)
      allow(PayrollStaffAuthClient).to receive(:verify).and_return(
        PayrollStaffAuthClient::Result.new(
          authorized: false,
          status: :service_unavailable,
          code: "payroll_verification_unavailable",
          error: "Unable to verify Payroll staff authorization"
        )
      )

      get "/api/v1/service_types", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:service_unavailable)
      expect(JSON.parse(response.body)["code"]).to eq("payroll_verification_unavailable")
    end

    it "rejects disallowed Origin headers before calling Payroll" do
      token = jwt_with_issuer(payroll_issuer, sub: staff_user.payroll_clerk_id)
      expect(PayrollStaffAuthClient).not_to receive(:verify)

      get "/api/v1/service_types", headers: {
        "Authorization" => "Bearer #{token}",
        "Origin" => "https://evil.example.com"
      }

      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("origin_not_allowed")
    end

    it "rejects missing Origin headers before calling Payroll" do
      token = jwt_with_issuer(payroll_issuer, sub: staff_user.payroll_clerk_id)
      expect(PayrollStaffAuthClient).not_to receive(:verify)

      get "/api/v1/service_types", headers: {
        "Authorization" => "Bearer #{token}"
      }

      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("origin_not_allowed")
    end

    it "refuses Payroll-issuer sessions on require_client! portal routes" do
      token = jwt_with_issuer(payroll_issuer, sub: staff_user.payroll_clerk_id)
      allow(PayrollStaffAuthClient).to receive(:verify)
        .and_return(payroll_ok_result(user: staff_user, tax_role: "admin"))

      get "/api/v1/portal/dashboard", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }

      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("client_issuer_required")
    end

    it "never looks up or binds a Tax user by email on the Payroll branch" do
      unlinked_staff = create(:user, :employee, email: "unlinked-staff@example.com")
      token = jwt_with_issuer(payroll_issuer, sub: "user_payroll_unlinked")
      allow(PayrollStaffAuthClient).to receive(:verify).and_return(
        PayrollStaffAuthClient::Result.new(
          authorized: true,
          status: :ok,
          issuer: payroll_issuer,
          clerk_id: "user_payroll_unlinked",
          payroll_user_id: 999,
          tax_role: "employee",
          tax_user_id: nil,
          mfa_verified: true
        )
      )

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("tax_staff_link_missing")
      expect(unlinked_staff.reload.payroll_clerk_id).to be_nil
    end

    it "passes normalized Origin to PayrollStaffAuthClient.verify" do
      token = jwt_with_issuer(payroll_issuer, sub: staff_user.payroll_clerk_id)
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: token, origin: allowed_origin)
        .and_return(payroll_ok_result(user: staff_user, tax_role: "admin"))

      post "/api/v1/auth/me", headers: {
        "Authorization" => "Bearer #{token}",
        "Origin" => "HTTPS://TAX.CORNERSTONE.EXAMPLE.COM/"
      }
      expect(response).to have_http_status(:ok)
      expect(PayrollStaffAuthClient).to have_received(:verify).with(token: token, origin: allowed_origin)
    end

    it "refuses when Payroll tax_user_id mismatches the linked Tax user" do
      token = jwt_with_issuer(payroll_issuer, sub: staff_user.payroll_clerk_id)
      allow(PayrollStaffAuthClient).to receive(:verify)
        .and_return(payroll_ok_result(user: staff_user, tax_role: "employee", tax_user_id: staff_user.id + 999))

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("tax_staff_link_mismatch")
    end

    it "refuses when Payroll payroll_user_id mismatches or is missing for a linked Tax user" do
      token = jwt_with_issuer(payroll_issuer, sub: staff_user.payroll_clerk_id)
      allow(PayrollStaffAuthClient).to receive(:verify)
        .and_return(payroll_ok_result(user: staff_user, tax_role: "employee", payroll_user_id: staff_user.payroll_user_id + 1))

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("tax_staff_link_mismatch")

      allow(PayrollStaffAuthClient).to receive(:verify)
        .and_return(payroll_ok_result(user: staff_user, tax_role: "employee", payroll_user_id: nil))

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("tax_staff_link_mismatch")
    end

    it "refuses terminated linked staff" do
      admin = create(:user, :admin)
      staff_user.terminate!(by: admin)
      token = jwt_with_issuer(payroll_issuer, sub: staff_user.payroll_clerk_id)
      allow(PayrollStaffAuthClient).to receive(:verify)
        .and_return(payroll_ok_result(user: staff_user, tax_role: "employee"))

      get "/api/v1/service_types", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("account_terminated")
    end
  end

  describe "Legacy Tax issuer branch: migrated staff fence & strict email binding" do
    it "fences migrated staff at BOTH /auth/me and protected endpoints" do
      migrated = create(
        :user,
        :employee,
        clerk_id: "user_tax_migrated",
        email: "migrated@example.com",
        payroll_clerk_id: "user_payroll_migrated",
        payroll_issuer: payroll_issuer,
        payroll_user_id: 301,
        shared_staff_login_migrated_at: 1.hour.ago
      )

      token = jwt_with_issuer(tax_issuer, sub: migrated.clerk_id)
      allow(ClerkAuth).to receive(:verify).with(token).and_return({ "sub" => migrated.clerk_id, "email" => migrated.email })

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{token}" }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("legacy_staff_auth_fenced")

      get "/api/v1/service_types", headers: { "Authorization" => "Bearer #{token}" }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("legacy_staff_auth_fenced")

      # Even a different legacy Clerk subject with the same email cannot rebind migrated staff
      other_token = jwt_with_issuer(tax_issuer, sub: "user_tax_imposter")
      allow(ClerkAuth).to receive(:verify).with(other_token).and_return({ "sub" => "user_tax_imposter", "email" => migrated.email })

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{other_token}" }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("legacy_staff_auth_fenced")
      expect(migrated.reload.clerk_id).to eq("user_tax_migrated")
    end

    it "keeps bound Tax clients working and limits email binding strictly to pending invitations" do
      client_record = Client.create!(
        first_name: "Pat",
        last_name: "Client",
        email: "pat.client@example.com",
        phone: "671-555-0101"
      )
      bound_client = create(:user, role: "client", client: client_record, clerk_id: "user_tax_client_1", email: "pat.client@example.com")

      # Bound client succeeds on /auth/me and /portal/dashboard
      client_token = jwt_with_issuer(tax_issuer, sub: bound_client.clerk_id)
      allow(ClerkAuth).to receive(:verify).with(client_token).and_return({ "sub" => bound_client.clerk_id, "email" => bound_client.email })

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{client_token}" }
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body).dig("user", "role")).to eq("client")

      get "/api/v1/portal/dashboard", headers: { "Authorization" => "Bearer #{client_token}" }
      expect(response).to have_http_status(:ok)

      # Another Clerk subject with the SAME email CANNOT rebind the already-bound client
      imposter_token = jwt_with_issuer(tax_issuer, sub: "user_tax_other_sub")
      allow(ClerkAuth).to receive(:verify).with(imposter_token).and_return({ "sub" => "user_tax_other_sub", "email" => bound_client.email })

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{imposter_token}" }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("email_binding_denied")
      expect(bound_client.reload.clerk_id).to eq("user_tax_client_1")

      # Pending client invitation CAN bind by email
      pending_client = create(:user, role: "client", clerk_id: "pending_invite_1", email: "new.client@example.com")
      invite_token = jwt_with_issuer(tax_issuer, sub: "user_tax_new_client")
      allow(ClerkAuth).to receive(:verify).with(invite_token).and_return({ "sub" => "user_tax_new_client", "email" => "new.client@example.com" })

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{invite_token}" }
      expect(response).to have_http_status(:ok)
      expect(pending_client.reload.clerk_id).to eq("user_tax_new_client")
    end

    it "disallows pending staff email binding when shared staff login is enabled" do
      pending_staff = create(
        :user,
        :employee,
        clerk_id: "pending_staff_flag_on",
        email: "pending.on@example.com"
      )

      token = jwt_with_issuer(tax_issuer, sub: "user_tax_pending_staff_attempt")
      allow(ClerkAuth).to receive(:verify).with(token).and_return({ "sub" => "user_tax_pending_staff_attempt", "email" => pending_staff.email })

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{token}" }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("email_binding_denied")
      expect(pending_staff.reload.clerk_id).to eq("pending_staff_flag_on")
    end

    it "refuses email binding for staff who already have a payroll_clerk_id linked" do
      linked_pending_staff = create(
        :user,
        :employee,
        clerk_id: "pending_staff_linked",
        email: "linked.staff@example.com"
      )
      # Simulate a pre-existing DB row bypassing model validations for defense-in-depth coverage
      linked_pending_staff.update_columns(
        payroll_clerk_id: "user_payroll_linked_staff",
        payroll_issuer: payroll_issuer
      )

      token = jwt_with_issuer(tax_issuer, sub: "user_tax_try_rebind")
      allow(ClerkAuth).to receive(:verify).with(token).and_return({ "sub" => "user_tax_try_rebind", "email" => linked_pending_staff.email })

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{token}" }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("email_binding_denied")
      expect(linked_pending_staff.reload.clerk_id).to eq("pending_staff_linked")
    end
  end

  describe "authorization header parsing and unknown or missing issuer" do
    it "rejects non-Bearer authorization schemes with 401 missing_authorization" do
      expect(ClerkAuth).not_to receive(:verify)
      expect(PayrollStaffAuthClient).not_to receive(:verify)

      post "/api/v1/auth/me", headers: { "Authorization" => "Basic dXNlcjpwYXNz" }
      expect(response).to have_http_status(:unauthorized)
      expect(JSON.parse(response.body)["code"]).to eq("missing_authorization")

      bare_token = jwt_with_issuer(tax_issuer, sub: "user_bare")
      post "/api/v1/auth/me", headers: { "Authorization" => bare_token }
      expect(response).to have_http_status(:unauthorized)
      expect(JSON.parse(response.body)["code"]).to eq("missing_authorization")
    end

    it "rejects immediately with 401 invalid_issuer and never calls ClerkAuth or PayrollStaffAuthClient" do
      expect(ClerkAuth).not_to receive(:verify)
      expect(PayrollStaffAuthClient).not_to receive(:verify)

      unknown_token = jwt_with_issuer("https://unknown.clerk.accounts.dev", sub: "user_unknown")
      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{unknown_token}" }
      expect(response).to have_http_status(:unauthorized)
      expect(JSON.parse(response.body)["code"]).to eq("invalid_issuer")

      missing_iss_token = JWT.encode({ sub: "user_no_iss" }, nil, "none")
      get "/api/v1/service_types", headers: { "Authorization" => "Bearer #{missing_iss_token}" }
      expect(response).to have_http_status(:unauthorized)
      expect(JSON.parse(response.body)["code"]).to eq("invalid_issuer")
    end
  end
end
