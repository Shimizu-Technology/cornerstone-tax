# frozen_string_literal: true

module Api
  module V1
    class ClientOperationAssignmentsController < BaseController
      include PayrollChecklistRetirable

      before_action :authenticate_user!
      before_action :require_admin!
      before_action :set_client, only: [ :index, :create ]
      before_action :set_assignment, only: [ :update ]

      # GET /api/v1/clients/:client_id/operation_assignments
      def index
        retired = @client.payroll_checklist_retired?
        assignments = @client.client_operation_assignments.includes(:operation_template).order(created_at: :desc)
        render json: { assignments: assignments.map { |assignment| serialize_assignment(assignment, client_retired: retired) } }
      end

      # POST /api/v1/clients/:client_id/operation_assignments
      def create
        attrs = assignment_params.merge(created_by: current_user)
        template = OperationTemplate.find_by(id: attrs[:operation_template_id])
        if template&.name == PayrollChecklistTemplateService::DEFAULT_TEMPLATE_NAME
          attrs[:auto_generate] = true if attrs[:auto_generate].nil?
          attrs[:cadence_type] = "biweekly"
          attrs[:cadence_interval] = 2
          attrs[:cadence_anchor] ||= attrs[:starts_on] || Date.current
        end

        if template&.payroll?
          outcome = with_payroll_write_fence(@client) do
            assignment = @client.client_operation_assignments.new(attrs)
            assignment.save ? { ok: true, assignment: assignment } : { ok: false, error: assignment.errors.full_messages.join(", ") }
          end
          return if performed?
        else
          assignment = @client.client_operation_assignments.new(attrs)
          outcome = assignment.save ? { ok: true, assignment: assignment } : { ok: false, error: assignment.errors.full_messages.join(", ") }
        end

        if outcome[:ok]
          render json: { assignment: serialize_assignment(outcome[:assignment]) }, status: :created
        else
          render json: { error: outcome[:error] }, status: :unprocessable_entity
        end
      end

      # PATCH /api/v1/client_operation_assignments/:id
      def update
        attrs = assignment_params
        requested_template = attrs[:operation_template_id].present? ? OperationTemplate.find_by(id: attrs[:operation_template_id]) : nil

        if @assignment.payroll? || requested_template&.payroll?
          outcome = with_payroll_write_fence(@assignment.client) do
            @assignment.update(attrs) ? { ok: true } : { ok: false, error: @assignment.errors.full_messages.join(", ") }
          end
          return if performed?
        else
          outcome = @assignment.update(attrs) ? { ok: true } : { ok: false, error: @assignment.errors.full_messages.join(", ") }
        end

        if outcome[:ok]
          render json: { assignment: serialize_assignment(@assignment.reload) }
        else
          render json: { error: outcome[:error] }, status: :unprocessable_entity
        end
      end

      private

      def set_client
        @client = Client.find(params[:client_id])
      end

      def set_assignment
        # Admin-only controller (require_admin!), so admin can access any assignment
        # Join through client to ensure assignment belongs to a valid client
        @assignment = ClientOperationAssignment
          .joins(:client)
          .includes(:client, :operation_template)
          .find(params[:id])
      end

      def assignment_params
        params.require(:assignment).permit(
          :operation_template_id,
          :auto_generate,
          :assignment_status,
          :starts_on,
          :ends_on,
          excluded_template_task_ids: []
        )
      end

      def serialize_assignment(assignment, client_retired: nil)
        is_retired = client_retired.nil? ? assignment.payroll_retired? : (assignment.payroll? && client_retired)
        {
          id: assignment.id,
          client_id: assignment.client_id,
          operation_template_id: assignment.operation_template_id,
          operation_template_name: assignment.operation_template&.name,
          operation_template_category: assignment.operation_template&.category,
          payroll_retired: is_retired,
          auto_generate: assignment.auto_generate,
          assignment_status: assignment.assignment_status,
          starts_on: assignment.starts_on,
          ends_on: assignment.ends_on,
          excluded_template_task_ids: assignment.excluded_template_task_ids || [],
          created_by_id: assignment.created_by_id,
          created_at: assignment.created_at.iso8601,
          updated_at: assignment.updated_at.iso8601
        }
      end
    end
  end
end
