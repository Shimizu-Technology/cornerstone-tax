# frozen_string_literal: true

module Api
  module V1
    # GET /api/v1/payroll_notice_destination
    # Tells Notice Response whether to point staff at Payroll Agency Notices.
    class PayrollNoticeDestinationsController < BaseController
      before_action :authenticate_user!
      before_action :require_staff!

      def show
        response.headers["Cache-Control"] = "no-store"
        render json: PayrollNoticeDestination.current
      end
    end
  end
end
