# frozen_string_literal: true

module Api
  module V1
    module Payroll
      # GET /api/v1/payroll/staff_time_history[?start_date=YYYY-MM-DD&end_date=YYYY-MM-DD]
      # Staff Time History v1 for Cornerstone Payroll's Tax time history page;
      # see docs/PAYROLL_STAFF_TIME_HISTORY_EXPORT.md. Signed and authenticated
      # exactly like the work hours feed (same secret, headers and signature
      # scheme over this path). Read-only: no export snapshot, no entry
      # protection, no write of any kind.
      class StaffTimeHistoriesController < WorkHoursController
        prepend_before_action :set_no_store_cache_headers

        def show
          payload = ::Payroll::StaffTimeHistoryExporter.new(start_date: params[:start_date], end_date: params[:end_date]).call
          # The same bytes the rake task writes (see Payroll::CanonicalJson).
          render body: JSON.generate(payload), content_type: "application/json"
        rescue ::Payroll::StaffTimeHistoryExporter::InvalidRange => e
          render json: { error: e.message }, status: :bad_request
        rescue ::Payroll::CanonicalJson::Error => e
          # Tax holds a value the export can't carry faithfully; say which.
          render json: { error: e.message }, status: :unprocessable_entity
        end

        private

        # Staff time, emails and correction reasons: never cached. Runs before
        # inherited auth/query filters so rejection responses also carry no-store.
        def set_no_store_cache_headers
          response.headers["Cache-Control"] = "no-store"
        end
      end
    end
  end
end
