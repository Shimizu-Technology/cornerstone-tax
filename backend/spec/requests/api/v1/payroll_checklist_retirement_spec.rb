# frozen_string_literal: true

require "rails_helper"
require_relative "../../../support/env_helpers"

RSpec.describe "Api::V1 Payroll Checklist Retirement (#862)", type: :request do
  include EnvHelpers

  def auth_headers_for(user, extra = {})
    {
      "Authorization" => "Bearer test-token-#{user.id}",
      "Content-Type" => "application/json"
    }.merge(extra)
  end

  def stub_clerk_for(user)
    allow(ClerkAuth).to receive(:verify).and_return(
      {
        "sub" => user.clerk_id,
        "email" => user.email
      }
    )
  end

  # The rollout gate is default-off; the ON-state specs enable it explicitly and the
  # "feature gate OFF" group below overrides it per example.
  around do |example|
    with_env(
      "PAYROLL_APP_BASE_URL" => "https://payroll.cornerstone.example",
      "PAYROLL_CHECKLIST_RETIREMENT_ENABLED" => "true"
    ) { example.run }
  end

  let!(:admin) do
    User.create!(
      clerk_id: "spec-admin-p215-retire",
      email: "admin-p215-retire@example.com",
      role: "admin",
      first_name: "Dafne",
      last_name: "Admin"
    )
  end

  let!(:employee) do
    User.create!(
      clerk_id: "spec-employee-p215-retire",
      email: "employee-p215-retire@example.com",
      role: "employee",
      first_name: "Kami",
      last_name: "Staff"
    )
  end

  let!(:client_user) do
    User.create!(
      clerk_id: "spec-client-p215-retire",
      email: "client-p215-retire@example.com",
      role: "client",
      first_name: "Portal",
      last_name: "User"
    )
  end

  let!(:live_ready_client) do
    Client.create!(
      first_name: "Harbor",
      last_name: "Finch",
      business_name: "Harbor Finch LLC",
      client_type: "business",
      email: "harbor-finch-p215@example.com"
    )
  end

  let!(:pending_client) do
    Client.create!(
      first_name: "Pacific",
      last_name: "Pending",
      business_name: "Pacific Pending Co",
      client_type: "business",
      email: "pacific-pending-p215@example.com"
    )
  end

  let!(:payroll_template) { PayrollChecklistTemplateService.ensure_default_template!(created_by: admin) }
  let!(:alt_payroll_template) do
    OperationTemplate.create!(
      name: "Alt Biweekly Payroll #{SecureRandom.hex(4)}",
      category: "payroll",
      recurrence_type: "biweekly",
      auto_generate: true,
      is_active: true,
      created_by: admin
    ).tap { |t| t.operation_template_tasks.create!(title: "Run alt payroll", position: 1) }
  end

  let!(:bookkeeping_template) do
    OperationTemplate.create!(
      name: "Monthly Bookkeeping #{SecureRandom.hex(4)}",
      category: "bookkeeping",
      recurrence_type: "monthly",
      auto_generate: true,
      is_active: true,
      created_by: admin
    ).tap { |t| t.operation_template_tasks.create!(title: "Close monthly books", position: 1) }
  end

  let!(:live_payroll_assignment) do
    ClientOperationAssignment.create!(
      client: live_ready_client,
      operation_template: payroll_template,
      auto_generate: true,
      assignment_status: "active",
      starts_on: Date.current.beginning_of_month - 30.days,
      created_by: admin
    )
  end

  let!(:live_bookkeeping_assignment) do
    ClientOperationAssignment.create!(
      client: live_ready_client,
      operation_template: bookkeeping_template,
      auto_generate: true,
      assignment_status: "active",
      starts_on: Date.current.beginning_of_month,
      created_by: admin
    )
  end

  let!(:pending_payroll_assignment) do
    ClientOperationAssignment.create!(
      client: pending_client,
      operation_template: payroll_template,
      auto_generate: true,
      assignment_status: "active",
      starts_on: Date.current.beginning_of_month - 30.days,
      created_by: admin
    )
  end

  let!(:open_payroll_cycle) do
    GenerateOperationCycleService.new(
      client: live_ready_client,
      operation_template: payroll_template,
      assignment: live_payroll_assignment,
      period_start: Date.current.beginning_of_month,
      period_end: Date.current.beginning_of_month + 13.days,
      generation_mode: "manual",
      generated_by: admin
    ).call.cycle
  end

  let!(:completed_historical_cycle) do
    cycle = GenerateOperationCycleService.new(
      client: live_ready_client,
      operation_template: payroll_template,
      assignment: live_payroll_assignment,
      period_start: Date.current.beginning_of_month - 14.days,
      period_end: Date.current.beginning_of_month - 1.day,
      generation_mode: "manual",
      generated_by: admin
    ).call.cycle
    cycle.operation_tasks.update_all(status: "done", completed_at: 10.days.ago, completed_by_id: admin.id)
    cycle.update!(status: "completed")
    cycle
  end

  def retire_live_ready_client!(idempotency_key: "retire-live-ready-1")
    open_tasks = open_payroll_cycle.operation_tasks.ordered.to_a
    open_tasks.first.update!(status: "done", completed_at: 1.day.ago, completed_by: admin)
    dispositions = open_tasks[1..].map do |task|
      {
        operation_task_id: task.id,
        disposition: "transferred_to_c03",
        owner: "Dafne Admin",
        proof: "C-03 Payroll Run Board #88"
      }
    end

    stub_clerk_for(admin)
    post "/api/v1/clients/#{live_ready_client.id}/payroll_checklist_retirement",
         params: {
           retirement: {
             c03_verified_at: Time.current.iso8601,
             c03_verified_by: "Dafne Admin",
             c03_verification_reference: "C03-VERIFIED-HARBOR-88",
             payroll_company_id: "88",
             notes: "Rehearsal cutover complete",
             idempotency_key: idempotency_key,
             step_dispositions: dispositions
           }
         }.to_json,
         headers: auth_headers_for(admin)
  end

  describe "authorization, authentication, and Cache-Control headers" do
    it "rejects unauthenticated requests with 401 across retirement and admin-only fenced endpoints" do
      next_start = Date.current.beginning_of_month + 14.days
      next_end = next_start + 13.days

      get "/api/v1/clients/#{live_ready_client.id}/payroll_checklist_retirement"
      expect(response).to have_http_status(:unauthorized)
      expect(response.headers["Cache-Control"]).to include("no-store")

      post "/api/v1/clients/#{live_ready_client.id}/payroll_checklist_retirement",
           params: { retirement: { c03_verified_by: "Anon" } }.to_json,
           headers: { "Content-Type" => "application/json" }
      expect(response).to have_http_status(:unauthorized)
      expect(response.headers["Cache-Control"]).to include("no-store")

      post "/api/v1/payroll_checklists/periods/#{completed_historical_cycle.id}/reopen"
      expect(response).to have_http_status(:unauthorized)

      post "/api/v1/clients/#{live_ready_client.id}/operation_cycles/generate",
           params: { operation_template_id: payroll_template.id, period_start: next_start.iso8601, period_end: next_end.iso8601 }.to_json,
           headers: { "Content-Type" => "application/json" }
      expect(response).to have_http_status(:unauthorized)

      post "/api/v1/clients/#{live_ready_client.id}/operation_assignments",
           params: { assignment: { operation_template_id: alt_payroll_template.id } }.to_json,
           headers: { "Content-Type" => "application/json" }
      expect(response).to have_http_status(:unauthorized)

      patch "/api/v1/client_operation_assignments/#{live_payroll_assignment.id}",
            params: { assignment: { assignment_status: "paused" } }.to_json,
            headers: { "Content-Type" => "application/json" }
      expect(response).to have_http_status(:unauthorized)
    end

    it "allows staff to read preflight with Cache-Control: no-store but forbids portal clients and non-admin writes" do
      next_start = Date.current.beginning_of_month + 14.days
      next_end = next_start + 13.days

      stub_clerk_for(client_user)
      get "/api/v1/clients/#{live_ready_client.id}/payroll_checklist_retirement", headers: auth_headers_for(client_user)
      expect(response).to have_http_status(:forbidden)
      expect(response.headers["Cache-Control"]).to include("no-store")

      stub_clerk_for(employee)
      get "/api/v1/clients/#{live_ready_client.id}/payroll_checklist_retirement", headers: auth_headers_for(employee)
      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("no-store")
      body = JSON.parse(response.body)
      expect(body["status"]).to eq("pending")
      expect(body["outstanding_steps_count"]).to eq(6)

      post "/api/v1/clients/#{live_ready_client.id}/payroll_checklist_retirement",
           params: { retirement: { c03_verified_by: "Kami" } }.to_json,
           headers: auth_headers_for(employee)
      expect(response).to have_http_status(:forbidden)
      expect(response.headers["Cache-Control"]).to include("no-store")

      post "/api/v1/payroll_checklists/periods/#{completed_historical_cycle.id}/reopen", headers: auth_headers_for(employee)
      expect(response).to have_http_status(:forbidden)

      post "/api/v1/clients/#{live_ready_client.id}/operation_cycles/generate",
           params: { operation_template_id: payroll_template.id, period_start: next_start.iso8601, period_end: next_end.iso8601 }.to_json,
           headers: auth_headers_for(employee)
      expect(response).to have_http_status(:forbidden)

      post "/api/v1/clients/#{live_ready_client.id}/operation_assignments",
           params: { assignment: { operation_template_id: alt_payroll_template.id } }.to_json,
           headers: auth_headers_for(employee)
      expect(response).to have_http_status(:forbidden)

      patch "/api/v1/client_operation_assignments/#{live_payroll_assignment.id}",
            params: { assignment: { assignment_status: "paused" } }.to_json,
            headers: auth_headers_for(employee)
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "retirement validation, idempotency, and Cache-Control" do
    it "refuses retirement when open steps are unaccounted and supports deterministic idempotent replay" do
      stub_clerk_for(admin)
      post "/api/v1/clients/#{live_ready_client.id}/payroll_checklist_retirement",
           params: {
             retirement: {
               c03_verified_at: Time.current.iso8601,
               c03_verified_by: "Dafne Admin",
               c03_verification_reference: "C03-VERIFIED-HARBOR-88",
               step_dispositions: []
             }
           }.to_json,
           headers: auth_headers_for(admin)

      expect(response).to have_http_status(:unprocessable_entity)
      expect(response.headers["Cache-Control"]).to include("no-store")
      err_body = JSON.parse(response.body)
      expect(err_body["code"]).to eq("open_payroll_steps_unaccounted")
      expect(err_body["unaccounted_steps"].size).to eq(6)

      retire_live_ready_client!(idempotency_key: "rehearsal-key-1")
      expect(response).to have_http_status(:created)
      expect(response.headers["Cache-Control"]).to include("no-store")
      retired_body = JSON.parse(response.body)
      expect(retired_body["idempotent_replay"]).to be(false)
      expect(retired_body.dig("retirement", "payroll_run_board_url")).to eq("https://payroll.cornerstone.example/app/client-inbox?client=88")
      expect(retired_body.dig("retirement", "transferred_steps_count")).to eq(5)

      post "/api/v1/clients/#{live_ready_client.id}/payroll_checklist_retirement",
           params: {
             retirement: {
               c03_verified_at: retired_body.dig("retirement", "c03_verified_at"),
               c03_verified_by: "Dafne Admin",
               c03_verification_reference: "C03-VERIFIED-HARBOR-88",
               payroll_company_id: "88",
               notes: "Rehearsal cutover complete",
               idempotency_key: "rehearsal-key-1",
               step_dispositions: open_payroll_cycle.operation_tasks.ordered.to_a[1..].map do |task|
                 {
                   operation_task_id: task.id,
                   disposition: "transferred_to_c03",
                   owner: "Dafne Admin",
                   proof: "C-03 Payroll Run Board #88"
                 }
               end
             }
           }.to_json,
           headers: auth_headers_for(admin)
      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(JSON.parse(response.body)["idempotent_replay"]).to be(true)

      post "/api/v1/clients/#{live_ready_client.id}/payroll_checklist_retirement",
           params: {
             retirement: {
               c03_verified_at: Time.current.iso8601,
               c03_verified_by: "Dafne Admin",
               c03_verification_reference: "C03-SECOND-TRY"
             }
           }.to_json,
           headers: auth_headers_for(admin)
      expect(response).to have_http_status(:conflict)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(JSON.parse(response.body)["code"]).to eq("payroll_checklist_already_retired")
    end
  end

  describe "post-retirement behavior" do
    before do
      retire_live_ready_client!(idempotency_key: "post-retire-setup")
      expect(response).to have_http_status(:created)
    end

    it "separates retired clients on the board and preserves read-only historical views" do
      stub_clerk_for(employee)
      get "/api/v1/payroll_checklists/board?start=#{Date.current.beginning_of_month}&end=#{Date.current.end_of_month}",
          headers: auth_headers_for(employee)
      expect(response).to have_http_status(:ok)
      board = JSON.parse(response.body)
      expect(board["rows"].map { |r| r["client_id"] }).to eq([ pending_client.id ])
      expect(board["retired_clients"].map { |r| r["client_id"] }).to eq([ live_ready_client.id ])
      expect(board.dig("handoff_summary", "pending_count")).to eq(1)
      expect(board.dig("handoff_summary", "retired_count")).to eq(1)
      retired_entry = board["retired_clients"].first
      expect(retired_entry["historical_periods_count"]).to eq(2)
      expect(retired_entry.dig("retirement", "payroll_run_board_url")).to eq("https://payroll.cornerstone.example/app/client-inbox?client=88")

      get "/api/v1/payroll_checklists/periods/#{open_payroll_cycle.id}", headers: auth_headers_for(employee)
      expect(response).to have_http_status(:ok)
      period_detail = JSON.parse(response.body)
      expect(period_detail["read_only"]).to be(true)
      expect(period_detail.dig("retirement", "c03_verification_reference")).to eq("C03-VERIFIED-HARBOR-88")
      transferred_item = period_detail["items"][1]
      expect(transferred_item.dig("handoff_disposition", "disposition")).to eq("transferred_to_c03")
      expect(transferred_item.dig("handoff_disposition", "owner")).to eq("Dafne Admin")

      get "/api/v1/clients/#{live_ready_client.id}", headers: auth_headers_for(employee)
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body).dig("client", "payroll_checklist_retirement", "c03_verification_reference")).to eq("C03-VERIFIED-HARBOR-88")

      get "/api/v1/operation_tasks?client_id=#{live_ready_client.id}", headers: auth_headers_for(employee)
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)["operation_tasks"]).to be_empty

      get "/api/v1/operation_tasks?client_id=#{live_ready_client.id}&include_done=true", headers: auth_headers_for(employee)
      expect(response).to have_http_status(:ok)
      historical_tasks = JSON.parse(response.body)["operation_tasks"]
      expect(historical_tasks).not_to be_empty
      expect(historical_tasks.all? { |t| t["read_only"] == true }).to be(true)
    end

    it "fences payroll checklist period and item write endpoints with 409 payroll_checklist_retired" do
      stub_clerk_for(admin)
      next_start = Date.current.beginning_of_month + 14.days
      next_end = next_start + 13.days
      payroll_task = open_payroll_cycle.operation_tasks.ordered.second

      expect {
        post "/api/v1/payroll_checklists/periods",
             params: { client_id: live_ready_client.id, start: next_start.iso8601, end: next_end.iso8601 }.to_json,
             headers: auth_headers_for(admin)
      }.not_to change(OperationCycle, :count)
      expect(response).to have_http_status(:conflict)
      expect(JSON.parse(response.body)["code"]).to eq("payroll_checklist_retired")

      post "/api/v1/payroll_checklists/periods/#{open_payroll_cycle.id}/complete", headers: auth_headers_for(admin)
      expect(response).to have_http_status(:conflict)
      expect(JSON.parse(response.body)["code"]).to eq("payroll_checklist_retired")

      post "/api/v1/payroll_checklists/periods/#{completed_historical_cycle.id}/reopen", headers: auth_headers_for(admin)
      expect(response).to have_http_status(:conflict)
      expect(JSON.parse(response.body)["code"]).to eq("payroll_checklist_retired")

      patch "/api/v1/payroll_checklists/items/#{payroll_task.id}/toggle",
            params: { done: true }.to_json,
            headers: auth_headers_for(admin)
      expect(response).to have_http_status(:conflict)
      expect(payroll_task.reload.status).to eq("not_started")

      patch "/api/v1/payroll_checklists/items/#{payroll_task.id}",
            params: { note: "Late note" }.to_json,
            headers: auth_headers_for(admin)
      expect(response).to have_http_status(:conflict)
      expect(payroll_task.reload.notes).to be_nil
    end

    it "fences operation_cycles#generate and operation_tasks write endpoints with 409 payroll_checklist_retired" do
      stub_clerk_for(admin)
      next_start = Date.current.beginning_of_month + 14.days
      next_end = next_start + 13.days
      payroll_task = open_payroll_cycle.operation_tasks.ordered.second
      done_payroll_task = open_payroll_cycle.operation_tasks.ordered.first

      post "/api/v1/clients/#{live_ready_client.id}/operation_cycles/generate",
           params: { operation_template_id: payroll_template.id, period_start: next_start.iso8601, period_end: next_end.iso8601 }.to_json,
           headers: auth_headers_for(admin)
      expect(response).to have_http_status(:conflict)
      expect(JSON.parse(response.body)["code"]).to eq("payroll_checklist_retired")

      post "/api/v1/clients/#{live_ready_client.id}/operation_cycles/generate",
           params: { client_operation_assignment_id: live_payroll_assignment.id, period_start: next_start.iso8601, period_end: next_end.iso8601 }.to_json,
           headers: auth_headers_for(admin)
      expect(response).to have_http_status(:conflict)
      expect(JSON.parse(response.body)["code"]).to eq("payroll_checklist_retired")

      patch "/api/v1/operation_tasks/#{payroll_task.id}",
            params: { operation_task: { status: "in_progress", notes: "Late edit" } }.to_json,
            headers: auth_headers_for(admin)
      expect(response).to have_http_status(:conflict)
      expect(JSON.parse(response.body)["code"]).to eq("payroll_checklist_retired")

      post "/api/v1/operation_tasks/#{payroll_task.id}/complete",
           params: { evidence_note: "Late complete" }.to_json,
           headers: auth_headers_for(admin)
      expect(response).to have_http_status(:conflict)
      expect(JSON.parse(response.body)["code"]).to eq("payroll_checklist_retired")

      post "/api/v1/operation_tasks/#{done_payroll_task.id}/reopen", headers: auth_headers_for(admin)
      expect(response).to have_http_status(:conflict)
      expect(JSON.parse(response.body)["code"]).to eq("payroll_checklist_retired")
      expect(done_payroll_task.reload.status).to eq("done")
    end

    it "fences payroll assignment create, update, and non-payroll-to-payroll template switch with 409 payroll_checklist_retired" do
      stub_clerk_for(admin)

      post "/api/v1/clients/#{live_ready_client.id}/operation_assignments",
           params: { assignment: { operation_template_id: alt_payroll_template.id, assignment_status: "active" } }.to_json,
           headers: auth_headers_for(admin)
      expect(response).to have_http_status(:conflict)
      expect(JSON.parse(response.body)["code"]).to eq("payroll_checklist_retired")

      patch "/api/v1/client_operation_assignments/#{live_payroll_assignment.id}",
            params: { assignment: { assignment_status: "active", auto_generate: true } }.to_json,
            headers: auth_headers_for(admin)
      expect(response).to have_http_status(:conflict)
      expect(JSON.parse(response.body)["code"]).to eq("payroll_checklist_retired")
      expect(live_payroll_assignment.reload.assignment_status).to eq("paused")

      # Attempting to switch an existing non-payroll assignment onto a payroll template must hit the 409 fence
      patch "/api/v1/client_operation_assignments/#{live_bookkeeping_assignment.id}",
            params: { assignment: { operation_template_id: alt_payroll_template.id } }.to_json,
            headers: auth_headers_for(admin)
      expect(response).to have_http_status(:conflict)
      expect(JSON.parse(response.body)["code"]).to eq("payroll_checklist_retired")
      expect(live_bookkeeping_assignment.reload.operation_template_id).to eq(bookkeeping_template.id)
    end

    it "refuses reclassifying a payroll template away from payroll while retired clients reference it" do
      stub_clerk_for(admin)

      # Referenced by retired client via assignment + cycles
      patch "/api/v1/operation_templates/#{payroll_template.id}",
            params: { operation_template: { category: "bookkeeping" } }.to_json,
            headers: auth_headers_for(admin)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(JSON.parse(response.body)["error"]).to include("cannot be changed from payroll while retired clients reference this template")
      expect(payroll_template.reload.category).to eq("payroll")

      # Referenced by retired client via cycle only (no assignment)
      cycle_only_template = OperationTemplate.create!(
        name: "Cycle-Only Payroll #{SecureRandom.hex(4)}",
        category: "payroll",
        recurrence_type: "biweekly",
        auto_generate: false,
        is_active: true,
        created_by: admin
      )
      OperationCycle.insert!({
        client_id: live_ready_client.id,
        operation_template_id: cycle_only_template.id,
        period_start: Date.current.beginning_of_month - 60.days,
        period_end: Date.current.beginning_of_month - 47.days,
        cycle_label: "Historical Cycle Only",
        generation_mode: "manual",
        status: "completed",
        created_at: Time.current,
        updated_at: Time.current
      })

      patch "/api/v1/operation_templates/#{cycle_only_template.id}",
            params: { operation_template: { category: "general" } }.to_json,
            headers: auth_headers_for(admin)
      expect(response).to have_http_status(:unprocessable_entity)
      expect(cycle_only_template.reload.category).to eq("payroll")

      # Unreferenced payroll template can still be reclassified
      patch "/api/v1/operation_templates/#{alt_payroll_template.id}",
            params: { operation_template: { category: "custom" } }.to_json,
            headers: auth_headers_for(admin)
      expect(response).to have_http_status(:ok)
      expect(alt_payroll_template.reload.category).to eq("custom")
    end

    it "skips retired clients in automatic payroll generation while still generating pending payroll and retired non-payroll cycles" do
      next_start = Date.current.beginning_of_month + 14.days
      AutoGenerateOperationCyclesJob.perform_now(run_date: next_start, generated_by_id: admin.id)

      expect(
        live_ready_client.operation_cycles.joins(:operation_template).where(operation_templates: { category: "payroll" }).count
      ).to eq(2)
      expect(
        live_ready_client.operation_cycles.where(operation_template: bookkeeping_template).count
      ).to eq(1)
      expect(
        pending_client.operation_cycles.where(operation_template: payroll_template).count
      ).to eq(1)

      expect {
        EnsurePayrollChecklistPeriodsService.new(
          assignments: ClientOperationAssignment.where(id: live_payroll_assignment.id),
          period_starts: [ next_start + 14.days ],
          generated_by: admin
        ).call
      }.not_to change(OperationCycle, :count)
    end

    it "keeps pending clients, non-payroll operations, and the Daily Task Board working normally" do
      next_start = Date.current.beginning_of_month + 14.days

      # Pending client uses old payroll checklist normally
      stub_clerk_for(employee)
      post "/api/v1/payroll_checklists/periods",
           params: {
             client_id: pending_client.id,
             start: (next_start + 28.days).iso8601,
             end: (next_start + 41.days).iso8601
           }.to_json,
           headers: auth_headers_for(employee)
      expect(response).to have_http_status(:created)
      pending_period_id = JSON.parse(response.body).dig("period", "id")

      get "/api/v1/payroll_checklists/periods/#{pending_period_id}", headers: auth_headers_for(employee)
      expect(response).to have_http_status(:ok)
      pending_detail = JSON.parse(response.body)
      expect(pending_detail["read_only"]).to be(false)

      pending_item_id = pending_detail["items"].first["id"]
      patch "/api/v1/payroll_checklists/items/#{pending_item_id}/toggle",
            params: { done: true }.to_json,
            headers: auth_headers_for(employee)
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body).dig("item", "done")).to be(true)

      # Non-payroll operations work normally for the retired client
      stub_clerk_for(admin)
      AutoGenerateOperationCyclesJob.perform_now(run_date: next_start, generated_by_id: admin.id)
      bookkeeping_cycle = live_ready_client.operation_cycles.find_by!(operation_template: bookkeeping_template)
      bookkeeping_task = bookkeeping_cycle.operation_tasks.first

      patch "/api/v1/client_operation_assignments/#{live_bookkeeping_assignment.id}",
            params: { assignment: { auto_generate: false } }.to_json,
            headers: auth_headers_for(admin)
      expect(response).to have_http_status(:ok)

      post "/api/v1/operation_tasks/#{bookkeeping_task.id}/complete",
           params: {}.to_json,
           headers: auth_headers_for(admin)
      expect(response).to have_http_status(:ok)
      expect(bookkeeping_task.reload.status).to eq("done")

      # Everyday Daily Task Board works normally for the retired client
      stub_clerk_for(employee)
      post "/api/v1/daily_tasks",
           params: {
             daily_task: {
               title: "Call Harbor Finch about GRT",
               task_date: Date.current.iso8601,
               client_id: live_ready_client.id
             }
           }.to_json,
           headers: auth_headers_for(employee)
      expect(response).to have_http_status(:created)
      daily_task_id = JSON.parse(response.body).dig("daily_task", "id")

      post "/api/v1/daily_tasks/#{daily_task_id}/complete", headers: auth_headers_for(employee)
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body).dig("daily_task", "status")).to eq("done")
    end
  end

  describe "feature gate PAYROLL_CHECKLIST_RETIREMENT_ENABLED OFF (default)" do
    def retirement_state_snapshot
      {
        retirements: ClientPayrollChecklistRetirement.count,
        audit_logs: AuditLog.count,
        cycles: OperationCycle.order(:id).pluck(:id, :status, :updated_at),
        tasks: OperationTask.order(:id).pluck(:id, :status, :updated_at),
        assignments: ClientOperationAssignment.order(:id).pluck(:id, :assignment_status, :updated_at)
      }
    end

    def retirement_payload
      {
        retirement: {
          c03_verified_at: Time.current.iso8601,
          c03_verified_by: "Dafne Admin",
          c03_verification_reference: "C03-VERIFIED-HARBOR-88",
          payroll_company_id: "88",
          idempotency_key: "retire-while-disabled",
          step_dispositions: open_payroll_cycle.operation_tasks.ordered.map do |task|
            { operation_task_id: task.id, disposition: "transferred_to_c03", owner: "Dafne Admin", proof: "C-03 #88" }
          end
        }
      }.to_json
    end

    [ nil, "", "false", "0", "FALSE", "yes", "1" ].each do |flag_value|
      it "rejects GET and POST with 404 feature_disabled and mutates nothing when the flag is #{flag_value.inspect}" do
        with_env("PAYROLL_CHECKLIST_RETIREMENT_ENABLED" => flag_value) do
          stub_clerk_for(admin)
          before_state = retirement_state_snapshot

          get "/api/v1/clients/#{live_ready_client.id}/payroll_checklist_retirement", headers: auth_headers_for(admin)
          expect(response).to have_http_status(:not_found)
          expect(response.headers["Cache-Control"]).to include("no-store")
          expect(JSON.parse(response.body)).to eq(
            "error" => "Payroll checklist retirement is disabled.",
            "code" => "feature_disabled"
          )

          post "/api/v1/clients/#{live_ready_client.id}/payroll_checklist_retirement",
               params: retirement_payload,
               headers: auth_headers_for(admin)
          expect(response).to have_http_status(:not_found)
          expect(response.headers["Cache-Control"]).to include("no-store")
          expect(JSON.parse(response.body)["code"]).to eq("feature_disabled")

          expect(retirement_state_snapshot).to eq(before_state)
        end
      end
    end

    it "rejects unauthenticated and non-admin callers identically, without revealing anything" do
      with_env("PAYROLL_CHECKLIST_RETIREMENT_ENABLED" => nil) do
        get "/api/v1/clients/#{live_ready_client.id}/payroll_checklist_retirement"
        expect(response).to have_http_status(:not_found)
        expect(JSON.parse(response.body)["code"]).to eq("feature_disabled")

        stub_clerk_for(employee)
        post "/api/v1/clients/#{live_ready_client.id}/payroll_checklist_retirement",
             params: retirement_payload,
             headers: auth_headers_for(employee)
        expect(response).to have_http_status(:not_found)
        expect(JSON.parse(response.body)["code"]).to eq("feature_disabled")
        expect(ClientPayrollChecklistRetirement.count).to eq(0)
      end
    end

    it "treats surrounding whitespace and mixed case of \"true\" as enabled (same parsing as PR #82)" do
      with_env("PAYROLL_CHECKLIST_RETIREMENT_ENABLED" => " True ") do
        stub_clerk_for(admin)
        get "/api/v1/clients/#{live_ready_client.id}/payroll_checklist_retirement", headers: auth_headers_for(admin)
        expect(response).to have_http_status(:ok)
      end
    end

    it "keeps the operations, checklist board, client, and assignment endpoints working and reports the feature as disabled" do
      with_env("PAYROLL_CHECKLIST_RETIREMENT_ENABLED" => nil) do
        stub_clerk_for(admin)
        start_date = Date.current.beginning_of_month
        end_date = Date.current.end_of_month

        get "/api/v1/payroll_checklists/board",
            params: { start: start_date.iso8601, end: end_date.iso8601 },
            headers: auth_headers_for(admin)
        expect(response).to have_http_status(:ok)
        board = JSON.parse(response.body)
        expect(board["payroll_checklist_retirement_enabled"]).to eq(false)
        expect(board["rows"].map { |row| row["client_id"] }).to include(live_ready_client.id)

        get "/api/v1/clients/#{live_ready_client.id}", headers: auth_headers_for(admin)
        expect(response).to have_http_status(:ok)
        expect(JSON.parse(response.body).dig("client", "payroll_checklist_retirement_enabled")).to eq(false)

        get "/api/v1/clients/#{live_ready_client.id}/operation_assignments", headers: auth_headers_for(admin)
        expect(response).to have_http_status(:ok)

        get "/api/v1/clients/#{live_ready_client.id}/operation_cycles", headers: auth_headers_for(admin)
        expect(response).to have_http_status(:ok)

        open_task = open_payroll_cycle.operation_tasks.ordered.first
        post "/api/v1/operation_tasks/#{open_task.id}/complete",
             params: {}.to_json,
             headers: auth_headers_for(admin)
        expect(response).to have_http_status(:ok)
        expect(open_task.reload.status).to eq("done")

        post "/api/v1/clients/#{live_ready_client.id}/operation_assignments",
             params: { assignment: { operation_template_id: alt_payroll_template.id } }.to_json,
             headers: auth_headers_for(admin)
        expect(response).to have_http_status(:created)
      end
    end

    it "reports the feature as enabled on the board and client payloads when the flag is true" do
      stub_clerk_for(admin)
      get "/api/v1/payroll_checklists/board", headers: auth_headers_for(admin)
      expect(JSON.parse(response.body)["payroll_checklist_retirement_enabled"]).to eq(true)

      get "/api/v1/clients/#{live_ready_client.id}", headers: auth_headers_for(admin)
      expect(JSON.parse(response.body).dig("client", "payroll_checklist_retirement_enabled")).to eq(true)
    end

    it "keeps the backend write fences for an already-retired client even while the flag is OFF" do
      retire_live_ready_client!
      expect(response).to have_http_status(:created)

      with_env("PAYROLL_CHECKLIST_RETIREMENT_ENABLED" => nil) do
        stub_clerk_for(admin)
        next_start = Date.current.beginning_of_month + 14.days
        post "/api/v1/clients/#{live_ready_client.id}/operation_cycles/generate",
             params: {
               operation_template_id: payroll_template.id,
               period_start: next_start.iso8601,
               period_end: (next_start + 13.days).iso8601
             }.to_json,
             headers: auth_headers_for(admin)
        expect(response).to have_http_status(:conflict)
        expect(JSON.parse(response.body)["code"]).to eq("payroll_checklist_retired")
      end
    end
  end
end
