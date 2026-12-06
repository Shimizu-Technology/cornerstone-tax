# frozen_string_literal: true

module Api
  module V1
    module Payroll
      # GET /api/v1/payroll/work_choices
      # Service-to-service feed of the client, category and task choices for
      # Cornerstone Payroll; see docs/PAYROLL_WORK_CHOICES_FEED.md. Signed and
      # authenticated exactly like the work hours feed (same secret, headers
      # and signature scheme over this path). Read-only.
      class WorkChoicesController < WorkHoursController
        def show
          render json: ::Payroll::WorkChoicesBuilder.new.call
        end
      end
    end
  end
end
