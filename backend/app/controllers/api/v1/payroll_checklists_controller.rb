# frozen_string_literal: true

module Api
  module V1
    class PayrollChecklistsController < BaseController
      MAX_BOARD_PERIODS = 52
      MAX_RETIRED_HISTORY_PERIODS = 12

      before_action :authenticate_user!
      before_action :require_staff!

      # GET /api/v1/payroll_checklists/board?start=YYYY-MM-DD&end=YYYY-MM-DD
      def board
        start_date = parse_date(params[:start]) || Date.current.beginning_of_month
        end_date = parse_date(params[:end]) || Date.current.end_of_month
        if end_date < start_date
          return render json: { error: "end must be on or after start" }, status: :unprocessable_entity
        end

        periods = build_periods(start_date, end_date)
        serialized_periods = periods.map do |period|
          {
            start: period[:start].iso8601,
            end: period[:end].iso8601,
            label: period_label(period[:start], period[:end])
          }
        end

        retired_clients = build_retired_clients_payload

        assignments = ClientOperationAssignment
          .includes(:operation_template)
          .joins(:operation_template)
          .where(assignment_status: "active")
          .where(operation_templates: { category: "payroll", is_active: true })
          .where(
            "NOT EXISTS (" \
            "SELECT 1 FROM client_payroll_checklist_retirements cpcr " \
            "WHERE cpcr.client_id = client_operation_assignments.client_id" \
            ")"
          )
          .order(created_at: :desc)
          .group_by(&:client_id)
          .transform_values { |list| list.first }
        client_ids = assignments.keys
        payroll_template_ids = assignments.values.map(&:operation_template_id).uniq

        if client_ids.empty?
          return render json: {
            periods: serialized_periods,
            rows: [],
            payroll_checklist_retirement_enabled: ClientPayrollChecklistRetirement.feature_enabled?,
            retired_clients: retired_clients,
            handoff_summary: handoff_summary(pending_count: 0, retired_count: retired_clients.size)
          }
        end

        cycles = OperationCycle
          .includes(:operation_tasks)
          .where(client_id: client_ids, operation_template_id: payroll_template_ids, period_start: periods.first[:start]..periods.last[:start])
        cycles_by_key = cycles.index_by { |cycle| [ cycle.client_id, cycle.operation_template_id, cycle.period_start, cycle.period_end ] }
        cycle_counts = cycles.each_with_object({}) do |cycle, memo|
          tasks = cycle.operation_tasks.to_a
          memo[cycle.id] = {
            done_count: tasks.count { |task| task.status == "done" },
            total_count: tasks.size
          }
        end

        clients = Client.where(id: client_ids).order(:last_name, :first_name)
        template_tasks_by_template_id = OperationTemplateTask
          .where(operation_template_id: payroll_template_ids, is_active: true)
          .group_by(&:operation_template_id)

        rows = clients.map do |client|
          assignment = assignments[client.id]
          preferred_template_id = assignment.operation_template_id
          template_task_ids = (template_tasks_by_template_id[preferred_template_id] || []).map(&:id)
          excluded = Array(assignment.excluded_template_task_ids).map(&:to_i)
          expected_total = (template_task_ids - excluded).size
          expected_total = PayrollChecklistTemplateService::DEFAULT_STEPS.size if expected_total.zero?

          cells = periods.map do |period|
            cycle = cycles_by_key[[ client.id, preferred_template_id, period[:start], period[:end] ]]
            done_count = cycle ? cycle_counts.dig(cycle.id, :done_count) : 0
            total_count = cycle ? cycle_counts.dig(cycle.id, :total_count) : expected_total

            {
              period_start: period[:start].iso8601,
              period_end: period[:end].iso8601,
              checklist_period_id: cycle&.id,
              done_count: done_count,
              total_count: total_count,
              status: cycle ? checklist_period_status(cycle.status) : "open"
            }
          end

          {
            client_id: client.id,
            client_name: client.full_name,
            cells: cells
          }
        end

        render json: {
          periods: serialized_periods,
          rows: rows,
          payroll_checklist_retirement_enabled: ClientPayrollChecklistRetirement.feature_enabled?,
          retired_clients: retired_clients,
          handoff_summary: handoff_summary(pending_count: rows.size, retired_count: retired_clients.size)
        }
      end

      private

      def build_retired_clients_payload
        retirements = ClientPayrollChecklistRetirement
          .includes(:retired_by, :client)
          .order(retired_at: :desc)
          .to_a
        return [] if retirements.empty?

        retired_client_ids = retirements.map(&:client_id)
        historical_cycles = OperationCycle
          .includes(:operation_tasks, :operation_template)
          .joins(:operation_template)
          .where(client_id: retired_client_ids, operation_templates: { category: "payroll" })
          .recent_first
          .to_a
        cycles_by_client_id = historical_cycles.group_by(&:client_id)

        retirements.map do |retirement|
          client = retirement.client
          client_cycles = cycles_by_client_id[client.id] || []

          {
            client_id: client.id,
            client_name: client.full_name,
            retirement: retirement.as_summary_json,
            historical_periods_count: client_cycles.size,
            historical_periods: client_cycles.first(MAX_RETIRED_HISTORY_PERIODS).map do |cycle|
              tasks = cycle.operation_tasks.to_a
              {
                checklist_period_id: cycle.id,
                cycle_label: cycle.cycle_label,
                period_start: cycle.period_start.iso8601,
                period_end: cycle.period_end.iso8601,
                label: period_label(cycle.period_start, cycle.period_end),
                done_count: tasks.count { |task| task.status == "done" },
                total_count: tasks.size,
                status: cycle.status == "cancelled" ? "transferred" : checklist_period_status(cycle.status)
              }
            end
          }
        end
      end

      def handoff_summary(pending_count:, retired_count:)
        {
          pending_count: pending_count,
          retired_count: retired_count,
          payroll_run_board_url: ClientPayrollChecklistRetirement.default_payroll_run_board_url,
          payroll_run_board_label: ClientPayrollChecklistRetirement::PAYROLL_RUN_BOARD_DESTINATION_LABEL
        }
      end

      def parse_date(value)
        return nil if value.blank?

        Date.parse(value)
      rescue Date::Error
        nil
      end

      def build_periods(start_date, end_date)
        periods = []
        cursor = start_date

        while cursor <= end_date && periods.length < MAX_BOARD_PERIODS
          periods << { start: cursor, end: cursor + 13.days }
          cursor += 14.days
        end

        periods
      end

      def period_label(start_date, end_date)
        "#{start_date.strftime('%b %-d')}–#{end_date.strftime('%b %-d')}"
      end

      def checklist_period_status(cycle_status)
        cycle_status == "completed" ? "completed" : "open"
      end
    end
  end
end
