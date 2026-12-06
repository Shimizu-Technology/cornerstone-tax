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

  def payroll_ok_result(user:, tax_role: "employee", tax_user_id: user.id, payroll_user_id: user.payroll_user_id, grant_id: user.payroll_grant_id)
    PayrollStaffAuthClient::Result.new(
      authorized: true,
      status: :ok,
      issuer: payroll_issuer,
      clerk_id: user.payroll_clerk_id,
      payroll_user_id: payroll_user_id,
      grant_id: grant_id,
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

    it "blocks resend_invite for payroll_only staff while flag is OFF without setting cooldown, while keeping legacy client resends working" do
      admin = create(:user, :admin, clerk_id: "user_tax_admin_resend_off")
      admin_token = jwt_with_issuer(tax_issuer, sub: admin.clerk_id)
      allow(ClerkAuth).to receive(:verify).with(admin_token).and_return({ "sub" => admin.clerk_id, "email" => admin.email })

      payroll_only_staff = create(:user, :employee, clerk_id: User.generate_payroll_only_clerk_id, email: "resend.blocked@example.com")
      pending_client = create(:user, role: "client", clerk_id: User.generate_pending_clerk_id, email: "resend.client@example.com")

      allow(Rails.cache).to receive(:write).and_call_original
      allow(EmailService).to receive(:send_invitation_email).and_return(true)

      post "/api/v1/admin/users/#{payroll_only_staff.id}/resend_invite", headers: { "Authorization" => "Bearer #{admin_token}" }
      expect(response).to have_http_status(:unprocessable_entity)
      expect(JSON.parse(response.body)["code"]).to eq("shared_staff_login_disabled")
      expect(Rails.cache).not_to have_received(:write).with("resend_invite_cooldown:#{payroll_only_staff.id}", anything, anything)

      post "/api/v1/admin/users/#{pending_client.id}/resend_invite", headers: { "Authorization" => "Bearer #{admin_token}" }
      expect(response).to have_http_status(:ok)
      expect(EmailService).to have_received(:send_invitation_email).with(user: pending_client, invited_by: admin)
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

    it "fails closed with tax_role_mismatch when Payroll tax_role disagrees with Tax user.role in either direction" do
      # Persisted DB role is 'admin', but Payroll grant says 'employee'
      token = jwt_with_issuer(payroll_issuer, sub: staff_user.payroll_clerk_id)
      allow(PayrollStaffAuthClient).to receive(:verify)
        .and_return(payroll_ok_result(user: staff_user, tax_role: "employee"))

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("tax_role_mismatch")

      get "/api/v1/admin/users", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("tax_role_mismatch")

      get "/api/v1/service_types", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("tax_role_mismatch")

      # Persisted DB role is 'employee', but Payroll grant says 'admin' — MUST NOT silently escalate
      employee_user = create(
        :user,
        :employee,
        clerk_id: "user_legacy_emp_role_check",
        email: "emp.role.check@example.com",
        payroll_clerk_id: "user_payroll_emp_role_check",
        payroll_issuer: payroll_issuer,
        payroll_user_id: 202,
        shared_staff_login_migrated_at: 1.hour.ago
      )
      emp_token = jwt_with_issuer(payroll_issuer, sub: employee_user.payroll_clerk_id)
      allow(PayrollStaffAuthClient).to receive(:verify)
        .and_return(payroll_ok_result(user: employee_user, tax_role: "admin"))

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{emp_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("tax_role_mismatch")

      get "/api/v1/admin/users", headers: { "Authorization" => "Bearer #{emp_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("tax_role_mismatch")

      # Once both sides agree on 'employee', staff routes succeed and admin routes stay denied
      allow(PayrollStaffAuthClient).to receive(:verify)
        .and_return(payroll_ok_result(user: employee_user, tax_role: "employee"))

      get "/api/v1/service_types", headers: { "Authorization" => "Bearer #{emp_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:ok)

      get "/api/v1/admin/users", headers: { "Authorization" => "Bearer #{emp_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("admin_required")
    end

    it "denies the next protected request immediately when Payroll revokes the grant (no caching)" do
      token = jwt_with_issuer(payroll_issuer, sub: staff_user.payroll_clerk_id)
      allow(PayrollStaffAuthClient).to receive(:verify).and_return(
        payroll_ok_result(user: staff_user, tax_role: "admin"),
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
        .and_return(payroll_ok_result(user: staff_user, tax_role: "admin"))

      get "/api/v1/service_types", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("account_terminated")
    end
  end

  describe "First-time Tax-only staff invitation, MFA sign-in binding, and client isolation" do
    let!(:admin_user) do
      create(
        :user,
        :admin,
        clerk_id: "user_legacy_admin_inviter",
        email: "admin.inviter@example.com",
        payroll_clerk_id: "user_payroll_admin_inviter",
        payroll_issuer: payroll_issuer,
        payroll_user_id: 500,
        shared_staff_login_migrated_at: 1.day.ago
      )
    end

    it "invites a new Tax-only staff member, enforces MFA + explicit tax_user_id grant, binds atomically on first sign-in, and preserves access without a Payroll role" do
      admin_token = jwt_with_issuer(payroll_issuer, sub: admin_user.payroll_clerk_id)
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: admin_token, origin: allowed_origin)
        .and_return(payroll_ok_result(user: admin_user, tax_role: "admin"))

      # 1. Admin invites brand-new Tax-only staff member (no legacy Tax Clerk account)
      post "/api/v1/admin/users",
           params: {
             email: "new.tax.only@example.com",
             first_name: "Nadia",
             last_name: "Preparer",
             role: "employee"
           },
           headers: { "Authorization" => "Bearer #{admin_token}", "Origin" => allowed_origin }

      expect(response).to have_http_status(:created)
      invited_payload = JSON.parse(response.body).fetch("user")
      invited_user = User.find(invited_payload["id"])
      expect(invited_user.clerk_id).to start_with(User::PAYROLL_ONLY_CLERK_ID_PREFIX)
      expect(invited_user.payroll_clerk_id).to be_nil
      expect(invited_payload["is_pending"]).to eq(true)
      expect(invited_payload["is_active"]).to eq(false)
      expect(invited_payload["awaiting_payroll_link"]).to eq(true)
      expect(invited_payload["identity_mode"]).to eq("payroll_only")

      # 2. Same-email user on legacy Tax Clerk is fenced and CANNOT bind by email
      legacy_same_email_token = jwt_with_issuer(tax_issuer, sub: "user_tax_attacker_same_email")
      allow(ClerkAuth).to receive(:verify)
        .with(legacy_same_email_token)
        .and_return({ "sub" => "user_tax_attacker_same_email", "email" => invited_user.email })

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{legacy_same_email_token}" }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("legacy_staff_auth_fenced")
      expect(invited_user.reload.clerk_id).to start_with(User::PAYROLL_ONLY_CLERK_ID_PREFIX)

      # 3. Forged legacy Clerk token claiming sub == payroll_only_* is rejected immediately
      forged_sentinel_token = jwt_with_issuer(tax_issuer, sub: invited_user.clerk_id)
      allow(ClerkAuth).to receive(:verify)
        .with(forged_sentinel_token)
        .and_return({ "sub" => invited_user.clerk_id, "email" => invited_user.email })

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{forged_sentinel_token}" }
      expect(response).to have_http_status(:unauthorized)
      expect(JSON.parse(response.body)["code"]).to eq("invalid_token")

      # 4. Before MFA enrollment, Payroll denies and Tax does NOT bind the invited row
      staff_token = jwt_with_issuer(payroll_issuer, sub: "user_payroll_nadia")
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: staff_token, origin: allowed_origin)
        .and_return(
          PayrollStaffAuthClient::Result.new(
            authorized: false,
            status: :forbidden,
            code: "mfa_enrollment_required",
            error: PayrollStaffAuthClient::DENIAL_MESSAGES["mfa_enrollment_required"]
          )
        )

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{staff_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("mfa_enrollment_required")
      expect(invited_user.reload.payroll_clerk_id).to be_nil

      # 5. Same-email Payroll user WITHOUT matching tax_user_id CANNOT bind the invited row
      imposter_payroll_token = jwt_with_issuer(payroll_issuer, sub: "user_payroll_imposter")
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: imposter_payroll_token, origin: allowed_origin)
        .and_return(
          PayrollStaffAuthClient::Result.new(
            authorized: true,
            status: :ok,
            issuer: payroll_issuer,
            clerk_id: "user_payroll_imposter",
            payroll_user_id: 998,
            tax_role: "employee",
            tax_user_id: nil,
            mfa_verified: true
          )
        )

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{imposter_payroll_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("tax_staff_link_missing")
      expect(invited_user.reload.payroll_clerk_id).to be_nil

      # 6. Payroll grant with mismatched tax_role (admin != employee) is refused WITHOUT binding
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: staff_token, origin: allowed_origin)
        .and_return(
          PayrollStaffAuthClient::Result.new(
            authorized: true,
            status: :ok,
            issuer: payroll_issuer,
            clerk_id: "user_payroll_nadia",
            payroll_user_id: 601,
            grant_id: 6001,
            tax_role: "admin",
            tax_user_id: invited_user.id,
            mfa_verified: true
          )
        )

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{staff_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("tax_role_mismatch")
      expect(invited_user.reload.payroll_clerk_id).to be_nil

      # 7. After MFA enrollment and verified Tax-only grant matching tax_user_id & tax_role,
      #    first sign-in binds atomically, audits, and grants approved practice work access
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: staff_token, origin: allowed_origin)
        .and_return(
          PayrollStaffAuthClient::Result.new(
            authorized: true,
            status: :ok,
            issuer: payroll_issuer,
            clerk_id: "user_payroll_nadia",
            payroll_user_id: 601,
            grant_id: 6001,
            tax_role: "employee",
            tax_user_id: invited_user.id,
            mfa_verified: true
          )
        )

      expect {
        post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{staff_token}", "Origin" => allowed_origin }
      }.to change { AuditLog.where(auditable: invited_user, action: "updated").count }.by(1)

      expect(response).to have_http_status(:ok)
      me_body = JSON.parse(response.body)
      expect(me_body.dig("user", "id")).to eq(invited_user.id)
      expect(me_body.dig("user", "role")).to eq("employee")
      expect(me_body.dig("user", "is_staff")).to eq(true)
      expect(me_body.dig("user", "auth_issuer")).to eq("payroll")

      invited_user.reload
      expect(invited_user.payroll_clerk_id).to eq("user_payroll_nadia")
      expect(invited_user.payroll_issuer).to eq(payroll_issuer)
      expect(invited_user.payroll_user_id).to eq(601)
      expect(invited_user.payroll_grant_id).to eq(6001)
      expect(invited_user.shared_staff_login_migrated_at).to be_present
      expect(invited_user).to be_activated_identity
      expect(invited_user).not_to be_awaiting_payroll_link

      binding_audit = AuditLog.where(auditable: invited_user, action: "updated").last
      expect(binding_audit.metadata).to include("Bound first-time shared Payroll staff identity")
      expect(binding_audit.changes_made["payroll_clerk_id"]).to eq("from" => nil, "to" => "user_payroll_nadia")
      expect(binding_audit.changes_made["payroll_grant_id"]).to eq("from" => nil, "to" => 6001)
      binding_audit.changes_made.each_value do |change|
        expect(change["from"]).not_to be_a(Hash)
        expect(change["to"]).not_to be_a(Hash)
      end

      # Approved practice work succeeds (even with no Payroll app role — independently valid Tax grant)
      get "/api/v1/service_types", headers: { "Authorization" => "Bearer #{staff_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:ok)

      # Admin routes remain denied for employee role
      get "/api/v1/admin/users", headers: { "Authorization" => "Bearer #{staff_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("admin_required")

      # Client portal routes remain denied on Payroll issuer
      get "/api/v1/portal/dashboard", headers: { "Authorization" => "Bearer #{staff_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("client_issuer_required")
    end

    it "never auto-binds a legacy staff user, pending client, or terminated payroll_only staff via tax_user_id" do
      legacy_staff = create(:user, :employee, clerk_id: "user_legacy_unmigrated_1", email: "legacy.unmigrated@example.com")
      legacy_token = jwt_with_issuer(payroll_issuer, sub: "user_payroll_try_legacy")
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: legacy_token, origin: allowed_origin)
        .and_return(
          PayrollStaffAuthClient::Result.new(
            authorized: true,
            status: :ok,
            issuer: payroll_issuer,
            clerk_id: "user_payroll_try_legacy",
            payroll_user_id: 701,
            tax_role: "employee",
            tax_user_id: legacy_staff.id,
            mfa_verified: true
          )
        )

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{legacy_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("tax_staff_link_missing")
      expect(legacy_staff.reload.payroll_clerk_id).to be_nil

      pending_client = create(:user, role: "client", clerk_id: "pending_client_payroll_try", email: "pending.client.try@example.com")
      client_try_token = jwt_with_issuer(payroll_issuer, sub: "user_payroll_try_client")
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: client_try_token, origin: allowed_origin)
        .and_return(
          PayrollStaffAuthClient::Result.new(
            authorized: true,
            status: :ok,
            issuer: payroll_issuer,
            clerk_id: "user_payroll_try_client",
            payroll_user_id: 702,
            tax_role: "employee",
            tax_user_id: pending_client.id,
            mfa_verified: true
          )
        )

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{client_try_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("tax_staff_role_required")
      expect(pending_client.reload.payroll_clerk_id).to be_nil

      terminated_invite = create(:user, :employee, clerk_id: User.generate_payroll_only_clerk_id, email: "terminated.invite@example.com")
      terminated_invite.terminate!(by: admin_user, reason: "Withdrawn offer")
      term_token = jwt_with_issuer(payroll_issuer, sub: "user_payroll_try_term")
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: term_token, origin: allowed_origin)
        .and_return(
          PayrollStaffAuthClient::Result.new(
            authorized: true,
            status: :ok,
            issuer: payroll_issuer,
            clerk_id: "user_payroll_try_term",
            payroll_user_id: 703,
            tax_role: "employee",
            tax_user_id: terminated_invite.id,
            mfa_verified: true
          )
        )

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{term_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("account_terminated")
      expect(terminated_invite.reload.payroll_clerk_id).to be_nil
    end

    it "keeps freshly invited clients on the current Tax client portal entry point while shared staff login is enabled" do
      admin_token = jwt_with_issuer(payroll_issuer, sub: admin_user.payroll_clerk_id)
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: admin_token, origin: allowed_origin)
        .and_return(payroll_ok_result(user: admin_user, tax_role: "admin"))

      client_record = Client.create!(
        first_name: "Fresh",
        last_name: "Client",
        email: "fresh.client@example.com",
        phone: "671-555-0199"
      )

      post "/api/v1/admin/users",
           params: {
             email: "fresh.client@example.com",
             first_name: "Fresh",
             last_name: "Client",
             role: "client",
             client_id: client_record.id
           },
           headers: { "Authorization" => "Bearer #{admin_token}", "Origin" => allowed_origin }

      expect(response).to have_http_status(:created)
      client_user = User.find(JSON.parse(response.body).dig("user", "id"))
      expect(client_user.clerk_id).to start_with("pending_")
      expect(client_user.identity_mode).to eq("legacy")

      # Client signs in through Tax Clerk -> binds and accesses /portal/dashboard
      client_token = jwt_with_issuer(tax_issuer, sub: "user_tax_fresh_client_1")
      allow(ClerkAuth).to receive(:verify)
        .with(client_token)
        .and_return({ "sub" => "user_tax_fresh_client_1", "email" => "fresh.client@example.com" })

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{client_token}" }
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body).dig("user", "role")).to eq("client")
      expect(JSON.parse(response.body).dig("user", "auth_issuer")).to eq("legacy")
      expect(client_user.reload.clerk_id).to eq("user_tax_fresh_client_1")

      get "/api/v1/portal/dashboard", headers: { "Authorization" => "Bearer #{client_token}" }
      expect(response).to have_http_status(:ok)

      # Client cannot enter staff/admin routes
      get "/api/v1/admin/users", headers: { "Authorization" => "Bearer #{client_token}" }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("admin_required")
    end

    it "enforces issuer boundaries immediately across audited client <-> staff role transitions" do
      admin_token = jwt_with_issuer(payroll_issuer, sub: admin_user.payroll_clerk_id)
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: admin_token, origin: allowed_origin)
        .and_return(payroll_ok_result(user: admin_user, tax_role: "admin"))

      # Client -> staff transition invalidates old Tax client session immediately
      client_record = Client.create!(first_name: "Casey", last_name: "Transition", email: "casey.trans@example.com", phone: "671-555-0188")
      client_user = create(:user, role: "client", client: client_record, clerk_id: "user_tax_casey_client", email: "casey.trans@example.com")

      patch "/api/v1/admin/users/#{client_user.id}",
            params: { role: "employee", transition_to_shared_staff: true },
            headers: { "Authorization" => "Bearer #{admin_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:ok)

      old_client_token = jwt_with_issuer(tax_issuer, sub: "user_tax_casey_client")
      allow(ClerkAuth).to receive(:verify)
        .with(old_client_token)
        .and_return({ "sub" => "user_tax_casey_client", "email" => "casey.trans@example.com" })

      # Old Tax client session CANNOT carry over into staff access or rebind by email
      get "/api/v1/service_types", headers: { "Authorization" => "Bearer #{old_client_token}" }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("legacy_staff_auth_fenced")

      # Explicit Payroll grant with matching tax_user_id + tax_role + MFA binds and unlocks staff access
      casey_payroll_token = jwt_with_issuer(payroll_issuer, sub: "user_payroll_casey")
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: casey_payroll_token, origin: allowed_origin)
        .and_return(
          PayrollStaffAuthClient::Result.new(
            authorized: true,
            status: :ok,
            issuer: payroll_issuer,
            clerk_id: "user_payroll_casey",
            payroll_user_id: 808,
            grant_id: 8008,
            tax_role: "employee",
            tax_user_id: client_user.id,
            mfa_verified: true
          )
        )

      get "/api/v1/service_types", headers: { "Authorization" => "Bearer #{casey_payroll_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:ok)

      # Migrated legacy staff -> client (with explicit unlink + revocation confirmation) revokes Payroll access immediately
      client_record_2 = Client.create!(first_name: "Morgan", last_name: "Back", email: "morgan.back@example.com", phone: "671-555-0177")
      migrated_staff = create(
        :user,
        :employee,
        client: client_record_2,
        clerk_id: "user_tax_morgan_legacy",
        email: "morgan.back@example.com",
        payroll_clerk_id: "user_payroll_morgan",
        payroll_issuer: payroll_issuer,
        payroll_user_id: 809,
        payroll_grant_id: 8009,
        shared_staff_login_migrated_at: 1.day.ago
      )

      patch "/api/v1/admin/users/#{migrated_staff.id}",
            params: { role: "client", unlink_payroll_identity: true, confirm_payroll_grant_revoked: true },
            headers: { "Authorization" => "Bearer #{admin_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:ok)

      morgan_payroll_token = jwt_with_issuer(payroll_issuer, sub: "user_payroll_morgan")
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: morgan_payroll_token, origin: allowed_origin)
        .and_return(
          PayrollStaffAuthClient::Result.new(
            authorized: true,
            status: :ok,
            issuer: payroll_issuer,
            clerk_id: "user_payroll_morgan",
            payroll_user_id: 809,
            grant_id: 8009,
            tax_role: "employee",
            tax_user_id: migrated_staff.id,
            mfa_verified: true
          )
        )

      get "/api/v1/service_types", headers: { "Authorization" => "Bearer #{morgan_payroll_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("tax_staff_role_required")

      # Bound Tax client login works on /portal/dashboard
      morgan_tax_token = jwt_with_issuer(tax_issuer, sub: "user_tax_morgan_legacy")
      allow(ClerkAuth).to receive(:verify)
        .with(morgan_tax_token)
        .and_return({ "sub" => "user_tax_morgan_legacy", "email" => "morgan.back@example.com" })

      get "/api/v1/portal/dashboard", headers: { "Authorization" => "Bearer #{morgan_tax_token}" }
      expect(response).to have_http_status(:ok)
    end

    it "rejects first-time Payroll staff binding when payroll_user_id is missing" do
      pending_staff = create(:user, :employee, clerk_id: User.generate_payroll_only_clerk_id, email: "missing.puid@example.com")
      token = jwt_with_issuer(payroll_issuer, sub: "user_payroll_missing_puid")
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: token, origin: allowed_origin)
        .and_return(
          PayrollStaffAuthClient::Result.new(
            authorized: true,
            status: :ok,
            issuer: payroll_issuer,
            clerk_id: "user_payroll_missing_puid",
            payroll_user_id: nil,
            grant_id: 9101,
            tax_role: "employee",
            tax_user_id: pending_staff.id,
            mfa_verified: true
          )
        )

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("tax_staff_link_missing")
      expect(pending_staff.reload.payroll_clerk_id).to be_nil
      expect(pending_staff.payroll_grant_id).to be_nil
    end

    it "prevents a prior Payroll grant from silently rebinding after a staff -> client -> staff round trip while allowing a fresh grant" do
      admin_token = jwt_with_issuer(payroll_issuer, sub: admin_user.payroll_clerk_id)
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: admin_token, origin: allowed_origin)
        .and_return(payroll_ok_result(user: admin_user, tax_role: "admin", grant_id: 5000))

      client_record = Client.create!(first_name: "Round", last_name: "Trip", email: "round.trip@example.com", phone: "671-555-0166")
      migrated_staff = create(
        :user,
        :employee,
        client: client_record,
        clerk_id: "user_tax_roundtrip",
        email: "round.trip@example.com",
        payroll_clerk_id: "user_payroll_roundtrip",
        payroll_issuer: payroll_issuer,
        payroll_user_id: 855,
        payroll_grant_id: nil,
        shared_staff_login_migrated_at: 1.day.ago
      )

      # 1. Existing migrated staff signs in -> payroll_grant_id (8501) is backfilled automatically
      staff_token = jwt_with_issuer(payroll_issuer, sub: "user_payroll_roundtrip")
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: staff_token, origin: allowed_origin)
        .and_return(
          PayrollStaffAuthClient::Result.new(
            authorized: true,
            status: :ok,
            issuer: payroll_issuer,
            clerk_id: "user_payroll_roundtrip",
            payroll_user_id: 855,
            grant_id: 8501,
            tax_role: "employee",
            tax_user_id: migrated_staff.id,
            mfa_verified: true
          )
        )

      get "/api/v1/service_types", headers: { "Authorization" => "Bearer #{staff_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:ok)
      expect(migrated_staff.reload.payroll_grant_id).to eq(8501)

      # 2. Admin unlinks staff -> client (with explicit revocation confirmation)
      patch "/api/v1/admin/users/#{migrated_staff.id}",
            params: { role: "client", unlink_payroll_identity: true, confirm_payroll_grant_revoked: true },
            headers: { "Authorization" => "Bearer #{admin_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:ok)
      expect(migrated_staff.reload.unlinked_payroll_grant_ids).to eq([ 8501 ])
      expect(migrated_staff.last_unlinked_payroll_user_id).to eq(855)

      # 3. Later admin promotes client -> staff (transition_to_shared_staff)
      patch "/api/v1/admin/users/#{migrated_staff.id}",
            params: { role: "employee", transition_to_shared_staff: true },
            headers: { "Authorization" => "Bearer #{admin_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:ok)
      expect(migrated_staff.reload.clerk_id).to start_with(User::PAYROLL_ONLY_CLERK_ID_PREFIX)

      # 4. If the OLD Payroll grant (8501) was never revoked on Payroll, Tax MUST reject it with 403 tax_grant_revoked
      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{staff_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("tax_grant_revoked")
      expect(migrated_staff.reload.payroll_clerk_id).to be_nil
      expect(migrated_staff.payroll_grant_id).to be_nil

      # 5. Once Payroll issues a FRESH grant (8502), rebinding succeeds and records the new grant_id
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: staff_token, origin: allowed_origin)
        .and_return(
          PayrollStaffAuthClient::Result.new(
            authorized: true,
            status: :ok,
            issuer: payroll_issuer,
            clerk_id: "user_payroll_roundtrip",
            payroll_user_id: 855,
            grant_id: 8502,
            tax_role: "employee",
            tax_user_id: migrated_staff.id,
            mfa_verified: true
          )
        )

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{staff_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:ok)
      migrated_staff.reload
      expect(migrated_staff.payroll_clerk_id).to eq("user_payroll_roundtrip")
      expect(migrated_staff.payroll_grant_id).to eq(8502)

      # 6. Even after rebinding, presenting the tombstoned grant (8501) on an already-linked user is STILL rejected
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: staff_token, origin: allowed_origin)
        .and_return(
          PayrollStaffAuthClient::Result.new(
            authorized: true,
            status: :ok,
            issuer: payroll_issuer,
            clerk_id: "user_payroll_roundtrip",
            payroll_user_id: 855,
            grant_id: 8501,
            tax_role: "employee",
            tax_user_id: migrated_staff.id,
            mfa_verified: true
          )
        )

      get "/api/v1/service_types", headers: { "Authorization" => "Bearer #{staff_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("tax_grant_revoked")
    end

    it "fails closed with 403 tax_grant_revoked when an unlinked user without recorded grant_id attempts to rebind without a grant_id" do
      repromoted = create(
        :user,
        :employee,
        clerk_id: User.generate_payroll_only_clerk_id,
        email: "unlinked.nogrant@example.com",
        unlinked_payroll_grant_ids: [],
        last_unlinked_payroll_user_id: 866
      )
      token = jwt_with_issuer(payroll_issuer, sub: "user_payroll_nogrant")
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: token, origin: allowed_origin)
        .and_return(
          PayrollStaffAuthClient::Result.new(
            authorized: true,
            status: :ok,
            issuer: payroll_issuer,
            clerk_id: "user_payroll_nogrant",
            payroll_user_id: 866,
            grant_id: nil,
            tax_role: "employee",
            tax_user_id: repromoted.id,
            mfa_verified: true
          )
        )

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("tax_grant_revoked")
      expect(repromoted.reload.payroll_clerk_id).to be_nil
    end

    it "fails closed with 403 tax_grant_revoked when an unlinked user without recorded grant_id attempts to rebind with a grant_id for the same payroll_user_id" do
      repromoted = create(
        :user,
        :employee,
        clerk_id: User.generate_payroll_only_clerk_id,
        email: "unlinked.sameuser@example.com",
        unlinked_payroll_grant_ids: [],
        last_unlinked_payroll_user_id: 877
      )
      token = jwt_with_issuer(payroll_issuer, sub: "user_payroll_sameuser")
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: token, origin: allowed_origin)
        .and_return(
          PayrollStaffAuthClient::Result.new(
            authorized: true,
            status: :ok,
            issuer: payroll_issuer,
            clerk_id: "user_payroll_sameuser",
            payroll_user_id: 877,
            grant_id: 9877,
            tax_role: "employee",
            tax_user_id: repromoted.id,
            mfa_verified: true
          )
        )

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("tax_grant_revoked")
      expect(repromoted.reload.payroll_clerk_id).to be_nil
    end

    it "allows staff -> staff Payroll unlink via PATCH /api/v1/admin/users/:id and lets a new Payroll grant rebind cleanly" do
      admin = create(:user, :admin, clerk_id: "user_tax_admin_rebind")
      staff = create(
        :user,
        :employee,
        clerk_id: User.generate_payroll_only_clerk_id,
        email: "rebind.req@example.com",
        payroll_clerk_id: "user_payroll_old_sub",
        payroll_issuer: payroll_issuer,
        payroll_user_id: 888,
        payroll_grant_id: 8801,
        shared_staff_login_migrated_at: 1.day.ago
      )
      admin_token = jwt_with_issuer(tax_issuer, sub: admin.clerk_id)
      allow(ClerkAuth).to receive(:verify).with(admin_token).and_return({ "sub" => admin.clerk_id, "email" => admin.email })

      patch "/api/v1/admin/users/#{staff.id}",
            params: { unlink_payroll_identity: true, confirm_payroll_grant_revoked: true },
            headers: { "Authorization" => "Bearer #{admin_token}" },
            as: :json
      expect(response).to have_http_status(:ok)
      body = JSON.parse(response.body)
      expect(body.dig("user", "awaiting_payroll_link")).to eq(true)
      expect(staff.reload.unlinked_payroll_grant_ids).to eq([ 8801 ])

      # Old tombstoned grant_id 8801 stays blocked
      old_token = jwt_with_issuer(payroll_issuer, sub: "user_payroll_old_sub")
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: old_token, origin: allowed_origin)
        .and_return(
          PayrollStaffAuthClient::Result.new(
            authorized: true,
            status: :ok,
            issuer: payroll_issuer,
            clerk_id: "user_payroll_old_sub",
            payroll_user_id: 888,
            grant_id: 8801,
            tax_role: "employee",
            tax_user_id: staff.id,
            mfa_verified: true
          )
        )
      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{old_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("tax_grant_revoked")

      # Fresh Payroll grant_id 8802 rebinds cleanly
      new_token = jwt_with_issuer(payroll_issuer, sub: "user_payroll_new_sub")
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: new_token, origin: allowed_origin)
        .and_return(
          PayrollStaffAuthClient::Result.new(
            authorized: true,
            status: :ok,
            issuer: payroll_issuer,
            clerk_id: "user_payroll_new_sub",
            payroll_user_id: 889,
            grant_id: 8802,
            tax_role: "employee",
            tax_user_id: staff.id,
            mfa_verified: true
          )
        )
      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{new_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:ok)
      expect(staff.reload.payroll_grant_id).to eq(8802)
      expect(staff.payroll_clerk_id).to eq("user_payroll_new_sub")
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
