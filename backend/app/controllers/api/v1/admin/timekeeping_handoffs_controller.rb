# frozen_string_literal: true

module Api
  module V1
    module Admin
      # Admins record, change or revert the date a staff member's live time
      # moves to Cornerstone Payroll. Default-off (PAYROLL_TIME_HANDOFF_ENABLED):
      # every action answers 404 until it is switched on. Nothing here edits or
      # deletes time entries or anything linked to them.
      class TimekeepingHandoffsController < BaseController
        before_action :set_no_store_cache_headers
        before_action :require_feature_enabled!
        before_action :authenticate_user!
        before_action :require_admin!
        before_action :set_target_user, only: [ :create, :update, :destroy ]

        # GET /api/v1/admin/timekeeping_handoffs
        def index
          handoffs = UserTimekeepingHandoff.includes(:user, :moved_by_user).order(:moved_on, :id)
          render json: { timekeeping_handoffs: handoffs.map(&:as_summary_json) }
        end

        # POST /api/v1/admin/timekeeping_handoffs  { user_id, moved_on, note }
        # Records the handoff, or replaces the existing one for that person.
        def create
          save_handoff(UserTimekeepingHandoff.find_or_initialize_by(user_id: @target_user.id), status: :created)
        end

        # PUT /api/v1/admin/timekeeping_handoffs/:user_id  { moved_on, note }
        def update
          handoff = UserTimekeepingHandoff.find_by(user_id: @target_user.id)
          return render json: { error: "No Payroll time handoff is recorded for this person" }, status: :not_found unless handoff

          save_handoff(handoff, status: :ok)
        end

        # DELETE /api/v1/admin/timekeeping_handoffs/:user_id
        def destroy
          handoff = UserTimekeepingHandoff.includes(:user).find_by(user_id: @target_user.id)
          return render json: { error: "No Payroll time handoff is recorded for this person" }, status: :not_found unless handoff

          UserTimekeepingHandoff.transaction do
            summary = handoff.as_summary_json
            handoff.destroy!
            AuditLog.log(
              auditable: handoff, action: "deleted", user: current_user,
              changes_made: { "moved_on" => { from: summary[:moved_on], to: nil } },
              metadata: "Reverted Payroll time handoff for #{@target_user.full_name} (was #{summary[:moved_on]})"
            )
          end
          head :no_content
        end

        private

        def save_handoff(handoff, status:)
          moved_on = parse_moved_on
          return render json: { error: "moved_on must be a valid date (YYYY-MM-DD)" }, status: :unprocessable_entity unless moved_on

          previous_moved_on = handoff.moved_on&.iso8601
          new_record = handoff.new_record?
          handoff.moved_on = moved_on
          handoff.note = params[:note] if params.key?(:note)
          handoff.moved_by_user = current_user

          saved = UserTimekeepingHandoff.transaction do
            @target_user.lock!(User::ROW_MUTEX)
            next false unless handoff.save

            AuditLog.log(
              auditable: handoff, action: new_record ? "created" : "updated", user: current_user,
              changes_made: { "moved_on" => { from: previous_moved_on, to: moved_on.iso8601 } },
              metadata: "#{new_record ? 'Recorded' : 'Changed'} Payroll time handoff for #{@target_user.full_name}: from #{moved_on.iso8601}"
            )
            true
          end

          if saved
            render json: { timekeeping_handoff: handoff.reload.as_summary_json }, status: status
          else
            render json: { error: handoff.errors.full_messages.to_sentence }, status: :unprocessable_entity
          end
        end

        def parse_moved_on
          raw = params[:moved_on].to_s.strip
          return nil unless raw.match?(/\A\d{4}-\d{2}-\d{2}\z/)

          Date.iso8601(raw)
        rescue Date::Error
          nil
        end

        def set_target_user
          @target_user = User.staff.find(params[:user_id])
        end

        # Default-off: behaves like the route does not exist.
        def require_feature_enabled!
          return if UserTimekeepingHandoff.feature_enabled?

          render json: { error: "Payroll time handoff is disabled.", code: "feature_disabled" }, status: :not_found
        end

        def set_no_store_cache_headers
          response.headers["Cache-Control"] = "no-store"
        end
      end
    end
  end
end
