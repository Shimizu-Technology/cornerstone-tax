# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1 Payroll Checklist Retirement (#862)", type: :request do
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

  around do |example|
    original = ENV["PAYROLL_APP_BASE_URL"]
    ENV["PAYROLL_APP_BASE_URL"] = "https://payroll.cornerstone.example"
    example.run
  ensure
    original.nil? ? ENV.delete("PAYROLL_APP_BASE_URL") : ENV["PAYROLL_APP_BASE_URL"] = original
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

  describe "authorization and preflight" do
    it "allows staff to read preflight but restricts retiring to admins" do
      stub_clerk_for(client_user)
      get "/api/v1/clients/#{live_ready_client.id}/payroll_checklist_retirement", headers: auth_headers_for(client_user)
      expect(response).to have_http_status(:forbidden)

      stub_clerk_for(employee)
      get "/api/v1/clients/#{live_ready_client.id}/payroll_checklist_retirement", headers: auth_headers_for(employee)
      expect(response).to have_http_status(:ok)
      body = JSON.parse(response.body)
      expect(body["status"]).to eq("pending")
      expect(body["outstanding_steps_count"]).to eq(6)

      post "/api/v1/clients/#{live_ready_client.id}/payroll_checklist_retirement",
           params: { retirement: { c03_verified_by: "Kami" } }.to_json,
           headers: auth_headers_for(employee)
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "client-by-client rehearsal (live-ready retired vs pending active)" do
    it "retires the live-ready client, fences every payroll write path, preserves history, and keeps pending client + non-payroll + daily tasks working" do
      # 1. Refuses retirement when open steps are not accounted for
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
      err_body = JSON.parse(response.body)
      expect(err_body["code"]).to eq("open_payroll_steps_unaccounted")
      expect(err_body["unaccounted_steps"].size).to eq(6)

      # 2. Retire after accounting for open cycle & unfinished steps
      retire_live_ready_client!(idempotency_key: "rehearsal-key-1")
      expect(response).to have_http_status(:created)
      retired_body = JSON.parse(response.body)
      expect(retired_body["idempotent_replay"]).to be(false)
      expect(retired_body.dig("retirement", "payroll_run_board_url")).to eq("https://payroll.cornerstone.example/app/client-inbox?client=88")
      expect(retired_body.dig("retirement", "transferred_steps_count")).to eq(5)

      # 3. Repeated retirement with same idempotency_key returns single deterministic outcome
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
      expect(JSON.parse(response.body)["idempotent_replay"]).to be(true)

      # Repeated retirement with no key returns 409 Conflict with existing recorded outcome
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
      expect(JSON.parse(response.body)["code"]).to eq("payroll_checklist_already_retired")

      # 4. Payroll Checklist Board separates retired client (read-only history + C-03 pointer) from pending client (active)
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

      # 5. Historical reads remain intact & marked read_only for retired client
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

      # Active operation_tasks queue excludes retired payroll tasks; include_done=true preserves historical reads
      get "/api/v1/operation_tasks?client_id=#{live_ready_client.id}", headers: auth_headers_for(employee)
      expect(response).to have_http_status(:ok)
      expect(JSON.parse(response.body)["operation_tasks"]).to be_empty

      get "/api/v1/operation_tasks?client_id=#{live_ready_client.id}&include_done=true", headers: auth_headers_for(employee)
      expect(response).to have_http_status(:ok)
      historical_tasks = JSON.parse(response.body)["operation_tasks"]
      expect(historical_tasks).not_to be_empty
      expect(historical_tasks.all? { |t| t["read_only"] == true }).to be(true)

      # 6. EVERY payroll write path is fenced with 409 Conflict for retired client
      stub_clerk_for(admin)
      next_start = Date.current.beginning_of_month + 14.days
      next_end = next_start + 13.days
      payroll_task = open_payroll_cycle.operation_tasks.ordered.second

      # 6a. Manual payroll checklist period creation
      expect {
        post "/api/v1/payroll_checklists/periods",
             params: { client_id: live_ready_client.id, start: next_start.iso8601, end: next_end.iso8601 }.to_json,
             headers: auth_headers_for(admin)
      }.not_to change(OperationCycle, :count)
      expect(response).to have_http_status(:conflict)
      expect(JSON.parse(response.body)["code"]).to eq("payroll_checklist_retired")

      # 6b. Period complete & reopen
      post "/api/v1/payroll_checklists/periods/#{open_payroll_cycle.id}/complete", headers: auth_headers_for(admin)
      expect(response).to have_http_status(:conflict)
      expect(JSON.parse(response.body)["code"]).to eq("payroll_checklist_retired")

      post "/api/v1/payroll_checklists/periods/#{completed_historical_cycle.id}/reopen", headers: auth_headers_for(admin)
      expect(response).to have_http_status(:conflict)
      expect(JSON.parse(response.body)["code"]).to eq("payroll_checklist_retired")

      # 6c. Direct payroll checklist item toggle & update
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

      # 6d. Direct operation_cycles#generate (by template_id and by assignment_id)
      post "/api/v1/clients/#{live_ready_client.id}/operation_cycles/generate",
           params: { operation_template_id: payroll_template.id, period_start: next_start.iso8601, period_end: next_end.iso8601 }.to_json,
           headers: auth_headers_for(admin)
      expect(response).to have_http_status(:conflict)
      expect(JSON.parse(response.body)["code"]).to eq("payroll_checklist_retired")

      post "/api/v1/clients/#{live_ready_client.id}/operation_cycles/generate",
           params: { client_operation_assignment_id: live_payroll_assignment.id, period_start: next_start.iso8601, period_end: next_end.iso8601 }.to_json,
           headers: auth_headers_for(admin)
      expect(response).to have_http_status(:conflict)

      # 6e. Direct operation_tasks update / complete / reopen
      patch "/api/v1/operation_tasks/#{payroll_task.id}",
            params: { operation_task: { status: "in_progress", notes: "Late edit" } }.to_json,
            headers: auth_headers_for(admin)
      expect(response).to have_http_status(:conflict)

      post "/api/v1/operation_tasks/#{payroll_task.id}/complete",
           params: { evidence_note: "Late complete" }.to_json,
           headers: auth_headers_for(admin)
      expect(response).to have_http_status(:conflict)

      done_payroll_task = open_payroll_cycle.operation_tasks.ordered.first
      post "/api/v1/operation_tasks/#{done_payroll_task.id}/reopen", headers: auth_headers_for(admin)
      expect(response).to have_http_status(:conflict)
      expect(done_payroll_task.reload.status).to eq("done")

      # 6f. Client operation assignments create & update for payroll templates
      post "/api/v1/clients/#{live_ready_client.id}/operation_assignments",
           params: { assignment: { operation_template_id: alt_payroll_template.id, assignment_status: "active" } }.to_json,
           headers: auth_headers_for(admin)
      expect(response).to have_http_status(:conflict)

      patch "/api/v1/client_operation_assignments/#{live_payroll_assignment.id}",
            params: { assignment: { assignment_status: "active", auto_generate: true } }.to_json,
            headers: auth_headers_for(admin)
      expect(response).to have_http_status(:conflict)
      expect(live_payroll_assignment.reload.assignment_status).to eq("paused")

      # 6g. Automatic generation (Job, Service, and EnsurePayrollChecklistPeriodsService)
      auto_run_date = next_start
      AutoGenerateOperationCyclesJob.perform_now(run_date: auto_run_date, generated_by_id: admin.id)

      # Retired client gets ZERO new payroll cycles, but DOES get its monthly bookkeeping cycle!
      expect(
        live_ready_client.operation_cycles.joins(:operation_template).where(operation_templates: { category: "payroll" }).count
      ).to eq(2)
      expect(
        live_ready_client.operation_cycles.where(operation_template: bookkeeping_template).count
      ).to eq(1)
      # Pending client DOES get its auto-generated payroll cycle!
      expect(
        pending_client.operation_cycles.where(operation_template: payroll_template).count
      ).to eq(1)

      # EnsurePayrollChecklistPeriodsService skips retired client even if passed directly
      expect {
        EnsurePayrollChecklistPeriodsService.new(
          assignments: ClientOperationAssignment.where(id: live_payroll_assignment.id),
          period_starts: [ next_start + 14.days ],
          generated_by: admin
        ).call
      }.not_to change(OperationCycle, :count)

      # 7. Pending client can still use the old payroll checklist normally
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

      # 8. Non-payroll operations work normally for the retired client
      stub_clerk_for(admin)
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

      # 9. Everyday Daily Task Board works normally for the retired client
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
end
