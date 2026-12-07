# frozen_string_literal: true

require "rails_helper"

RSpec.describe PayrollChecklistRetirementService, type: :service do
  let!(:admin) do
    User.create!(
      clerk_id: "spec-admin-retirement-svc",
      email: "admin-retirement-svc@example.com",
      role: "admin",
      first_name: "Spec",
      last_name: "Admin"
    )
  end

  let!(:client) do
    Client.create!(
      first_name: "Harbor",
      last_name: "Finch",
      business_name: "Harbor Finch LLC",
      client_type: "business",
      email: "harbor-finch@example.com"
    )
  end

  let!(:payroll_template) { PayrollChecklistTemplateService.ensure_default_template!(created_by: admin) }
  let!(:bookkeeping_template) do
    OperationTemplate.create!(
      name: "Monthly Bookkeeping #{SecureRandom.hex(4)}",
      category: "bookkeeping",
      recurrence_type: "monthly",
      auto_generate: true,
      is_active: true,
      created_by: admin
    ).tap do |tpl|
      tpl.operation_template_tasks.create!(title: "Reconcile bank", position: 1)
    end
  end

  let!(:payroll_assignment) do
    ClientOperationAssignment.create!(
      client: client,
      operation_template: payroll_template,
      auto_generate: true,
      assignment_status: "active",
      starts_on: Date.current.beginning_of_month,
      created_by: admin
    )
  end

  let!(:bookkeeping_assignment) do
    ClientOperationAssignment.create!(
      client: client,
      operation_template: bookkeeping_template,
      auto_generate: true,
      assignment_status: "active",
      starts_on: Date.current.beginning_of_month,
      created_by: admin
    )
  end

  let(:verified_at) { Time.current.change(usec: 0) }

  describe ".preflight" do
    it "reports open payroll cycles with mapped C-03 step keys for a pending client" do
      cycle = GenerateOperationCycleService.new(
        client: client,
        operation_template: payroll_template,
        assignment: payroll_assignment,
        period_start: Date.current.beginning_of_month,
        period_end: Date.current.beginning_of_month + 13.days,
        generation_mode: "manual",
        generated_by: admin
      ).call.cycle
      cycle.operation_tasks.ordered.first.update!(status: "done", completed_at: Time.current, completed_by: admin)

      preflight = described_class.preflight(client)

      expect(preflight[:status]).to eq("pending")
      expect(preflight[:active_payroll_assignments_count]).to eq(1)
      expect(preflight[:open_payroll_cycles].size).to eq(1)
      expect(preflight[:outstanding_steps_count]).to eq(5)
      expect(preflight[:ready_without_step_dispositions]).to be(false)

      prep_step = preflight[:open_payroll_cycles].first[:tasks].find { |t| t[:title] == "Prepare FIT/GRT checks" }
      expect(prep_step[:c03_step_key]).to eq("prep_tax_checks")
    end

    it "reports retired status, resolved board URL, zero open cycles, and retirement summary after retirement" do
      cycle = GenerateOperationCycleService.new(
        client: client,
        operation_template: payroll_template,
        assignment: payroll_assignment,
        period_start: Date.current.beginning_of_month,
        period_end: Date.current.beginning_of_month + 13.days,
        generation_mode: "manual",
        generated_by: admin
      ).call.cycle
      cycle.operation_tasks.update_all(status: "done", completed_at: 1.day.ago, completed_by_id: admin.id)

      retire_result = described_class.new(
        client: client,
        retired_by: admin,
        c03_verified_at: verified_at,
        c03_verified_by: "Dafne Shimizu",
        c03_verification_reference: "C03-RETIRED-PREFLIGHT",
        payroll_run_board_url: "https://payroll.cornerstone.example/app/client-inbox?client=99"
      ).call
      expect(retire_result.success?).to be(true)

      preflight = described_class.preflight(client.reload)
      expect(preflight[:status]).to eq("retired")
      expect(preflight[:payroll_run_board_url]).to eq("https://payroll.cornerstone.example/app/client-inbox?client=99")
      expect(preflight[:active_payroll_assignments_count]).to eq(0)
      expect(preflight[:historical_payroll_cycles_count]).to eq(1)
      expect(preflight[:open_payroll_cycles]).to eq([])
      expect(preflight[:outstanding_steps_count]).to eq(0)
      expect(preflight[:ready_without_step_dispositions]).to be(true)
      expect(preflight.dig(:retirement, :c03_verification_reference)).to eq("C03-RETIRED-PREFLIGHT")
    end
  end

  describe "#call" do
    it "refuses retirement when C-03 verification metadata is missing or URL is unsafe" do
      result = described_class.new(
        client: client,
        retired_by: admin,
        c03_verified_at: nil,
        c03_verified_by: "",
        c03_verification_reference: "",
        payroll_run_board_url: "javascript:alert(1)"
      ).call

      expect(result.success?).to be(false)
      expect(result.http_status).to eq(:unprocessable_entity)
      expect(result.errors.join(" ")).to include("timestamp", "verified_by", "verification reference", "https URL")
      expect(client.reload.payroll_checklist_retired?).to be(false)
    end

    it "refuses retirement when open cycles have unaccounted unfinished steps" do
      cycle = GenerateOperationCycleService.new(
        client: client,
        operation_template: payroll_template,
        assignment: payroll_assignment,
        period_start: Date.current.beginning_of_month,
        period_end: Date.current.beginning_of_month + 13.days,
        generation_mode: "manual",
        generated_by: admin
      ).call.cycle

      first_task = cycle.operation_tasks.ordered.first

      result = described_class.new(
        client: client,
        retired_by: admin,
        c03_verified_at: verified_at,
        c03_verified_by: "Dafne Shimizu",
        c03_verification_reference: "C03-HF-2026-12",
        step_dispositions: [
          { operation_task_id: first_task.id, disposition: "transferred_to_c03", owner: "", proof: "" }
        ]
      ).call

      expect(result.success?).to be(false)
      expect(result.code).to eq("open_payroll_steps_unaccounted")
      expect(result.unaccounted_steps.size).to eq(6)
      expect(client.reload.payroll_checklist_retired?).to be(false)
      expect(payroll_assignment.reload.assignment_status).to eq("active")
      expect(cycle.reload.status).to eq("active")
    end

    it "retires client after accounting for open steps, pauses payroll assignments, and leaves non-payroll assignments active" do
      cycle = GenerateOperationCycleService.new(
        client: client,
        operation_template: payroll_template,
        assignment: payroll_assignment,
        period_start: Date.current.beginning_of_month,
        period_end: Date.current.beginning_of_month + 13.days,
        generation_mode: "manual",
        generated_by: admin
      ).call.cycle

      tasks = cycle.operation_tasks.ordered.to_a
      tasks[0].update!(status: "done", completed_at: 1.day.ago, completed_by: admin, notes: "Hours received")

      dispositions = tasks[1..].map.with_index do |task, idx|
        if idx == 0
          {
            operation_task_id: task.id,
            disposition: "completed_in_tax",
            owner: "Kami",
            proof: "Run #42 calculated in Tax"
          }
        else
          {
            operation_task_id: task.id,
            disposition: "transferred_to_c03",
            owner: "Dafne Shimizu",
            proof: "C-03 Run Board #42",
            note: "Tracked on Payroll Run Board"
          }
        end
      end

      expect {
        @result = described_class.new(
          client: client,
          retired_by: admin,
          c03_verified_at: verified_at,
          c03_verified_by: "Dafne Shimizu",
          c03_verification_reference: "C03-HF-2026-12",
          payroll_company_id: "42",
          step_dispositions: dispositions,
          notes: "Verified live on C-03",
          idempotency_key: "retire-hf-001"
        ).call
      }.to change(ClientPayrollChecklistRetirement, :count).by(1)
       .and change(AuditLog, :count).by(1)

      expect(@result.success?).to be(true)
      expect(@result.http_status).to eq(:created)
      expect(@result.idempotent_replay?).to be(false)

      expect(client.reload.payroll_checklist_retired?).to be(true)
      expect(payroll_assignment.reload.assignment_status).to eq("paused")
      expect(payroll_assignment.auto_generate).to be(false)
      expect(bookkeeping_assignment.reload.assignment_status).to eq("active")
      expect(bookkeeping_assignment.auto_generate).to be(true)

      # Cycle had transferred steps -> closed as cancelled, completed steps preserved
      expect(cycle.reload.status).to eq("cancelled")
      expect(tasks[0].reload.status).to eq("done")
      expect(tasks[1].reload.status).to eq("done")
      expect(tasks[2].reload.status).to eq("not_started")

      summary = @result.retirement.as_summary_json
      expect(summary[:open_cycles_accounted_count]).to eq(1)
      expect(summary[:completed_at_handoff_steps_count]).to eq(1)
      expect(summary[:transferred_steps_count]).to eq(4)
    end

    it "handles future starts_on on payroll assignment cleanly without date-range error" do
      payroll_assignment.update!(starts_on: Date.current + 30.days)

      result = described_class.new(
        client: client,
        retired_by: admin,
        c03_verified_at: verified_at,
        c03_verified_by: "Dafne Shimizu",
        c03_verification_reference: "C03-FUTURE-START"
      ).call

      expect(result.success?).to be(true)
      expect(payroll_assignment.reload.assignment_status).to eq("paused")
      expect(payroll_assignment.auto_generate).to be(false)
    end

    it "returns one deterministic outcome on repeated retirement requests" do
      first = described_class.new(
        client: client,
        retired_by: admin,
        c03_verified_at: verified_at,
        c03_verified_by: "Dafne Shimizu",
        c03_verification_reference: "C03-IDEMP-1",
        idempotency_key: "key-abc"
      ).call
      expect(first.success?).to be(true)
      expect(first.http_status).to eq(:created)

      # Exact replay with same idempotency key & payload -> 200 idempotent replay, zero extra audit logs
      expect {
        @replay = described_class.new(
          client: client,
          retired_by: admin,
          c03_verified_at: verified_at,
          c03_verified_by: "Dafne Shimizu",
          c03_verification_reference: "C03-IDEMP-1",
          idempotency_key: "key-abc"
        ).call
      }.not_to change(AuditLog, :count)

      expect(@replay.success?).to be(true)
      expect(@replay.idempotent_replay?).to be(true)
      expect(@replay.http_status).to eq(:ok)
      expect(@replay.retirement.id).to eq(first.retirement.id)

      # Same idempotency key with altered payload -> 409 Conflict
      mismatch = described_class.new(
        client: client,
        retired_by: admin,
        c03_verified_at: verified_at,
        c03_verified_by: "Dafne Shimizu",
        c03_verification_reference: "C03-DIFFERENT",
        idempotency_key: "key-abc"
      ).call
      expect(mismatch.success?).to be(false)
      expect(mismatch.conflict?).to be(true)
      expect(mismatch.http_status).to eq(:conflict)
      expect(mismatch.code).to eq("payroll_checklist_already_retired")

      # No idempotency key -> 409 Conflict
      duplicate = described_class.new(
        client: client,
        retired_by: admin,
        c03_verified_at: verified_at,
        c03_verified_by: "Dafne Shimizu",
        c03_verification_reference: "C03-IDEMP-1"
      ).call
      expect(duplicate.success?).to be(false)
      expect(duplicate.http_status).to eq(:conflict)

      # Record is immutable once recorded
      expect(first.retirement.update(notes: "mutated")).to be(false)
      expect(first.retirement.destroy).to be(false)
    end

    it "rejects invalid disposition values on unfinished steps" do
      cycle = GenerateOperationCycleService.new(
        client: client,
        operation_template: payroll_template,
        assignment: payroll_assignment,
        period_start: Date.current.beginning_of_month,
        period_end: Date.current.beginning_of_month + 13.days,
        generation_mode: "manual",
        generated_by: admin
      ).call.cycle
      tasks = cycle.operation_tasks.ordered.to_a
      tasks[1..].each { |t| t.update!(status: "done", completed_at: 1.day.ago, completed_by: admin) }

      result = described_class.new(
        client: client,
        retired_by: admin,
        c03_verified_at: verified_at,
        c03_verified_by: "Dafne Shimizu",
        c03_verification_reference: "C03-INVALID-DISP",
        step_dispositions: [
          {
            operation_task_id: tasks[0].id,
            disposition: "skip_without_handoff",
            owner: "Kami",
            proof: "REF-1"
          }
        ]
      ).call

      expect(result.success?).to be(false)
      expect(result.code).to eq("open_payroll_steps_unaccounted")
      expect(result.unaccounted_steps.first[:reason]).to include("disposition must be one of")
      expect(client.reload.payroll_checklist_retired?).to be(false)
    end

    it "rejects duplicate dispositions for the same task" do
      cycle = GenerateOperationCycleService.new(
        client: client,
        operation_template: payroll_template,
        assignment: payroll_assignment,
        period_start: Date.current.beginning_of_month,
        period_end: Date.current.beginning_of_month + 13.days,
        generation_mode: "manual",
        generated_by: admin
      ).call.cycle
      tasks = cycle.operation_tasks.ordered.to_a
      tasks[1..].each { |t| t.update!(status: "done", completed_at: 1.day.ago, completed_by: admin) }

      result = described_class.new(
        client: client,
        retired_by: admin,
        c03_verified_at: verified_at,
        c03_verified_by: "Dafne Shimizu",
        c03_verification_reference: "C03-DUP-DISP",
        step_dispositions: [
          { operation_task_id: tasks[0].id, disposition: "transferred_to_c03", owner: "Kami", proof: "REF-1" },
          { operation_task_id: tasks[0].id, disposition: "completed_in_tax", owner: "Kami", proof: "REF-2" }
        ]
      ).call

      expect(result.success?).to be(false)
      expect(result.code).to eq("open_payroll_steps_unaccounted")
      expect(result.errors.join(" ")).to include("Duplicate step disposition")
      expect(client.reload.payroll_checklist_retired?).to be(false)
    end

    it "rejects dispositions referencing unknown or already-done task ids" do
      cycle = GenerateOperationCycleService.new(
        client: client,
        operation_template: payroll_template,
        assignment: payroll_assignment,
        period_start: Date.current.beginning_of_month,
        period_end: Date.current.beginning_of_month + 13.days,
        generation_mode: "manual",
        generated_by: admin
      ).call.cycle
      tasks = cycle.operation_tasks.ordered.to_a
      done_task = tasks.first
      done_task.update!(status: "done", completed_at: 1.day.ago, completed_by: admin)
      tasks[1..].each { |t| t.update!(status: "done", completed_at: 1.day.ago, completed_by: admin) }

      already_done_result = described_class.new(
        client: client,
        retired_by: admin,
        c03_verified_at: verified_at,
        c03_verified_by: "Dafne Shimizu",
        c03_verification_reference: "C03-ALREADY-DONE",
        step_dispositions: [
          { operation_task_id: done_task.id, disposition: "transferred_to_c03", owner: "Kami", proof: "REF-DONE" }
        ]
      ).call

      expect(already_done_result.success?).to be(false)
      expect(already_done_result.code).to eq("open_payroll_steps_unaccounted")
      expect(already_done_result.errors.join(" ")).to include("unknown or already completed task ##{done_task.id}")

      unknown_result = described_class.new(
        client: client,
        retired_by: admin,
        c03_verified_at: verified_at,
        c03_verified_by: "Dafne Shimizu",
        c03_verification_reference: "C03-UNKNOWN-ID",
        step_dispositions: [
          { operation_task_id: 999_999, disposition: "transferred_to_c03", owner: "Kami", proof: "REF-404" }
        ]
      ).call

      expect(unknown_result.success?).to be(false)
      expect(unknown_result.code).to eq("open_payroll_steps_unaccounted")
      expect(unknown_result.errors.join(" ")).to include("unknown or already completed task #999999")
      expect(client.reload.payroll_checklist_retired?).to be(false)
    end

    it "returns 409 conflict on idempotency key replay with mismatched request fingerprint" do
      first = described_class.new(
        client: client,
        retired_by: admin,
        c03_verified_at: verified_at,
        c03_verified_by: "Dafne Shimizu",
        c03_verification_reference: "C03-FP-1",
        notes: "Original handoff note",
        idempotency_key: "key-fp-mismatch"
      ).call
      expect(first.success?).to be(true)

      mismatched = described_class.new(
        client: client,
        retired_by: admin,
        c03_verified_at: verified_at,
        c03_verified_by: "Dafne Shimizu",
        c03_verification_reference: "C03-FP-1",
        notes: "Tampered handoff note",
        idempotency_key: "key-fp-mismatch"
      ).call

      expect(mismatched.success?).to be(false)
      expect(mismatched.conflict?).to be(true)
      expect(mismatched.http_status).to eq(:conflict)
      expect(mismatched.code).to eq("payroll_checklist_already_retired")
      expect(mismatched.retirement.id).to eq(first.retirement.id)
    end
  end
end
