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
  let(:upload_token) { tax_return.signed_id(purpose: :intake_document_upload, expires_in: 1.hour) }

  around do |example|
    original = ENV[TaxWriteFence::ENV_KEY]
    example.run
  ensure
    original.nil? ? ENV.delete(TaxWriteFence::ENV_KEY) : ENV[TaxWriteFence::ENV_KEY] = original
  end

  before do
    allow(ClerkAuth).to receive(:verify) do |token|
      case token
      when "fence-staff-token"
        { "sub" => staff_user.clerk_id, "email" => "changed.staff@example.test" }
      when "fence-portal-token"
        { "sub" => portal_user.clerk_id, "email" => portal_user.email }
      end
    end
    allow(S3Service).to receive(:configured?).and_return(true)
    allow(S3Service).to receive(:object_exists?).and_return(true)
    allow(S3Service).to receive(:presign_upload).and_return({ url: "https://s3.example.test/put", s3_key: "tax_returns/#{tax_return.id}/sample.pdf" })
  end

  def expect_fenced(expected_stage)
    expect(response).to have_http_status(:service_unavailable)
    expect(response.headers["Cache-Control"]).to include("no-store")
    body = JSON.parse(response.body)
    expect(body["error"]).to eq("tax_write_fence_active")
    expect(body["stage"]).to eq(expected_stage)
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

  context "when TAX_WRITE_FENCE_STAGE is off" do
    before { ENV[TaxWriteFence::ENV_KEY] = "off" }

    it "allows presign and normal writes" do
      post "/api/v1/tax_returns/#{tax_return.id}/documents/presign",
           params: { filename: "w2.pdf", content_type: "application/pdf", file_size: 1024 },
           headers: staff_headers
      expect(response).to have_http_status(:ok)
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
    end

    it "allows all three in-flight upload confirmation endpoints without enqueueing notifications" do
      expect(DocumentUploadNotificationJob).not_to receive(:perform_later)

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
    end
  end

  context "when TAX_WRITE_FENCE_STAGE is locked (Step B)" do
    before { ENV[TaxWriteFence::ENV_KEY] = "locked" }

    it "blocks all three upload confirmations while keeping read-only GET routes open" do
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

      get "/api/v1/clients", headers: staff_headers
      expect(response).to have_http_status(:ok)
    end
  end

  context "when TAX_WRITE_FENCE_STAGE is an invalid value" do
    before { ENV[TaxWriteFence::ENV_KEY] = "invalid_stage" }

    it "fails closed as locked" do
      post "/api/v1/intake_documents",
           params: confirm_payload("intake_invalid.pdf").merge(upload_token: upload_token)
      expect_fenced("locked")
    end
  end
end
