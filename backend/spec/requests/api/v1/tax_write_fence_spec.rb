# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Two-step legacy write-fence (TAX_WRITE_FENCE_STAGE)", type: :request do
  let!(:stage) do
    WorkflowStage.find_or_create_by!(slug: "intake_received") do |row|
      row.name = "Intake Received"
      row.position = 1
      row.is_active = true
    end
  end

  let!(:staff_user) do
    User.create!(
      clerk_id: "user_fence_staff_1",
      email: "fence.staff@example.test",
      first_name: "Fence",
      last_name: "Staff",
      role: "admin",
      employment_status: "active"
    )
  end

  let!(:client_record) do
    Client.create!(
      first_name: "Sample",
      last_name: "Taxpayer",
      email: "sample.taxpayer@example.test"
    )
  end

  let!(:portal_user) do
    User.create!(
      clerk_id: "user_fence_portal_1",
      email: "sample.taxpayer@example.test",
      first_name: "Sample",
      last_name: "Taxpayer",
      role: "client",
      client: client_record,
      employment_status: "active"
    )
  end

  let!(:tax_return) do
    TaxReturn.create!(
      client: client_record,
      tax_year: 2025,
      return_type: "individual",
      workflow_stage: stage,
      documents_enabled: true,
      portal_visible: true
    )
  end

  let(:staff_headers) { { "Authorization" => "Bearer fence-staff-token" } }
  let(:portal_headers) { { "Authorization" => "Bearer fence-portal-token" } }
  let(:shared_secret) { "fence-payroll-shared-secret-test" }
  let(:shared_secret_headers) { { "X-Shared-Secret" => shared_secret } }
  let(:upload_token) { tax_return.signed_id(purpose: :intake_document_upload, expires_in: 1.hour) }

  around do |example|
    original = ENV[TaxWriteFence::ENV_KEY]
    original_secret = ENV["PAYROLL_SHARED_SECRET"]
    ENV["PAYROLL_SHARED_SECRET"] = shared_secret
    example.run
  ensure
    original.nil? ? ENV.delete(TaxWriteFence::ENV_KEY) : ENV[TaxWriteFence::ENV_KEY] = original
    original_secret.nil? ? ENV.delete("PAYROLL_SHARED_SECRET") : ENV["PAYROLL_SHARED_SECRET"] = original_secret
  end

  before do
    allow(ClerkAuth).to receive(:verify) do |token|
      case token
      when "fence-staff-token"
        { "sub" => staff_user.clerk_id, "email" => "changed.staff@example.test" }
      when "fence-portal-token"
        { "sub" => portal_user.clerk_id, "email" => portal_user.email }
      when "fence-pending-client-token"
        { "sub" => "user_bound_client_1", "email" => "pending.client@example.test" }
      end
    end
    allow(S3Service).to receive(:configured?).and_return(true)
    allow(S3Service).to receive(:object_exists?).and_return(true)
    allow(S3Service).to receive(:presign_upload).and_return({ url: "https://s3.example.test/put", s3_key: "tax_returns/#{tax_return.id}/sample.pdf" })
  end

  def expect_fenced(expected_stage)
    expect(response).to have_http_status(:service_unavailable)
    expect(response.headers["Cache-Control"]).to include("no-store")
    return if response.body.blank?

    body = JSON.parse(response.body)
    expect(body["error"]).to eq("tax_write_fence_active")
    expect(body["stage"]).to eq(expected_stage)
  end

  def expect_mutating_exports_fenced(expected_stage)
    range_params = { start_date: "2026-03-01", end_date: "2026-03-14" }

    expect {
      get "/api/v1/payroll/time_summary", params: range_params, headers: shared_secret_headers
      expect_fenced(expected_stage)

      head "/api/v1/payroll/time_summary", params: range_params, headers: shared_secret_headers
      expect(response).to have_http_status(:service_unavailable)
      expect(response.headers["Cache-Control"]).to include("no-store")

      get "/api/v1/admin/hours_report/pdf", params: range_params, headers: staff_headers
      expect_fenced(expected_stage)

      get "/api/v1/admin/hours_report/timesheet_pdf",
          params: range_params.merge(user_id: staff_user.id),
          headers: staff_headers
      expect_fenced(expected_stage)

      get "/api/v1/admin/hours_report/detailed_csv", params: range_params, headers: staff_headers
      expect_fenced(expected_stage)

      get "/api/v1/admin/hours_report/summary_csv", params: range_params, headers: staff_headers
      expect_fenced(expected_stage)
    }.not_to change(ReportExport, :count)

    get "/api/v1/admin/hours_report", params: range_params, headers: staff_headers
    expect(response).to have_http_status(:ok)
  end

  def confirm_payload(filename)
    {
      document: {
        filename: filename,
        s3_key: "tax_returns/#{tax_return.id}/#{filename}",
        content_type: "application/pdf",
        file_size: 1024,
        document_type: "w2"
      }
    }
  end

  shared_examples "fully locked write fence" do |env_value|
    before { ENV[TaxWriteFence::ENV_KEY] = env_value }

    it "blocks all three upload confirmations and other mutations while keeping read-only GET routes open" do
      expect {
        expect {
          post "/api/v1/intake_documents",
               params: confirm_payload("intake_locked.pdf").merge(upload_token: upload_token)
          expect_fenced("locked")

          post "/api/v1/tax_returns/#{tax_return.id}/documents",
               params: confirm_payload("staff_locked.pdf"),
               headers: staff_headers
          expect_fenced("locked")

          post "/api/v1/portal/tax_returns/#{tax_return.id}/documents",
               params: confirm_payload("portal_locked.pdf"),
               headers: portal_headers
          expect_fenced("locked")

          post "/api/v1/clients",
               params: { client: { first_name: "Blocked", last_name: "Client", email: "blocked@example.test" } },
               headers: staff_headers
          expect_fenced("locked")
        }.not_to change(Client, :count)
      }.not_to change(Document, :count)

      expect_mutating_exports_fenced("locked")

      get "/api/v1/clients", headers: staff_headers
      expect(response).to have_http_status(:ok)

      get "/api/v1/auth/me", headers: staff_headers
      expect(response).to have_http_status(:ok)
      expect(staff_user.reload.email).to eq("fence.staff@example.test")
    end
  end

  context "when TAX_WRITE_FENCE_STAGE is off and after rollback from locked to off" do
    it "allows presign, persisted writes, report exports, email sync, and notification enqueueing, blocks while locked, and resumes after rollback to off" do
      ENV[TaxWriteFence::ENV_KEY] = "off"

      post "/api/v1/tax_returns/#{tax_return.id}/documents/presign",
           params: { filename: "w2.pdf", content_type: "application/pdf", file_size: 1024 },
           headers: staff_headers
      expect(response).to have_http_status(:ok)

      expect(DocumentUploadNotificationJob).to receive(:perform_later).once
      expect {
        post "/api/v1/portal/tax_returns/#{tax_return.id}/documents",
             params: confirm_payload("portal_off.pdf"),
             headers: portal_headers
        expect(response).to have_http_status(:created)
      }.to change(Document, :count).by(1)

      range_params = { start_date: "2026-03-01", end_date: "2026-03-14" }
      expect {
        get "/api/v1/payroll/time_summary", params: range_params, headers: shared_secret_headers
        expect(response).to have_http_status(:ok)

        get "/api/v1/admin/hours_report/summary_csv", params: range_params, headers: staff_headers
        expect(response).to have_http_status(:ok)
      }.to change(ReportExport, :count).by(2)

      get "/api/v1/auth/me", headers: staff_headers
      expect(response).to have_http_status(:ok)
      expect(staff_user.reload.email).to eq("changed.staff@example.test")

      expect {
        post "/api/v1/clients",
             params: { client: { first_name: "Before", last_name: "Fence", email: "before.fence@example.test" } },
             headers: staff_headers
      }.to change(Client, :count).by(1)
      expect(response).to have_http_status(:created)

      ENV[TaxWriteFence::ENV_KEY] = "locked"
      expect {
        post "/api/v1/clients",
             params: { client: { first_name: "During", last_name: "Fence", email: "during.fence@example.test" } },
             headers: staff_headers
      }.not_to change(Client, :count)
      expect_fenced("locked")

      ENV[TaxWriteFence::ENV_KEY] = "off"
      expect {
        post "/api/v1/clients",
             params: { client: { first_name: "After", last_name: "Rollback", email: "after.rollback@example.test" } },
             headers: staff_headers
      }.to change(Client, :count).by(1)
      expect(response).to have_http_status(:created)
    end
  end

  context "when TAX_WRITE_FENCE_STAGE is drain (Step A)" do
    before { ENV[TaxWriteFence::ENV_KEY] = "drain" }

    it "blocks staff, portal, public intake, contact, and all three presign endpoints" do
      post "/api/v1/intake", params: { first_name: "Test", last_name: "Filer", email: "f@example.test" }
      expect_fenced("drain")

      post "/api/v1/contact", params: { name: "Test", email: "f@example.test", message: "Hi" }
      expect_fenced("drain")

      post "/api/v1/intake_documents/presign",
           params: { upload_token: upload_token, filename: "w2.pdf", content_type: "application/pdf", file_size: 1024 }
      expect_fenced("drain")

      post "/api/v1/clients", params: { client: { first_name: "New", last_name: "Client" } }, headers: staff_headers
      expect_fenced("drain")

      post "/api/v1/tax_returns/#{tax_return.id}/documents/presign",
           params: { filename: "w2.pdf", content_type: "application/pdf", file_size: 1024 },
           headers: staff_headers
      expect_fenced("drain")

      post "/api/v1/auth/me", headers: staff_headers
      expect_fenced("drain")

      patch "/api/v1/portal/settings", params: { notification_preference: "none" }, headers: portal_headers
      expect_fenced("drain")

      post "/api/v1/portal/tax_returns/#{tax_return.id}/documents/presign",
           params: { filename: "w2.pdf", content_type: "application/pdf", file_size: 1024 },
           headers: portal_headers
      expect_fenced("drain")
    end

    it "allows read-only GET endpoints without mutating user email" do
      get "/up"
      expect(response).to have_http_status(:ok)

      get "/api/v1/workflow_stages"
      expect(response).to have_http_status(:ok)

      get "/api/v1/auth/me", headers: staff_headers
      expect(response).to have_http_status(:ok)
      expect(staff_user.reload.email).to eq("fence.staff@example.test")

      get "/api/v1/clients", headers: staff_headers
      expect(response).to have_http_status(:ok)

      expect_mutating_exports_fenced("drain")
    end

    it "returns 503 tax_write_fence_active for a pending invited client instead of user_not_invited, and binds when off" do
      pending_client_record = Client.create!(
        first_name: "Pending",
        last_name: "Taxpayer",
        email: "pending.client@example.test"
      )
      pending_client = User.create!(
        clerk_id: "pending_fence_client_1",
        email: "pending.client@example.test",
        first_name: "Pending",
        last_name: "Client",
        role: "client",
        client: pending_client_record,
        employment_status: "active"
      )

      get "/api/v1/auth/me", headers: { "Authorization" => "Bearer fence-pending-client-token" }
      expect(response).to have_http_status(:service_unavailable)
      expect(JSON.parse(response.body)["code"]).to eq("tax_write_fence_active")
      expect(pending_client.reload.clerk_id).to eq("pending_fence_client_1")

      ENV[TaxWriteFence::ENV_KEY] = "off"
      get "/api/v1/auth/me", headers: { "Authorization" => "Bearer fence-pending-client-token" }
      expect(response).to have_http_status(:ok)
      expect(pending_client.reload.clerk_id).to eq("user_bound_client_1")
    end

    it "allows all three in-flight upload confirmation endpoints without enqueueing notifications" do
      expect(DocumentUploadNotificationJob).not_to receive(:perform_later)

      expect {
        post "/api/v1/intake_documents",
             params: confirm_payload("intake_drain.pdf").merge(upload_token: upload_token)
        expect(response).to have_http_status(:created)

        post "/api/v1/tax_returns/#{tax_return.id}/documents",
             params: confirm_payload("staff_drain.pdf"),
             headers: staff_headers
        expect(response).to have_http_status(:created)

        post "/api/v1/portal/tax_returns/#{tax_return.id}/documents",
             params: confirm_payload("portal_drain.pdf"),
             headers: portal_headers
        expect(response).to have_http_status(:created)
      }.to change(Document, :count).by(3)
    end
  end

  context "when TAX_WRITE_FENCE_STAGE is locked (Step B)" do
    include_examples "fully locked write fence", "locked"
  end

  context "when TAX_WRITE_FENCE_STAGE is an invalid value" do
    include_examples "fully locked write fence", "invalid_stage"
  end

  context "shared Payroll staff authentication while fenced" do
    let(:tax_issuer) { "https://tax.clerk.accounts.dev" }
    let(:payroll_issuer) { "https://payroll.clerk.accounts.dev" }
    let(:allowed_origin) { "https://tax.cornerstone.example.com" }

    around do |example|
      env_keys = %w[
        CLERK_ISSUER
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
      ENV[TaxWriteFence::ENV_KEY] = "locked"

      example.run
    ensure
      original.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
    end

    def payroll_jwt(sub)
      JWT.encode({ iss: payroll_issuer, sub: sub, exp: 10.minutes.from_now.to_i }, nil, "none")
    end

    it "allows already-linked shared staff GET without syncing payroll_grant_id" do
      linked_staff = User.create!(
        clerk_id: "payroll_only_fence_linked_1",
        email: "linked.fence@example.test",
        first_name: "Linked",
        last_name: "Staff",
        role: "admin",
        employment_status: "active",
        payroll_clerk_id: "clerk_payroll_linked_1",
        payroll_issuer: payroll_issuer,
        payroll_user_id: 501,
        payroll_grant_id: 9001
      )

      allow(PayrollStaffAuthClient).to receive(:verify).and_return(
        PayrollStaffAuthClient::Result.new(
          authorized: true,
          status: :ok,
          issuer: payroll_issuer,
          clerk_id: linked_staff.payroll_clerk_id,
          payroll_user_id: linked_staff.payroll_user_id,
          grant_id: 9002,
          tax_role: "admin",
          tax_user_id: linked_staff.id,
          mfa_verified: true
        )
      )

      get "/api/v1/auth/me", headers: {
        "Authorization" => "Bearer #{payroll_jwt(linked_staff.payroll_clerk_id)}",
        "Origin" => allowed_origin
      }

      expect(response).to have_http_status(:ok)
      expect(linked_staff.reload.payroll_grant_id).to eq(9001)

      ENV[TaxWriteFence::ENV_KEY] = "off"
      get "/api/v1/auth/me", headers: {
        "Authorization" => "Bearer #{payroll_jwt(linked_staff.payroll_clerk_id)}",
        "Origin" => allowed_origin
      }

      expect(response).to have_http_status(:ok)
      expect(linked_staff.reload.payroll_grant_id).to eq(9002)
    end

    it "blocks first-time shared staff identity binding with 503 and writes no user or audit rows" do
      unbound_staff = User.create!(
        clerk_id: "payroll_only_fence_unbound_1",
        email: "unbound.fence@example.test",
        first_name: "Unbound",
        last_name: "Staff",
        role: "admin",
        employment_status: "active"
      )

      allow(PayrollStaffAuthClient).to receive(:verify).and_return(
        PayrollStaffAuthClient::Result.new(
          authorized: true,
          status: :ok,
          issuer: payroll_issuer,
          clerk_id: "clerk_payroll_unbound_1",
          payroll_user_id: 502,
          grant_id: 9003,
          tax_role: "admin",
          tax_user_id: unbound_staff.id,
          mfa_verified: true
        )
      )

      expect {
        get "/api/v1/auth/me", headers: {
          "Authorization" => "Bearer #{payroll_jwt('clerk_payroll_unbound_1')}",
          "Origin" => allowed_origin
        }
      }.not_to change(AuditLog, :count)

      expect(response).to have_http_status(:service_unavailable)
      body = JSON.parse(response.body)
      expect(body["code"]).to eq("tax_write_fence_active")
      expect(unbound_staff.reload.payroll_clerk_id).to be_nil
    end
  end
end
