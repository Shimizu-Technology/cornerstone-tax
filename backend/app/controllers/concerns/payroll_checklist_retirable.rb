# frozen_string_literal: true

module PayrollChecklistRetirable
  extend ActiveSupport::Concern

  private

  def with_payroll_write_fence(client)
    outcome = nil

    ActiveRecord::Base.transaction do
      client.lock!
      retirement = ClientPayrollChecklistRetirement.includes(:retired_by).find_by(client_id: client.id)
      if retirement
        outcome = { retired: true, retirement: retirement }
      else
        outcome = { retired: false, result: yield }
      end
    end

    if outcome[:retired]
      render_payroll_checklist_retired!(outcome[:retirement])
      return nil
    end

    outcome[:result]
  end

  def render_payroll_checklist_retired!(retirement = nil, client: nil)
    record = retirement || (client && ClientPayrollChecklistRetirement.includes(:retired_by).find_by(client_id: client.id))
    render json: {
      error: ClientPayrollChecklistRetirement::RETIRED_ERROR_MESSAGE,
      code: "payroll_checklist_retired",
      payroll_run_board_url: record&.resolved_payroll_run_board_url,
      payroll_run_board_label: ClientPayrollChecklistRetirement::PAYROLL_RUN_BOARD_DESTINATION_LABEL,
      retired_at: record&.retired_at&.iso8601,
      retirement: record&.as_summary_json
    }, status: :conflict
  end
end
