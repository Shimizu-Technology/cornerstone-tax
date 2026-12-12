# frozen_string_literal: true

require "rails_helper"

RSpec.describe TaxWriteFence do
  around do |example|
    original = ENV[described_class::ENV_KEY]
    example.run
  ensure
    original.nil? ? ENV.delete(described_class::ENV_KEY) : ENV[described_class::ENV_KEY] = original
  end

  describe ".stage" do
    it "defaults to :off when unset, blank, or explicitly off" do
      ENV.delete(described_class::ENV_KEY)
      expect(described_class.stage).to eq(:off)
      expect(described_class.active?).to be(false)
      expect(described_class.jobs_blocked?).to be(false)

      ENV[described_class::ENV_KEY] = "   "
      expect(described_class.stage).to eq(:off)

      ENV[described_class::ENV_KEY] = "OFF"
      expect(described_class.stage).to eq(:off)
    end

    it "recognizes drain and locked case-insensitively" do
      ENV[described_class::ENV_KEY] = " Drain "
      expect(described_class.stage).to eq(:drain)
      expect(described_class.drain?).to be(true)
      expect(described_class.locked?).to be(false)
      expect(described_class.jobs_blocked?).to be(true)

      ENV[described_class::ENV_KEY] = "LOCKED"
      expect(described_class.stage).to eq(:locked)
      expect(described_class.locked?).to be(true)
      expect(described_class.drain?).to be(false)
      expect(described_class.jobs_blocked?).to be(true)
    end

    it "fails closed to :locked on unrecognized values" do
      ENV[described_class::ENV_KEY] = "draining"
      expect(described_class.stage).to eq(:locked)
      expect(described_class.locked?).to be(true)
      expect(described_class.response_payload[:stage]).to eq("locked")
    end
  end

  describe "job and recurring service guards" do
    let!(:workflow_stage) do
      WorkflowStage.find_or_create_by!(slug: "intake_received") do |row|
        row.name = "Intake Received"
        row.position = 1
        row.is_active = true
      end
    end

    let!(:client_record) do
      Client.create!(
        first_name: "Fence",
        last_name: "Fixture",
        email: "fence.fixture@example.test"
      )
    end

    let!(:tax_return) do
      TaxReturn.create!(
        client: client_record,
        tax_year: 2025,
        return_type: "individual",
        workflow_stage: workflow_stage
      )
    end

    let!(:document_record) do
      Document.create!(
        tax_return: tax_return,
        filename: "fence_sample.pdf",
        s3_key: "tax_returns/#{tax_return.id}/fence_sample.pdf",
        content_type: "application/pdf",
        file_size: 1024,
        document_type: "w2",
        upload_source: "client"
      )
    end

    let!(:template) do
      OperationTemplate.create!(
        name: "Fence Monthly Bookkeeping",
        category: "bookkeeping",
        is_active: true,
        auto_generate: true,
        recurrence_type: "monthly",
        recurrence_interval: 1
      )
    end

    let!(:template_task) do
      OperationTemplateTask.create!(
        operation_template: template,
        title: "Reconcile bank",
        position: 1,
        is_active: true
      )
    end

    let!(:assignment) do
      ClientOperationAssignment.create!(
        client: client_record,
        operation_template: template,
        assignment_status: "active",
        auto_generate: true,
        starts_on: Date.new(2026, 1, 1)
      )
    end

    let(:run_date) { Date.new(2026, 3, 15) }

    let!(:staff_user) do
      User.create!(
        clerk_id: "user_fence_clock_staff_1",
        email: "fence.clock.staff@example.test",
        first_name: "Fence",
        last_name: "Worker",
        role: "employee",
        employment_status: "active"
      )
    end

    let!(:time_category) do
      TimeCategory.create!(
        name: "Fence Tax Work",
        is_active: true
      )
    end

    let!(:stale_time_entry) do
      TimeEntry.create!(
        user: staff_user,
        time_category: time_category,
        work_date: Date.new(2026, 3, 14),
        start_time: 14.hours.ago,
        clock_in_at: 14.hours.ago,
        end_time: nil,
        hours: 0,
        status: "on_break",
        entry_method: "clock",
        approval_status: "approved"
      )
    end

    let!(:stale_break) do
      TimeEntryBreak.create!(
        time_entry: stale_time_entry,
        start_time: 13.hours.ago,
        end_time: nil
      )
    end

    let(:sample_export_report) do
      {
        start_date: "2026-03-01",
        end_date: "2026-03-14",
        employees: [],
        filters: {},
        summary: {
          pending_count: 0,
          denied_count: 0,
          pending_overtime_count: 0,
          denied_overtime_count: 0,
          open_clock_count: 0
        },
        ready: true
      }
    end

    it "runs notification jobs, recurring services, stale-clock flagging, and report export capture when stage=off (positive control)" do
      ENV[described_class::ENV_KEY] = "off"

      expect(NotificationService).to receive(:notify_document_uploaded).with(
        document: document_record,
        tax_return: tax_return,
        uploaded_by_client: true
      )
      DocumentUploadNotificationJob.perform_now(document_record.id, tax_return.id)

      expect(NotificationService).to receive(:notify_status_change).with(
        tax_return: tax_return,
        new_stage: workflow_stage
      )
      StatusNotificationJob.perform_now(tax_return.id, workflow_stage.id)

      expect {
        result = AutoGenerateOperationCyclesJob.perform_now(run_date: run_date)
        expect(result.generated_count).to eq(1)
      }.to change(OperationCycle, :count).by(1)

      expect {
        EnsurePayrollChecklistPeriodsService.new(
          assignments: ClientOperationAssignment.where(id: assignment.id),
          period_starts: [ Date.new(2026, 4, 1) ],
          generated_by: nil
        ).call
      }.to change(OperationCycle, :count).by(1)

      expect {
        flagged = TimeClockService.flag_stale_entries(threshold_hours: 12)
        expect(flagged).to eq(1)
      }.to change(AuditLog, :count).by(1)
      expect(stale_time_entry.reload.status).to eq("completed")
      expect(stale_time_entry.end_time).to be_present
      expect(stale_break.reload.end_time).to be_present

      expect {
        ReportExport.capture!(export_type: "payroll_time_summary", report: sample_export_report)
      }.to change(ReportExport, :count).by(1)
    end

    %w[drain locked invalid_stage].each do |stage_value|
      it "skips notification jobs with real records when stage=#{stage_value}" do
        ENV[described_class::ENV_KEY] = stage_value

        expect(NotificationService).not_to receive(:notify_document_uploaded)
        expect(DocumentUploadNotificationJob.perform_now(document_record.id, tax_return.id)).to be_nil

        expect(NotificationService).not_to receive(:notify_status_change)
        expect(StatusNotificationJob.perform_now(tax_return.id, workflow_stage.id)).to be_nil
      end

      it "skips recurring jobs, services, stale-clock flagging, and blocks ReportExport.capture! when stage=#{stage_value}" do
        ENV[described_class::ENV_KEY] = stage_value

        expect(GenerateOperationCycleService).not_to receive(:new)
        expect {
          job_result = AutoGenerateOperationCyclesJob.perform_now(run_date: run_date)
          expect(job_result.generated_count).to eq(0)
          expect(job_result.skipped_count).to eq(0)
          expect(job_result.errors).to eq([])

          service_result = AutoGenerateOperationCyclesService.new(run_date: run_date).call
          expect(service_result.generated_count).to eq(0)

          EnsurePayrollChecklistPeriodsService.new(
            assignments: ClientOperationAssignment.where(id: assignment.id),
            period_starts: [ Date.new(2026, 4, 1) ],
            generated_by: nil
          ).call
        }.not_to change(OperationCycle, :count)

        expect {
          expect(TimeClockService.flag_stale_entries(threshold_hours: 12)).to eq(0)
        }.not_to change(AuditLog, :count)
        expect(stale_time_entry.reload.status).to eq("on_break")
        expect(stale_time_entry.end_time).to be_nil
        expect(stale_break.reload.end_time).to be_nil

        expect {
          expect {
            ReportExport.capture!(export_type: "payroll_time_summary", report: sample_export_report)
          }.to raise_error(TaxWriteFence::BlockedError)
        }.not_to change(ReportExport, :count)
      end
    end
  end
end
