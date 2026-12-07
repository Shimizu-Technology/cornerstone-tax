# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Staff legacy access fence, live clock continuity, and rehearsed rollback", type: :request do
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

  def jwt_with_issuer(issuer, sub:)
    JWT.encode({ iss: issuer, sub: sub, exp: 10.minutes.from_now.to_i }, nil, "none")
  end

  def payroll_ok_result(user:, tax_role: user.role)
    PayrollStaffAuthClient::Result.new(
      authorized: true,
      status: :ok,
      issuer: payroll_issuer,
      clerk_id: user.payroll_clerk_id,
      payroll_user_id: user.payroll_user_id,
      grant_id: user.payroll_grant_id,
      tax_role: tax_role,
      tax_user_id: user.id,
      mfa_verified: true
    )
  end

  describe "controller authentication audit" do
    it "routes every non-public, non-shared-secret API v1 controller through TaxRequestAuthenticator" do
      Rails.application.eager_load!

      public_controllers = %w[
        Api::V1::BaseController
        Api::V1::ContactController
        Api::V1::IntakeController
        Api::V1::IntakeDocumentsController
        Api::V1::WorkflowStagesController
      ]
      shared_secret_controllers = %w[
        Api::V1::Payroll::TimeSummariesController
        Api::V1::Payroll::WorkHoursController
        Api::V1::Payroll::WorkChoicesController
        Api::V1::Payroll::StaffTimeHistoriesController
      ]
      direct_authenticator_controllers = %w[
        Api::V1::AuthController
      ]

      api_v1_controllers = ApplicationController.descendants.select do |klass|
        klass.name&.start_with?("Api::V1::")
      end

      expect(api_v1_controllers).not_to be_empty

      unconditional_before_filters = lambda do |klass|
        klass._process_action_callbacks.select do |cb|
          next false unless cb.kind == :before
          next false if Array(cb.instance_variable_get(:@if)).any?

          Array(cb.instance_variable_get(:@unless)).all? do |condition|
            condition.is_a?(AbstractController::Callbacks::ActionFilter) &&
              condition.instance_variable_get(:@conditional_key) == :except &&
              condition.instance_variable_get(:@actions).empty?
          end
        end.map(&:filter)
      end

      api_v1_controllers.each do |controller_class|
        name = controller_class.name
        next if public_controllers.include?(name) ||
                shared_secret_controllers.include?(name) ||
                direct_authenticator_controllers.include?(name)

        expect(controller_class.ancestors).to include(ClerkAuthenticatable),
          "Expected #{name} to include ClerkAuthenticatable"

        unconditional_auth_filters = unconditional_before_filters.call(controller_class) &
                                     %i[authenticate_user! require_staff! require_admin! require_client!]

        expect(unconditional_auth_filters).not_to be_empty,
          "Expected #{name} to enforce TaxRequestAuthenticator via an unconditional before_action auth filter"
      end

      expect(unconditional_before_filters.call(Api::V1::ServiceTypesController))
        .to include(:authenticate_user!, :require_staff!)
    end

    it "rejects client tokens with 403 staff_required and Cache-Control: no-store on GET /api/v1/service_types while allowing staff" do
      client_record = Client.create!(
        first_name: "Portal",
        last_name: "Client",
        email: "portal.service.types@example.com",
        phone: "671-555-0190"
      )
      client_user = create(
        :user,
        role: "client",
        client: client_record,
        clerk_id: "user_tax_client_service_types",
        email: "portal.service.types@example.com"
      )
      staff_user = create(
        :user,
        :employee,
        clerk_id: "user_tax_staff_service_types",
        email: "staff.service.types@example.com",
        payroll_clerk_id: "user_payroll_staff_service_types",
        payroll_issuer: payroll_issuer,
        payroll_user_id: 9701,
        payroll_grant_id: 9801,
        shared_staff_login_migrated_at: 1.hour.ago
      )

      client_token = jwt_with_issuer(tax_issuer, sub: client_user.clerk_id)
      allow(ClerkAuth).to receive(:verify)
        .with(client_token)
        .and_return({ "sub" => client_user.clerk_id, "email" => client_user.email })

      get "/api/v1/service_types", headers: { "Authorization" => "Bearer #{client_token}" }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("staff_required")
      expect(response.headers["Cache-Control"]).to include("no-store")

      staff_token = jwt_with_issuer(payroll_issuer, sub: staff_user.payroll_clerk_id)
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: staff_token, origin: allowed_origin)
        .and_return(payroll_ok_result(user: staff_user, tax_role: "employee"))

      get "/api/v1/service_types", headers: { "Authorization" => "Bearer #{staff_token}", "Origin" => allowed_origin }
      expect(response).to have_http_status(:ok)
    end
  end

  describe "legacy access fence across staff, clock, schedule, approval, and admin endpoints" do
    let!(:migrated_employee) do
      create(
        :user,
        :employee,
        clerk_id: "user_tax_migrated_emp_fence",
        email: "migrated.emp.fence@example.com",
        payroll_clerk_id: "user_payroll_migrated_emp_fence",
        payroll_issuer: payroll_issuer,
        payroll_user_id: 9101,
        payroll_grant_id: 9201,
        shared_staff_login_migrated_at: 2.hours.ago
      )
    end

    let!(:migrated_admin) do
      create(
        :user,
        :admin,
        clerk_id: "user_tax_migrated_admin_fence",
        email: "migrated.admin.fence@example.com",
        payroll_clerk_id: "user_payroll_migrated_admin_fence",
        payroll_issuer: payroll_issuer,
        payroll_user_id: 9102,
        payroll_grant_id: 9202,
        shared_staff_login_migrated_at: 2.hours.ago
      )
    end

    let!(:pending_entry) do
      create(
        :time_entry,
        user: migrated_employee,
        status: "completed",
        approval_status: "pending",
        entry_method: "clock",
        hours: 4.0
      )
    end

    it "rejects migrated staff legacy Tax JWTs with 403 legacy_staff_auth_fenced and Cache-Control: no-store across all staff/clock/approval/admin endpoints" do
      legacy_admin_token = jwt_with_issuer(tax_issuer, sub: migrated_admin.clerk_id)
      allow(ClerkAuth).to receive(:verify)
        .with(legacy_admin_token)
        .and_return({ "sub" => migrated_admin.clerk_id, "email" => migrated_admin.email })

      legacy_headers = { "Authorization" => "Bearer #{legacy_admin_token}" }

      endpoints = [
        [ :post, "/api/v1/auth/me", {} ],
        [ :get, "/api/v1/admin/users", {} ],
        [ :get, "/api/v1/admin/settings", {} ],
        [ :get, "/api/v1/admin/hours_report", { start_date: Date.current.iso8601, end_date: Date.current.iso8601 } ],
        [ :get, "/api/v1/time_entries", {} ],
        [ :get, "/api/v1/time_entries/current_status", {} ],
        [ :post, "/api/v1/time_entries/clock_in", {} ],
        [ :post, "/api/v1/time_entries/clock_out", {} ],
        [ :post, "/api/v1/time_entries/start_break", {} ],
        [ :post, "/api/v1/time_entries/end_break", {} ],
        [ :get, "/api/v1/time_entries/pending_approvals", {} ],
        [ :post, "/api/v1/time_entries/#{pending_entry.id}/approve", {} ],
        [ :post, "/api/v1/time_entries/#{pending_entry.id}/deny", {} ],
        [ :post, "/api/v1/time_entries/bulk_approve", { entry_ids: [ pending_entry.id ] } ],
        [ :get, "/api/v1/time_entries/whos_working", {} ],
        [ :get, "/api/v1/schedules", {} ],
        [ :get, "/api/v1/schedules/my_schedule", {} ],
        [ :delete, "/api/v1/schedules/clear_week", { week: Date.current.beginning_of_week(:sunday).iso8601 } ],
        [ :get, "/api/v1/work_summary", {} ],
        [ :get, "/api/v1/time_period_locks", {} ],
        [ :get, "/api/v1/audit_logs", {} ]
      ]

      endpoints.each do |verb, path, req_params|
        public_send(verb, path, params: req_params, headers: legacy_headers)

        expect(response).to have_http_status(:forbidden), "Expected 403 for #{verb.upcase} #{path}, got #{response.status}"
        expect(JSON.parse(response.body)["code"]).to eq("legacy_staff_auth_fenced"),
          "Expected legacy_staff_auth_fenced for #{verb.upcase} #{path}, got #{response.body}"
        expect(response.headers["Cache-Control"]).to include("no-store"),
          "Expected Cache-Control: no-store for #{verb.upcase} #{path}"
      end
    end

    it "requires admin role on DELETE /api/v1/schedules/clear_week for Payroll-authenticated employees" do
      emp_payroll_token = jwt_with_issuer(payroll_issuer, sub: migrated_employee.payroll_clerk_id)
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: emp_payroll_token, origin: allowed_origin)
        .and_return(payroll_ok_result(user: migrated_employee, tax_role: "employee"))

      delete "/api/v1/schedules/clear_week",
             params: { week: Date.current.beginning_of_week(:sunday).iso8601 },
             headers: { "Authorization" => "Bearer #{emp_payroll_token}", "Origin" => allowed_origin }

      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("admin_required")
    end
  end

  describe "live Tax clock session completion across migration to Payroll shared staff" do
    let!(:migrated_employee) do
      create(
        :user,
        :employee,
        clerk_id: "user_tax_clock_emp",
        email: "clock.emp@example.com",
        payroll_clerk_id: "user_payroll_clock_emp",
        payroll_issuer: payroll_issuer,
        payroll_user_id: 9301,
        payroll_grant_id: 9401,
        shared_staff_login_migrated_at: 30.minutes.ago
      )
    end

    let!(:migrated_admin) do
      create(
        :user,
        :admin,
        clerk_id: "user_tax_clock_admin",
        email: "clock.admin@example.com",
        payroll_clerk_id: "user_payroll_clock_admin",
        payroll_issuer: payroll_issuer,
        payroll_user_id: 9302,
        payroll_grant_id: 9402,
        shared_staff_login_migrated_at: 30.minutes.ago
      )
    end

    it "fences legacy clock calls while allowing Payroll shared staff sign-in to see, finish, and review the open pre-migration Tax clock session under the same user_id" do
      # Pre-migration live Tax clock session started 2 hours ago (unscheduled -> requires review on clock-out)
      started_at = 2.hours.ago
      guam_start = started_at.in_time_zone(TimeClockService::BUSINESS_TIMEZONE)
      open_entry = TimeEntry.create!(
        user: migrated_employee,
        work_date: guam_start.to_date,
        start_time: guam_start,
        clock_in_at: started_at,
        entry_method: "clock",
        status: "clocked_in",
        hours: 0,
        unscheduled_clock_in: true
      )

      # 1. Old legacy Tax JWT is fenced on clock endpoints and leaves the open session intact
      legacy_emp_token = jwt_with_issuer(tax_issuer, sub: migrated_employee.clerk_id)
      allow(ClerkAuth).to receive(:verify)
        .with(legacy_emp_token)
        .and_return({ "sub" => migrated_employee.clerk_id, "email" => migrated_employee.email })

      get "/api/v1/time_entries/current_status", headers: { "Authorization" => "Bearer #{legacy_emp_token}" }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("legacy_staff_auth_fenced")

      post "/api/v1/time_entries/clock_out",
           params: { time_entry_id: open_entry.id, description: "Should be blocked" },
           headers: { "Authorization" => "Bearer #{legacy_emp_token}" }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("legacy_staff_auth_fenced")
      expect(open_entry.reload.status).to eq("clocked_in")

      # 2. Employee signs in via Payroll shared staff session -> sees open clock session and clocks out
      payroll_emp_token = jwt_with_issuer(payroll_issuer, sub: migrated_employee.payroll_clerk_id)
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: payroll_emp_token, origin: allowed_origin)
        .and_return(payroll_ok_result(user: migrated_employee, tax_role: "employee"))

      emp_headers = { "Authorization" => "Bearer #{payroll_emp_token}", "Origin" => allowed_origin }

      get "/api/v1/time_entries/current_status", headers: emp_headers
      expect(response).to have_http_status(:ok)
      status_body = JSON.parse(response.body)
      expect(status_body["clocked_in"]).to eq(true)
      expect(status_body["entry_id"]).to eq(open_entry.id)

      post "/api/v1/time_entries/clock_out",
           params: { time_entry_id: open_entry.id, description: "Completed pre-migration shift via Payroll session" },
           headers: emp_headers
      expect(response).to have_http_status(:ok)

      open_entry.reload
      expect(open_entry.status).to eq("completed")
      expect(open_entry.user_id).to eq(migrated_employee.id)
      expect(open_entry.approval_status).to eq("pending")
      expect(open_entry.description).to eq("Completed pre-migration shift via Payroll session")

      # Audit trail update under same user_id
      expect {
        patch "/api/v1/time_entries/#{open_entry.id}",
              params: { time_entry: { description: "Updated work summary after shared sign-in" } },
              headers: emp_headers
      }.to change { AuditLog.where(auditable: open_entry, user_id: migrated_employee.id, action: "updated").count }.by(1)
      expect(response).to have_http_status(:ok)

      # 3. Migrated admin signs in via Payroll shared staff session -> reviews and approves under same admin user_id
      payroll_admin_token = jwt_with_issuer(payroll_issuer, sub: migrated_admin.payroll_clerk_id)
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: payroll_admin_token, origin: allowed_origin)
        .and_return(payroll_ok_result(user: migrated_admin, tax_role: "admin"))

      admin_headers = { "Authorization" => "Bearer #{payroll_admin_token}", "Origin" => allowed_origin }

      get "/api/v1/time_entries/pending_approvals", headers: admin_headers
      expect(response).to have_http_status(:ok)
      pending_ids = JSON.parse(response.body).fetch("pending_entries").map { |row| row["id"] }
      expect(pending_ids).to include(open_entry.id)

      post "/api/v1/time_entries/#{open_entry.id}/approve",
           params: { note: "Approved after Payroll shared staff sign-in" },
           headers: admin_headers
      expect(response).to have_http_status(:ok)

      open_entry.reload
      expect(open_entry.approval_status).to eq("approved")
      expect(open_entry.approved_by_id).to eq(migrated_admin.id)
      expect(open_entry.user_id).to eq(migrated_employee.id)
    end
  end

  describe "rehearsed staff-only rollback lifecycle (rollout -> active sessions -> rollback)" do
    let!(:migrated_employee) do
      create(
        :user,
        :employee,
        clerk_id: "user_tax_rollback_emp",
        email: "rollback.emp@example.com",
        payroll_clerk_id: "user_payroll_rollback_emp",
        payroll_issuer: payroll_issuer,
        payroll_user_id: 9501,
        payroll_grant_id: 9601,
        shared_staff_login_migrated_at: 1.day.ago
      )
    end

    let!(:migrated_admin) do
      create(
        :user,
        :admin,
        clerk_id: "user_tax_rollback_admin",
        email: "rollback.admin@example.com",
        payroll_clerk_id: "user_payroll_rollback_admin",
        payroll_issuer: payroll_issuer,
        payroll_user_id: 9502,
        payroll_grant_id: 9602,
        shared_staff_login_migrated_at: 1.day.ago
      )
    end

    let!(:terminated_staff) do
      user = create(
        :user,
        :employee,
        clerk_id: "user_tax_rollback_terminated",
        email: "rollback.terminated@example.com"
      )
      user.terminate!(by: migrated_admin, reason: "Separated before rollback")
      user
    end

    let!(:active_client_record) do
      Client.create!(
        first_name: "Active",
        last_name: "Client",
        email: "active.client@example.com",
        phone: "671-555-0111"
      )
    end

    let!(:active_client_user) do
      create(
        :user,
        role: "client",
        client: active_client_record,
        clerk_id: "user_tax_active_client",
        email: "active.client@example.com"
      )
    end

    let!(:pending_client_record) do
      Client.create!(
        first_name: "Pending",
        last_name: "Client",
        email: "pending.client@example.com",
        phone: "671-555-0112"
      )
    end

    let!(:pending_client_user) do
      create(
        :user,
        role: "client",
        client: pending_client_record,
        clerk_id: User.generate_pending_clerk_id,
        email: "pending.client@example.com"
      )
    end

    let!(:post_rollback_client_record) do
      Client.create!(
        first_name: "Later",
        last_name: "Client",
        email: "later.client@example.com",
        phone: "671-555-0113"
      )
    end

    let!(:post_rollback_pending_client) do
      create(
        :user,
        role: "client",
        client: post_rollback_client_record,
        clerk_id: User.generate_pending_clerk_id,
        email: "later.client@example.com"
      )
    end

    it "keeps client sessions/bindings intact, denies Payroll tokens with no-store, preserves verified legacy checks, and lets migrated staff finish an open clock session after rollback" do
      payroll_emp_token = jwt_with_issuer(payroll_issuer, sub: migrated_employee.payroll_clerk_id)
      payroll_admin_token = jwt_with_issuer(payroll_issuer, sub: migrated_admin.payroll_clerk_id)
      active_client_token = jwt_with_issuer(tax_issuer, sub: active_client_user.clerk_id)
      pending_client_token = jwt_with_issuer(tax_issuer, sub: "user_tax_newly_bound_client")
      post_rollback_client_token = jwt_with_issuer(tax_issuer, sub: "user_tax_post_rollback_client")

      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: payroll_emp_token, origin: allowed_origin)
        .and_return(payroll_ok_result(user: migrated_employee, tax_role: "employee"))
      allow(PayrollStaffAuthClient).to receive(:verify)
        .with(token: payroll_admin_token, origin: allowed_origin)
        .and_return(payroll_ok_result(user: migrated_admin, tax_role: "admin"))

      allow(ClerkAuth).to receive(:verify)
        .with(active_client_token)
        .and_return({ "sub" => active_client_user.clerk_id, "email" => active_client_user.email })
      allow(ClerkAuth).to receive(:verify)
        .with(pending_client_token)
        .and_return({ "sub" => "user_tax_newly_bound_client", "email" => pending_client_user.email })
      allow(ClerkAuth).to receive(:verify)
        .with(post_rollback_client_token)
        .and_return({ "sub" => "user_tax_post_rollback_client", "email" => post_rollback_pending_client.email })

      # ── PHASE 1: Rollout ON (PAYROLL_SHARED_STAFF_LOGIN_ENABLED=true) ──
      # Payroll staff session works and starts a live open Tax clock session
      emp_payroll_headers = { "Authorization" => "Bearer #{payroll_emp_token}", "Origin" => allowed_origin }
      admin_payroll_headers = { "Authorization" => "Bearer #{payroll_admin_token}", "Origin" => allowed_origin }

      post "/api/v1/auth/me", headers: emp_payroll_headers
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body).dig("user", "auth_issuer")).to eq("payroll")

      post "/api/v1/time_entries/clock_in", headers: emp_payroll_headers
      expect(response).to have_http_status(:created)
      open_entry_id = JSON.parse(response.body).dig("time_entry", "id")
      open_entry = TimeEntry.find(open_entry_id)
      # Backdate start so completed shift has non-zero duration upon clock-out
      open_entry.update_columns(
        clock_in_at: 90.minutes.ago,
        start_time: 90.minutes.ago.in_time_zone(TimeClockService::BUSINESS_TIMEZONE),
        unscheduled_clock_in: true
      )

      # Active client + freshly invited pending client activate and stay isolated to /portal/*
      get "/api/v1/portal/dashboard", headers: { "Authorization" => "Bearer #{active_client_token}" }
      expect(response).to have_http_status(:ok)

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{pending_client_token}" }
      expect(response).to have_http_status(:ok)
      expect(pending_client_user.reload.clerk_id).to eq("user_tax_newly_bound_client")

      get "/api/v1/portal/dashboard", headers: { "Authorization" => "Bearer #{pending_client_token}" }
      expect(response).to have_http_status(:ok)

      get "/api/v1/time_entries", headers: { "Authorization" => "Bearer #{active_client_token}" }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("staff_required")

      # ── PHASE 2: Staff-only Rollback (PAYROLL_SHARED_STAFF_LOGIN_ENABLED=false) ──
      ENV["PAYROLL_SHARED_STAFF_LOGIN_ENABLED"] = "false"

      # 2a. Payroll-issuer tokens are immediately denied with 403 shared_staff_login_disabled + Cache-Control: no-store
      [
        [ :post, "/api/v1/auth/me", emp_payroll_headers ],
        [ :get, "/api/v1/time_entries/current_status", emp_payroll_headers ],
        [ :post, "/api/v1/time_entries/clock_out", emp_payroll_headers ],
        [ :get, "/api/v1/admin/users", admin_payroll_headers ]
      ].each do |verb, path, req_headers|
        public_send(verb, path, headers: req_headers)
        expect(response).to have_http_status(:forbidden), "Expected 403 after rollback on #{verb.upcase} #{path}"
        expect(JSON.parse(response.body)["code"]).to eq("shared_staff_login_disabled")
        expect(response.headers["Cache-Control"]).to include("no-store")
      end

      # 2b. Active client + rollout-activated client + new pending client activation survive rollback uninterrupted
      get "/api/v1/portal/dashboard", headers: { "Authorization" => "Bearer #{active_client_token}" }
      expect(response).to have_http_status(:ok)
      expect(active_client_user.reload.clerk_id).to eq("user_tax_active_client")

      get "/api/v1/portal/dashboard", headers: { "Authorization" => "Bearer #{pending_client_token}" }
      expect(response).to have_http_status(:ok)
      expect(pending_client_user.reload.clerk_id).to eq("user_tax_newly_bound_client")

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{post_rollback_client_token}" }
      expect(response).to have_http_status(:ok)
      expect(post_rollback_pending_client.reload.clerk_id).to eq("user_tax_post_rollback_client")

      get "/api/v1/portal/dashboard", headers: { "Authorization" => "Bearer #{post_rollback_client_token}" }
      expect(response).to have_http_status(:ok)

      # Clients remain isolated to /portal/* after rollback
      get "/api/v1/admin/users", headers: { "Authorization" => "Bearer #{active_client_token}" }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("admin_required")

      get "/api/v1/time_entries/current_status", headers: { "Authorization" => "Bearer #{pending_client_token}" }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("staff_required")

      # 2c. Approved legacy verification stays enforced after rollback:
      #     - invalid/unverified token -> 401
      #     - terminated account -> 403 account_terminated
      #     - non-pending email rebinding -> 403 email_binding_denied
      invalid_tax_token = jwt_with_issuer(tax_issuer, sub: migrated_employee.clerk_id)
      allow(ClerkAuth).to receive(:verify).with(invalid_tax_token).and_return(nil)

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{invalid_tax_token}" }
      expect(response).to have_http_status(:unauthorized)
      expect(JSON.parse(response.body)["code"]).to eq("invalid_token")
      expect(response.headers["Cache-Control"]).to include("no-store")

      terminated_token = jwt_with_issuer(tax_issuer, sub: terminated_staff.clerk_id)
      allow(ClerkAuth).to receive(:verify)
        .with(terminated_token)
        .and_return({ "sub" => terminated_staff.clerk_id, "email" => terminated_staff.email })

      get "/api/v1/time_entries/current_status", headers: { "Authorization" => "Bearer #{terminated_token}" }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("account_terminated")
      expect(response.headers["Cache-Control"]).to include("no-store")

      rebind_imposter_token = jwt_with_issuer(tax_issuer, sub: "user_tax_imposter_after_rollback")
      allow(ClerkAuth).to receive(:verify)
        .with(rebind_imposter_token)
        .and_return({ "sub" => "user_tax_imposter_after_rollback", "email" => migrated_employee.email })

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{rebind_imposter_token}" }
      expect(response).to have_http_status(:forbidden)
      expect(JSON.parse(response.body)["code"]).to eq("email_binding_denied")
      expect(migrated_employee.reload.clerk_id).to eq("user_tax_rollback_emp")

      # 2d. Migrated legacy staff retain their original Tax clerk_id, re-enter via approved ClerkAuth.verify,
      #     and finish the open Tax clock session + permitted admin review
      legacy_emp_token = jwt_with_issuer(tax_issuer, sub: migrated_employee.clerk_id)
      legacy_admin_token = jwt_with_issuer(tax_issuer, sub: migrated_admin.clerk_id)
      allow(ClerkAuth).to receive(:verify)
        .with(legacy_emp_token)
        .and_return({ "sub" => migrated_employee.clerk_id, "email" => migrated_employee.email })
      allow(ClerkAuth).to receive(:verify)
        .with(legacy_admin_token)
        .and_return({ "sub" => migrated_admin.clerk_id, "email" => migrated_admin.email })

      post "/api/v1/auth/me", headers: { "Authorization" => "Bearer #{legacy_emp_token}" }
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body).dig("user", "id")).to eq(migrated_employee.id)
      expect(JSON.parse(response.body).dig("user", "auth_issuer")).to eq("legacy")

      get "/api/v1/time_entries/current_status", headers: { "Authorization" => "Bearer #{legacy_emp_token}" }
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)["clocked_in"]).to eq(true)
      expect(JSON.parse(response.body)["entry_id"]).to eq(open_entry.id)

      post "/api/v1/time_entries/clock_out",
           params: { time_entry_id: open_entry.id, description: "Finished open shift after rollback" },
           headers: { "Authorization" => "Bearer #{legacy_emp_token}" }
      expect(response).to have_http_status(:ok)

      open_entry.reload
      expect(open_entry.status).to eq("completed")
      expect(open_entry.user_id).to eq(migrated_employee.id)
      expect(open_entry.approval_status).to eq("pending")

      post "/api/v1/time_entries/#{open_entry.id}/approve",
           params: { note: "Approved via legacy Tax session after rollback" },
           headers: { "Authorization" => "Bearer #{legacy_admin_token}" }
      expect(response).to have_http_status(:ok)

      open_entry.reload
      expect(open_entry.approval_status).to eq("approved")
      expect(open_entry.approved_by_id).to eq(migrated_admin.id)
    end
  end
end
