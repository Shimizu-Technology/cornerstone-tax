# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::Admin::Users", type: :request do
  let(:admin) { create(:user, :admin, first_name: "Dafne") }
  let(:employee) { create(:user, :employee, first_name: "Daena", last_name: "Mansapit") }
  let(:headers) { { "Authorization" => "Bearer test_token_#{admin.id}" } }

  def json
    JSON.parse(response.body, symbolize_names: true)
  end

  describe "POST /api/v1/admin/users/:id/terminate" do
    it "ends access while retaining the profile and historical records" do
      entry = create(:time_entry, user: employee, hours: 7.5)
      schedule = Schedule.create!(user: employee, work_date: Date.current, start_time: Time.utc(2000, 1, 1, 9), end_time: Time.utc(2000, 1, 1, 17))

      post "/api/v1/admin/users/#{employee.id}/terminate",
           params: { termination_effective_on: Date.current.iso8601, termination_reason: "Employment ended" },
           headers: headers

      expect(response).to have_http_status(:ok)
      expect(employee.reload).to be_terminated
      expect(entry.reload.user).to eq(employee)
      expect(schedule.reload.user).to eq(employee)
      expect(json.dig(:user, :time_entries_count)).to eq(1)
      expect(json.dig(:user, :schedules_count)).to eq(1)
      expect(AuditLog.where(auditable: employee, action: "updated").last.metadata).to include("historical records retained")
    end

    it "does not allow an administrator to terminate their own account" do
      post "/api/v1/admin/users/#{admin.id}/terminate", headers: headers

      expect(response).to have_http_status(:unprocessable_entity)
      expect(admin.reload).to be_employment_active
    end

    it "rolls back the lifecycle change when its audit record cannot be written" do
      allow(AuditLog).to receive(:log).and_raise("audit unavailable")

      post "/api/v1/admin/users/#{employee.id}/terminate", headers: headers

      expect(response).to have_http_status(:internal_server_error)
      expect(employee.reload).to be_employment_active
    end
  end

  describe "POST /api/v1/admin/users/:id/reactivate" do
    it "restores access eligibility without replacing the profile" do
      employee.terminate!(by: admin, reason: "Temporary")

      post "/api/v1/admin/users/#{employee.id}/reactivate", headers: headers

      expect(response).to have_http_status(:ok)
      expect(employee.reload).to be_employment_active
      expect(json.dig(:user, :employment_status)).to eq("active")
    end
  end

  describe "GET /api/v1/admin/users" do
    it "keeps terminated people visible with their history counts" do
      create_list(:time_entry, 2, user: employee)
      employee.terminate!(by: admin)

      get "/api/v1/admin/users", headers: headers

      row = json[:users].find { |user| user[:id] == employee.id }
      expect(row[:employment_status]).to eq("terminated")
      expect(row[:time_entries_count]).to eq(2)
    end
  end

  describe "GET /api/v1/users" do
    it "excludes terminated staff from operational lists but lets admins request reporting history" do
      active = create(:user, :employee)
      employee.terminate!(by: admin)

      get "/api/v1/users", headers: headers
      expect(json[:users].map { |user| user[:id] }).to contain_exactly(admin.id, active.id)

      get "/api/v1/users", params: { include_terminated: true }, headers: headers
      expect(json[:users].map { |user| user[:id] }).to contain_exactly(admin.id, active.id, employee.id)
    end
  end

  describe "POST /api/v1/admin/users and resend_invite" do
    around do |example|
      env_keys = %w[PAYROLL_SHARED_STAFF_LOGIN_ENABLED CLERK_ISSUER PAYROLL_CLERK_ISSUER]
      original = env_keys.index_with { |k| ENV[k] }
      ENV["PAYROLL_SHARED_STAFF_LOGIN_ENABLED"] = "true"
      ENV["CLERK_ISSUER"] = "https://tax.clerk.accounts.dev"
      ENV["PAYROLL_CLERK_ISSUER"] = "https://payroll.clerk.accounts.dev"
      example.run
    ensure
      original.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
    end

    it "provisions a first-time payroll_only_ staff user, audits creation, filters as pending until linked, and supports resend_invite" do
      allow(EmailService).to receive(:send_invitation_email).and_return(true)

      expect {
        post "/api/v1/admin/users",
             params: { email: "first.time@example.com", first_name: "First", last_name: "Staff", role: "employee" },
             headers: headers
      }.to change(AuditLog, :count).by(1)

      expect(response).to have_http_status(:created)
      created = User.find(json.dig(:user, :id))
      expect(created.clerk_id).to start_with(User::PAYROLL_ONLY_CLERK_ID_PREFIX)
      expect(json.dig(:user, :identity_mode)).to eq("payroll_only")
      expect(json.dig(:user, :awaiting_payroll_link)).to eq(true)
      expect(json.dig(:user, :is_pending)).to eq(true)
      expect(json.dig(:user, :is_active)).to eq(false)
      expect(EmailService).to have_received(:send_invitation_email).with(user: created, invited_by: admin)

      get "/api/v1/admin/users", params: { status: "pending" }, headers: headers
      expect(json[:users].map { |u| u[:id] }).to include(created.id)

      get "/api/v1/admin/users", params: { status: "active" }, headers: headers
      expect(json[:users].map { |u| u[:id] }).not_to include(created.id)

      # Re-inviting the same pending staff email preserves the tax_user_id and payroll_only_ clerk_id
      original_clerk_id = created.clerk_id
      post "/api/v1/admin/users",
           params: { email: "first.time@example.com", first_name: "First", last_name: "Updated", role: "admin" },
           headers: headers
      expect(response).to have_http_status(:created)
      expect(created.reload.clerk_id).to eq(original_clerk_id)
      expect(created.role).to eq("admin")

      # Resend invite works while awaiting Payroll link
      Rails.cache.delete("resend_invite_cooldown:#{created.id}")
      post "/api/v1/admin/users/#{created.id}/resend_invite", headers: headers
      expect(response).to have_http_status(:ok)

      # Once linked via Payroll, status flips to active and resend_invite is refused
      created.update!(
        payroll_clerk_id: "user_payroll_first_linked",
        payroll_issuer: "https://payroll.clerk.accounts.dev",
        payroll_user_id: 901,
        shared_staff_login_migrated_at: Time.current
      )

      get "/api/v1/admin/users", params: { status: "active" }, headers: headers
      expect(json[:users].map { |u| u[:id] }).to include(created.id)

      Rails.cache.delete("resend_invite_cooldown:#{created.id}")
      post "/api/v1/admin/users/#{created.id}/resend_invite", headers: headers
      expect(response).to have_http_status(:unprocessable_entity)
    end

    it "keeps client invitations on pending_ legacy identity and blocks cross-boundary email hijacking" do
      client_record = Client.create!(first_name: "Portal", last_name: "Client", email: "portal.user@example.com", phone: "671-555-0111")
      allow(EmailService).to receive(:send_invitation_email).and_return(true)

      post "/api/v1/admin/users",
           params: { email: "portal.user@example.com", first_name: "Portal", last_name: "Client", role: "client", client_id: client_record.id },
           headers: headers

      expect(response).to have_http_status(:created)
      client_user = User.find(json.dig(:user, :id))
      expect(client_user.clerk_id).to start_with("pending_")
      expect(client_user.identity_mode).to eq("legacy")

      # Inviting staff with the same email as a pending client is refused (cannot cross boundary by email)
      post "/api/v1/admin/users",
           params: { email: "portal.user@example.com", first_name: "Portal", last_name: "Staff", role: "employee" },
           headers: headers

      expect(response).to have_http_status(:unprocessable_entity)
      expect(json[:error]).to include("client account with this email already exists")
      expect(client_user.reload.role).to eq("client")

      # Inviting a client with the same email as a pending payroll_only_ staff user is also refused
      pending_staff = create(:user, :employee, clerk_id: User.generate_payroll_only_clerk_id, email: "staff.only@example.com")
      other_client = Client.create!(first_name: "Other", last_name: "Client", email: "staff.only@example.com", phone: "671-555-0112")

      post "/api/v1/admin/users",
           params: { email: "staff.only@example.com", first_name: "Other", last_name: "Client", role: "client", client_id: other_client.id },
           headers: headers

      expect(response).to have_http_status(:unprocessable_entity)
      expect(json[:error]).to include("staff account with this email already exists")
      expect(pending_staff.reload.role).to eq("employee")
    end

    it "sends shared staff invitation copy pointing to /staff/sign-in for payroll_only_ staff and /portal for clients" do
      original_key = ENV["RESEND_API_KEY"]
      original_frontend = ENV["FRONTEND_URL"]
      ENV["RESEND_API_KEY"] = "re_test_key"
      ENV["FRONTEND_URL"] = "https://tax.cornerstone.example.com"

      sent_payloads = []
      allow(Resend::Emails).to receive(:send) { |payload| sent_payloads << payload; { "id" => "msg_1" } }

      payroll_staff = create(:user, :employee, clerk_id: User.generate_payroll_only_clerk_id, email: "invite.staff@example.com")
      EmailService.send_invitation_email(user: payroll_staff, invited_by: admin)

      client_user = create(:user, role: "client", clerk_id: "pending_client_mail", email: "invite.client@example.com")
      EmailService.send_invitation_email(user: client_user, invited_by: admin)

      expect(sent_payloads[0][:html]).to include("https://tax.cornerstone.example.com/staff/sign-in")
      expect(sent_payloads[0][:html]).to include("two-factor authentication")
      expect(sent_payloads[1][:html]).to include("https://tax.cornerstone.example.com/portal")
    ensure
      original_key.nil? ? ENV.delete("RESEND_API_KEY") : ENV["RESEND_API_KEY"] = original_key
      original_frontend.nil? ? ENV.delete("FRONTEND_URL") : ENV["FRONTEND_URL"] = original_frontend
    end

    it "rejects explicit identity_mode=payroll_only staff invitations when shared staff login is disabled" do
      ENV["PAYROLL_SHARED_STAFF_LOGIN_ENABLED"] = "false"
      admin_headers = headers

      expect {
        post "/api/v1/admin/users",
             params: {
               email: "blocked.payroll.only@example.com",
               first_name: "Blocked",
               last_name: "Staff",
               role: "employee",
               identity_mode: "payroll_only"
             },
             headers: admin_headers
      }.not_to change(User, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(json[:code]).to eq("shared_staff_login_disabled")
      expect(json[:error]).to include("disabled")
    end
  end

  describe "PATCH /api/v1/admin/users/:id role transitions and auditing" do
    around do |example|
      env_keys = %w[PAYROLL_SHARED_STAFF_LOGIN_ENABLED CLERK_ISSUER PAYROLL_CLERK_ISSUER]
      original = env_keys.index_with { |k| ENV[k] }
      ENV["PAYROLL_SHARED_STAFF_LOGIN_ENABLED"] = "true"
      ENV["CLERK_ISSUER"] = "https://tax.clerk.accounts.dev"
      ENV["PAYROLL_CLERK_ISSUER"] = "https://payroll.clerk.accounts.dev"
      example.run
    ensure
      original.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
    end

    it "audits staff role changes (employee <-> admin) and rejects invalid roles or terminated users" do
      expect {
        patch "/api/v1/admin/users/#{employee.id}", params: { role: "admin" }, headers: headers
      }.to change { AuditLog.where(auditable: employee, action: "updated").count }.by(1)

      expect(response).to have_http_status(:ok)
      expect(employee.reload.role).to eq("admin")
      log = AuditLog.where(auditable: employee, action: "updated").last
      expect(log.changes_made).to eq("role" => { "from" => "employee", "to" => "admin" })
      expect(log.metadata).to include("Role changed from employee to admin")

      patch "/api/v1/admin/users/#{employee.id}", params: { role: "superadmin" }, headers: headers
      expect(response).to have_http_status(:unprocessable_entity)

      employee.terminate!(by: admin)
      patch "/api/v1/admin/users/#{employee.id}", params: { role: "employee" }, headers: headers
      expect(response).to have_http_status(:unprocessable_entity)
      expect(json[:error]).to include("terminated")
    end

    it "refuses staff -> client for payroll_only_ staff and requires explicit unlink for migrated staff" do
      client_a = Client.create!(first_name: "Payroll", last_name: "Only", email: "po.staff@example.com", phone: "671-555-0121")
      payroll_only = create(:user, :employee, client: client_a, clerk_id: User.generate_payroll_only_clerk_id, email: "po.staff@example.com")

      patch "/api/v1/admin/users/#{payroll_only.id}",
            params: { role: "client", unlink_payroll_identity: true },
            headers: headers
      expect(response).to have_http_status(:unprocessable_entity)
      expect(json[:error]).to include("Payroll-only staff account")
      expect(payroll_only.reload.role).to eq("employee")

      client_b = Client.create!(first_name: "Migrated", last_name: "Staff", email: "mig.staff@example.com", phone: "671-555-0122")
      migrated = create(
        :user,
        :employee,
        client: client_b,
        clerk_id: "user_legacy_mig_1",
        email: "mig.staff@example.com",
        flexible_hours: true,
        payroll_clerk_id: "user_payroll_mig_1",
        payroll_issuer: "https://payroll.clerk.accounts.dev",
        payroll_user_id: 912,
        payroll_grant_id: 7001,
        shared_staff_login_migrated_at: 1.day.ago
      )

      # Refused while Payroll identity remains linked without explicit unlink
      patch "/api/v1/admin/users/#{migrated.id}", params: { role: "client" }, headers: headers
      expect(response).to have_http_status(:unprocessable_entity)
      expect(json[:error]).to include("Payroll shared staff identity is linked")
      expect(migrated.reload.role).to eq("employee")
      expect(migrated.payroll_clerk_id).to eq("user_payroll_mig_1")

      # Refused with unlink_payroll_identity alone unless grant revocation is also confirmed
      patch "/api/v1/admin/users/#{migrated.id}",
            params: { role: "client", unlink_payroll_identity: true },
            headers: headers
      expect(response).to have_http_status(:unprocessable_entity)
      expect(json[:code]).to eq("payroll_grant_revocation_confirmation_required")
      expect(migrated.reload.role).to eq("employee")
      expect(migrated.payroll_grant_id).to eq(7001)

      # Succeeds with explicit unlink + revocation confirmation, clears Payroll fields & flexible_hours,
      # tombstones grant/user IDs, and audits with flat scalar values
      expect {
        patch "/api/v1/admin/users/#{migrated.id}",
              params: { role: "client", unlink_payroll_identity: true, confirm_payroll_grant_revoked: true },
              headers: headers
      }.to change { AuditLog.where(auditable: migrated, action: "updated").count }.by(2)

      expect(response).to have_http_status(:ok)
      migrated.reload
      expect(migrated.role).to eq("client")
      expect(migrated.flexible_hours).to eq(false)
      expect(migrated.payroll_clerk_id).to be_nil
      expect(migrated.payroll_issuer).to be_nil
      expect(migrated.payroll_user_id).to be_nil
      expect(migrated.payroll_grant_id).to be_nil
      expect(migrated.shared_staff_login_migrated_at).to be_nil
      expect(migrated.unlinked_payroll_grant_ids).to eq([ 7001 ])
      expect(migrated.last_unlinked_payroll_user_id).to eq(912)

      role_log = AuditLog.where(auditable: migrated, action: "updated").find { |l| l.changes_made&.key?("role") }
      expect(role_log.changes_made["role"]).to eq("from" => "employee", "to" => "client")
      expect(role_log.changes_made["payroll_clerk_id"]).to eq("from" => "user_payroll_mig_1", "to" => nil)
      expect(role_log.changes_made["payroll_issuer"]).to eq("from" => "https://payroll.clerk.accounts.dev", "to" => nil)
      expect(role_log.changes_made["payroll_user_id"]).to eq("from" => 912, "to" => nil)
      expect(role_log.changes_made["payroll_grant_id"]).to eq("from" => 7001, "to" => nil)
      expect(role_log.changes_made["shared_staff_login_migrated_at"]["to"]).to be_nil
      expect(role_log.changes_made).not_to have_key("payroll_identity")
      role_log.changes_made.each_value do |change|
        expect(change["from"]).not_to be_a(Hash)
        expect(change["from"]).not_to be_a(Array)
        expect(change["to"]).not_to be_a(Hash)
        expect(change["to"]).not_to be_a(Array)
      end
    end

    it "refuses silent client -> staff promotion while shared staff login is enabled and transitions explicitly when confirmed" do
      client_rec = Client.create!(first_name: "Promoted", last_name: "Client", email: "promoted.client@example.com", phone: "671-555-0123")
      client_user = create(:user, role: "client", client: client_rec, clerk_id: "user_tax_client_promote", email: "promoted.client@example.com")

      patch "/api/v1/admin/users/#{client_user.id}", params: { role: "employee" }, headers: headers
      expect(response).to have_http_status(:unprocessable_entity)
      expect(json[:error]).to include("transitioning to shared Payroll staff access")
      expect(client_user.reload.role).to eq("client")
      expect(client_user.clerk_id).to eq("user_tax_client_promote")

      expect {
        patch "/api/v1/admin/users/#{client_user.id}",
              params: { role: "employee", transition_to_shared_staff: true },
              headers: headers
      }.to change { AuditLog.where(auditable: client_user, action: "updated").count }.by(1)

      expect(response).to have_http_status(:ok)
      client_user.reload
      expect(client_user.role).to eq("employee")
      expect(client_user.client_id).to be_nil
      expect(client_user.clerk_id).to start_with(User::PAYROLL_ONLY_CLERK_ID_PREFIX)
      expect(client_user).to be_awaiting_payroll_link

      log = AuditLog.where(auditable: client_user, action: "updated").last
      expect(log.changes_made["role"]).to eq("from" => "client", "to" => "employee")
      expect(log.changes_made["identity_mode"]).to eq("from" => "legacy", "to" => "payroll_only")
    end
  end
end
