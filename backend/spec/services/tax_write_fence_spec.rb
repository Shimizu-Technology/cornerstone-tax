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
    %w[drain locked invalid_stage].each do |stage_value|
      it "skips recurring and notification jobs when stage=#{stage_value}" do
        ENV[described_class::ENV_KEY] = stage_value

        expect(AutoGenerateOperationCyclesService).not_to receive(:new)
        result = AutoGenerateOperationCyclesJob.perform_now
        expect(result.generated_count).to eq(0)
        expect(result.skipped_count).to eq(0)
        expect(result.errors).to eq([])

        expect(NotificationService).not_to receive(:notify_document_uploaded)
        expect(DocumentUploadNotificationJob.perform_now(1, 1)).to be_nil

        expect(NotificationService).not_to receive(:notify_status_change)
        expect(StatusNotificationJob.perform_now(1, 1)).to be_nil
      end

      it "skips recurring services directly when stage=#{stage_value}" do
        ENV[described_class::ENV_KEY] = stage_value

        expect(GenerateOperationCycleService).not_to receive(:new)
        service_result = AutoGenerateOperationCyclesService.new.call
        expect(service_result.generated_count).to eq(0)
        expect(service_result.skipped_count).to eq(0)
        expect(service_result.errors).to eq([])

        expect(EnsurePayrollChecklistPeriodsService.new(assignments: ClientOperationAssignment.none, period_starts: [ Date.current ], generated_by: nil).call).to be_nil
      end
    end
  end
end
