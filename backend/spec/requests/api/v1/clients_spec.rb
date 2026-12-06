# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::Clients", type: :request do
  def auth_headers_for(user)
    { "Authorization" => "Bearer test_token_#{user.id}" }
  end

  let(:staff_user) { create(:user, :employee) }
  let!(:workflow_stage) do
    WorkflowStage.create!(
      name: "Intake Received",
      slug: "intake_received",
      position: 1,
      is_active: true
    )
  end

  describe "GET /api/v1/clients/options" do
    it "lists active clients by business name or First Last, sorted by that label" do
      # Contact "Aaron Abel" sorts before Jose by person, after him by business name.
      Client.create!(first_name: "Aaron", last_name: "Abel", client_type: "business", business_name: "MoSa's Joint")
      Client.create!(first_name: "Jose", last_name: "Cruz")
      Client.create!(first_name: "Old", last_name: "Client", archived_at: Time.current)

      get "/api/v1/clients/options", headers: auth_headers_for(staff_user)

      expect(response).to have_http_status(:ok)
      body = JSON.parse(response.body, symbolize_names: true)
      # Businesses come before individuals in pickers.
      expect(body[:clients].map { |client| client[:name] }).to eq([ "MoSa's Joint", "Jose Cruz" ])
      expect(body[:clients].first).to include(client_type: "business", business_name: "MoSa's Joint", first_name: "Aaron")
    end

    it "requires authentication" do
      get "/api/v1/clients/options"

      expect(response).to have_http_status(:unauthorized)
    end

    it "forbids signed-in portal clients" do
      portal_user = create(:user, role: "client")

      get "/api/v1/clients/options", headers: auth_headers_for(portal_user)

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "GET /api/v1/clients/:id" do
    it "uses preloaded tax return child associations in the detail response" do
      client = Client.create!(
        first_name: "Detail",
        last_name: "Client",
        email: "detail-client@example.com"
      )

      2.times do |index|
        tax_return = client.tax_returns.create!(
          tax_year: 2026 - index,
          workflow_stage: workflow_stage,
          created_at: index.days.ago
        )
        tax_return.income_sources.create!(
          source_type: "w2",
          payer_name: "Employer #{index}"
        )
        tax_return.workflow_events.create!(
          event_type: "note_added",
          description: "Event #{index}",
          created_at: index.minutes.ago
        )
      end

      child_selects = []
      subscriber = lambda do |_name, _started, _finished, _id, payload|
        sql = payload[:sql]
        child_selects << sql if sql.match?(/SELECT .*FROM "(income_sources|workflow_events)"/)
      end

      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") do
        get "/api/v1/clients/#{client.id}", headers: auth_headers_for(staff_user)
      end

      expect(response).to have_http_status(:ok)
      returns = JSON.parse(response.body).dig("client", "tax_returns")
      expect(returns.flat_map { |tax_return| tax_return.fetch("income_sources") }
                    .map { |source| source.fetch("payer_name") }).to match_array(["Employer 0", "Employer 1"])
      expect(returns.flat_map { |tax_return| tax_return.fetch("workflow_events") }
                    .map { |event| event.fetch("description") }).to match_array(["Event 0", "Event 1"])

      individual_child_lookups = child_selects.select do |sql|
        sql.include?('"income_sources"."tax_return_id" =') ||
          sql.include?('"workflow_events"."tax_return_id" =')
      end
      expect(individual_child_lookups).to be_empty
    end
  end

  describe "POST /api/v1/clients" do
    it "logs quick-created tax returns without treating the initial stage as a status change" do
      post "/api/v1/clients",
           params: {
             client: {
               first_name: "Quick",
               last_name: "Client",
               email: "quick-client@example.com",
               has_tax_returns: true,
               tax_year: 2026
             }
           },
           headers: auth_headers_for(staff_user)

      expect(response).to have_http_status(:created)
      tax_return = Client.find_by!(email: "quick-client@example.com").tax_returns.sole
      creation_event = tax_return.workflow_events.find_by!(event_type: "return_created")
      status_events = tax_return.workflow_events.where(event_type: "status_changed")

      expect(creation_event.new_value).to eq(workflow_stage.name)
      expect(creation_event.user).to eq(staff_user)
      expect(status_events).to be_empty
    end

    it "rolls back quick-created clients and tax returns if the creation audit event fails" do
      invalid_event = WorkflowEvent.new
      invalid_event.valid?
      allow_any_instance_of(Api::V1::ClientsController).to receive(:log_return_created_event).and_raise(
        ActiveRecord::RecordInvalid.new(invalid_event)
      )

      expect do
        post "/api/v1/clients",
             params: {
               client: {
                 first_name: "Rollback",
                 last_name: "Client",
                 email: "rollback-client@example.com",
                 has_tax_returns: true,
                 tax_year: 2026
               }
             },
             headers: auth_headers_for(staff_user)
      end.not_to change(Client, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(TaxReturn.where(tax_year: 2026).count).to eq(0)
    end

    it "returns a validation error when a concurrent tax return create hits the unique index" do
      allow_any_instance_of(TaxReturn).to receive(:save!).and_raise(
        ActiveRecord::RecordNotUnique.new("duplicate key value violates unique constraint")
      )

      expect do
        post "/api/v1/clients",
             params: {
               client: {
                 first_name: "Duplicate",
                 last_name: "Client",
                 email: "duplicate-client@example.com",
                 has_tax_returns: true,
                 tax_year: 2026
               }
             },
             headers: auth_headers_for(staff_user)
      end.not_to change(Client, :count)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(JSON.parse(response.body).fetch("errors")).to include(
        "A tax return with these client, year, return type, and form details already exists"
      )
    end
  end

  describe "POST /api/v1/clients/:id/archive and /unarchive" do
    let(:client) { Client.create!(first_name: "Archive", last_name: "Me") }

    it "archives an ordinary client and writes the audit row" do
      post "/api/v1/clients/#{client.id}/archive", headers: auth_headers_for(staff_user)

      expect(response).to have_http_status(:ok)
      body = JSON.parse(response.body, symbolize_names: true)
      expect(body[:client][:id]).to eq(client.id)
      expect(client.reload).to be_archived
      expect(client.status_events.sole).to have_attributes(kind: "archived", actor_user_id: staff_user.id, merged_into_client_id: nil)

      log = AuditLog.where(auditable: client).sole
      expect(log).to have_attributes(action: "archived", user_id: staff_user.id, metadata: "Archived Archive Me")
      expect(log.description).to eq("Archived client Archive Me")
    end

    it "unarchives the client and writes the audit row" do
      client.archive!

      post "/api/v1/clients/#{client.id}/unarchive", headers: auth_headers_for(staff_user)

      expect(response).to have_http_status(:ok)
      expect(client.reload).not_to be_archived
      expect(client.status_events.chronological.map(&:kind)).to eq(%w[archived unarchived])
      expect(AuditLog.where(auditable: client).sole).to have_attributes(action: "unarchived", user_id: staff_user.id)
    end

    it "does nothing, and writes no second event or audit row, when archiving twice" do
      client.archive!
      archived_at = client.reload.archived_at

      post "/api/v1/clients/#{client.id}/archive", headers: auth_headers_for(staff_user)

      expect(response).to have_http_status(:ok)
      expect(client.reload.archived_at).to eq(archived_at)
      expect(client.status_events.count).to eq(1)
      expect(AuditLog.where(auditable: client)).to be_empty
    end

    it "keeps a merged client merged when its archive is requested again" do
      survivor = Client.create!(first_name: "Sur", last_name: "Vivor", client_type: "business", business_name: "Survivor Co")
      client.archive!(merged_into: survivor)

      post "/api/v1/clients/#{client.id}/archive", headers: auth_headers_for(staff_user)

      expect(response).to have_http_status(:ok)
      expect(client.status_events.chronological.map(&:kind)).to eq(%w[merged])
      expect(AuditLog.where(auditable: client)).to be_empty
      row = Payroll::WorkChoicesBuilder.new.call[:clients].find { |c| c[:id] == client.id }
      expect(row).to include(status: "merged", merged_into_client_id: survivor.id, current_client_id: survivor.id)
    end

    it "does nothing, and writes no event or audit row, when unarchiving an active client" do
      post "/api/v1/clients/#{client.id}/unarchive", headers: auth_headers_for(staff_user)

      expect(response).to have_http_status(:ok)
      expect(client.status_events).to be_empty
      expect(AuditLog.where(auditable: client)).to be_empty
    end

    it "leaves the client active when the audit row can't be written" do
      allow(AuditLog).to receive(:log).and_raise(ActiveRecord::RecordInvalid.new(AuditLog.new))

      post "/api/v1/clients/#{client.id}/archive", headers: auth_headers_for(staff_user)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(client.reload).not_to be_archived
      expect(AuditLog.where(auditable: client)).to be_empty
    end

    it "leaves the client archived when the unarchive audit row can't be written" do
      client.archive!
      allow(AuditLog).to receive(:log).and_raise(ActiveRecord::RecordInvalid.new(AuditLog.new))

      post "/api/v1/clients/#{client.id}/unarchive", headers: auth_headers_for(staff_user)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(client.reload).to be_archived
    end
  end
end
