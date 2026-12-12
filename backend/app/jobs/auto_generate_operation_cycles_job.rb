# frozen_string_literal: true

class AutoGenerateOperationCyclesJob < ApplicationJob
  queue_as :default

  def perform(run_date: Date.current, generated_by_id: nil)
    if TaxWriteFence.jobs_blocked?
      Rails.logger.info("[TaxWriteFence] tax_write_fence_job_skipped job=#{self.class.name} stage=#{TaxWriteFence.stage}")
      return AutoGenerateOperationCyclesService::Result.new(generated_count: 0, skipped_count: 0, errors: [])
    end

    generated_by = User.find_by(id: generated_by_id) if generated_by_id.present?
    result = AutoGenerateOperationCyclesService.new(
      run_date: run_date,
      generated_by: generated_by
    ).call

    Rails.logger.info(
      "AutoGenerateOperationCyclesJob completed: generated=#{result.generated_count}, " \
      "skipped=#{result.skipped_count}, errors=#{result.errors.count}"
    )

    result
  end
end
