# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::PayrollNoticeDestination", type: :request do
  def headers_for(user)
    { "Authorization" => "Bearer test-token-#{user.id}", "Content-Type" => "application/json" }
  end

  def stub_clerk_for(user)
    allow(ClerkAuth).to receive(:verify).and_return("sub" => user.clerk_id, "email" => user.email)
  end

  let!(:employee) do
    User.create!(clerk_id: "spec-employee-notice-dest", email: "employee-notice-dest@example.com",
                 role: "employee", first_name: "Spec", last_name: "Employee")
  end
  let!(:client_user) do
    portal_client = Client.create!(first_name: "Cli", last_name: "Ent", email: "client-notice-dest@example.com")
    User.create!(clerk_id: "spec-client-notice-dest", email: portal_client.email, role: "client", client: portal_client)
  end
  let!(:practice_client) { Client.create!(first_name: "Notice", last_name: "Client", email: "notice-client@example.com") }
  let!(:workflow_stage) { WorkflowStage.create!(name: "Intake Received", slug: "intake_received", position: 1, is_active: true) }

  it "returns the destination to staff" do
    stub_clerk_for(employee)
    allow(PayrollNoticeDestination).to receive(:current)
      .and_return(enabled: true, url: "https://payroll.example.com/app/agency-notices")

    get "/api/v1/payroll_notice_destination", headers: headers_for(employee)

    expect(response).to have_http_status(:ok)
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(JSON.parse(response.body)).to eq(
      "enabled" => true, "url" => "https://payroll.example.com/app/agency-notices"
    )
  end

  it "returns disabled when routing is not available" do
    stub_clerk_for(employee)
    allow(PayrollNoticeDestination).to receive(:current).and_return(PayrollNoticeDestination::DISABLED)

    get "/api/v1/payroll_notice_destination", headers: headers_for(employee)

    expect(JSON.parse(response.body)).to eq("enabled" => false, "url" => nil)
  end

  it "denies client users" do
    stub_clerk_for(client_user)

    get "/api/v1/payroll_notice_destination", headers: headers_for(client_user)

    expect(response).to have_http_status(:forbidden)
  end

  it "requires sign-in" do
    get "/api/v1/payroll_notice_destination"

    expect(response).to have_http_status(:unauthorized)
  end

  it "leaves creating and reading practice notice returns untouched when routing is off" do
    stub_clerk_for(employee)
    allow(PayrollNoticeDestination).to receive(:current).and_return(PayrollNoticeDestination::DISABLED)

    post "/api/v1/tax_returns",
         params: { tax_return: { client_id: practice_client.id, tax_year: 2026, workflow_stage_id: workflow_stage.id, return_type: "notice", form_type: "CP2000" } }.to_json,
         headers: headers_for(employee)

    expect(response).to have_http_status(:created)
    expect(JSON.parse(response.body).dig("tax_return", "return_type")).to eq("notice")
  end

  describe "practice notice returns while routing is on" do
    let!(:admin) do
      User.create!(clerk_id: "spec-admin-notice-dest", email: "admin-notice-dest@example.com",
                   role: "admin", first_name: "Spec", last_name: "Admin")
    end

    def create_notice(user, form_type)
      post "/api/v1/tax_returns",
           params: { tax_return: { client_id: practice_client.id, tax_year: 2026, workflow_stage_id: workflow_stage.id, return_type: "notice", form_type: form_type } }.to_json,
           headers: headers_for(user)
    end

    before do
      allow(PayrollNoticeDestination).to receive(:current)
        .and_return(enabled: true, url: "https://payroll.example.com/app/agency-notices")
    end

    [["employee", :employee], ["admin", :admin]].each do |role, user_name|
      it "lets #{role} staff create, read back and find a cross-referenced notice by its number" do
        user = public_send(user_name)
        stub_clerk_for(user)

        create_notice(user, "CP2000 · #12345")

        expect(response).to have_http_status(:created)
        created = JSON.parse(response.body).fetch("tax_return")
        expect(created).to include("return_type" => "notice", "form_type" => "CP2000 · #12345")

        get "/api/v1/tax_returns/#{created['id']}", headers: headers_for(user)
        expect(response).to have_http_status(:ok)
        expect(JSON.parse(response.body).dig("tax_return", "form_type")).to eq("CP2000 · #12345")

        get "/api/v1/tax_returns", params: { search: "#12345" }, headers: headers_for(user)
        expect(response).to have_http_status(:ok)
        expect(JSON.parse(response.body).fetch("tax_returns").map { |r| r["id"] }).to eq([created["id"]])
      end
    end

    it "matches the notice number case-insensitively and leaves other returns out" do
      stub_clerk_for(employee)
      create_notice(employee, "CP2000 · #12345")
      notice_id = JSON.parse(response.body).dig("tax_return", "id")
      create_notice(employee, "GRT Notice")

      get "/api/v1/tax_returns", params: { search: "cp2000" }, headers: headers_for(employee)
      expect(JSON.parse(response.body).fetch("tax_returns").map { |r| r["id"] }).to eq([notice_id])

      get "/api/v1/tax_returns", params: { search: "no-such-number" }, headers: headers_for(employee)
      expect(JSON.parse(response.body).fetch("tax_returns")).to be_empty
    end

    it "still finds returns by client name" do
      stub_clerk_for(employee)
      create_notice(employee, "CP2000 · #12345")

      get "/api/v1/tax_returns", params: { search: "notice-client@example.com" }, headers: headers_for(employee)

      expect(JSON.parse(response.body).fetch("tax_returns").size).to eq(1)
    end

    it "keeps the practice returns list closed to client users" do
      stub_clerk_for(client_user)

      get "/api/v1/tax_returns", params: { search: "#12345" }, headers: headers_for(client_user)

      expect(response).to have_http_status(:forbidden)
    end
  end
end
