# frozen_string_literal: true

module Api
  module V1
    # GET /api/v1/timekeeping_handoff_status
    # Tells the practice time screens whether the viewer (and, for admins, any
    # worker) has moved live time to Payroll, and where the replacements are.
    # Disabled response when PAYROLL_TIME_HANDOFF_ENABLED is off.
    class TimekeepingHandoffStatusesController < BaseController
      before_action :authenticate_user!
      before_action :require_staff!

      def show
        response.headers["Cache-Control"] = "no-store"
        render json: PayrollTimeHandoff.status_for(current_user)
      end
    end
  end
end
