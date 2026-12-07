# frozen_string_literal: true

module Api
  module V1
    class PayrollChecklistRetirementsController < BaseController
      before_action :set_no_store_cache_headers, only: [ :show, :create ]
      before_action :require_feature_enabled!
      before_action :authenticate_user!
      before_action :require_staff!
      before_action :require_admin!, only: [ :create ]
      before_action :set_client

      # GET /api/v1/clients/:client_id/payroll_checklist_retirement
      def show
        render json: PayrollChecklistRetirementService.preflight(@client)
      end

      # POST /api/v1/clients/:client_id/payroll_checklist_retirement
      def create
        result = PayrollChecklistRetirementService.new(
          client: @client,
          retired_by: current_user,
          c03_verified_at: retirement_params[:c03_verified_at],
          c03_verified_by: retirement_params[:c03_verified_by],
          c03_verification_reference: retirement_params[:c03_verification_reference],
          step_dispositions: retirement_params[:step_dispositions] || [],
          payroll_company_id: retirement_params[:payroll_company_id],
          payroll_run_board_url: retirement_params[:payroll_run_board_url],
          notes: retirement_params[:notes],
          idempotency_key: retirement_params[:idempotency_key].presence || request.headers["Idempotency-Key"]
        ).call

        if result.success?
          render json: {
            retirement: result.retirement.as_summary_json,
            idempotent_replay: result.idempotent_replay?
          }, status: result.http_status
        elsif result.conflict?
          render json: {
            error: result.errors.join(", "),
            code: result.code,
            retirement: result.retirement&.as_summary_json
          }, status: :conflict
        else
          render json: {
            error: result.errors.join(", "),
            code: result.code,
            unaccounted_steps: result.unaccounted_steps
          }, status: :unprocessable_entity
        end
      end

      private

      # Default-off (PAYROLL_CHECKLIST_RETIREMENT_ENABLED): behaves like the route does not exist.
      def require_feature_enabled!
        return if ClientPayrollChecklistRetirement.feature_enabled?

        response.headers["Cache-Control"] = "no-store"
        render json: { error: "Payroll checklist retirement is disabled.", code: "feature_disabled" }, status: :not_found
      end

      def set_no_store_cache_headers
        response.headers["Cache-Control"] = "no-store"
      end

      def set_client
        @client = Client.find(params[:client_id])
      end

      def retirement_params
        raw = params[:retirement].is_a?(ActionController::Parameters) ? params[:retirement] : params
        raw.permit(
          :c03_verified_at,
          :c03_verified_by,
          :c03_verification_reference,
          :payroll_company_id,
          :payroll_run_board_url,
          :notes,
          :idempotency_key,
          step_dispositions: [ :operation_task_id, :disposition, :owner, :proof, :note ]
        )
      end
    end
  end
end
