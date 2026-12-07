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
          save_handoff(status: :created, require_existing: false)
        end

        # PUT /api/v1/admin/timekeeping_handoffs/:user_id  { moved_on, note }
        def update
          save_handoff(status: :ok, require_existing: true)
        end

        # DELETE /api/v1/admin/timekeeping_handoffs/:user_id
        def destroy
          deleted = UserTimekeepingHandoff.transaction do
            # Lock the person first so the lookup and delete see one state.
            @target_user.lock!(User::ROW_MUTEX)
            handoff = UserTimekeepingHandoff.find_by(user_id: @target_user.id)
            next false unless handoff

            summary = handoff.as_summary_json
            handoff.destroy!
            AuditLog.log(
              auditable: handoff, action: "deleted", user: current_user,
              changes_made: { "moved_on" => { from: summary[:moved_on], to: nil } },
              metadata: "Reverted Payroll time handoff for #{@target_user.full_name} (was #{summary[:moved_on]})"
            )
            true
          end
          return render json: { error: "No Payroll time handoff is recorded for this person" }, status: :not_found unless deleted

          head :no_content
        end

        private

        NOT_RECORDED_ERROR = "No Payroll time handoff is recorded for this person"

        def save_handoff(status:, require_existing:)
          moved_on = parse_moved_on
          return render json: { error: "moved_on must be a valid date (YYYY-MM-DD)" }, status: :unprocessable_entity unless moved_on

          handoff = nil
          outcome = UserTimekeepingHandoff.transaction do
            # Lock the person first, then read the current handoff under the
            # lock so previous values and new_record are never stale.
            @target_user.lock!(User::ROW_MUTEX)
            handoff = UserTimekeepingHandoff.find_by(user_id: @target_user.id)
            next :not_found if handoff.nil? && require_existing

            handoff ||= UserTimekeepingHandoff.new(user_id: @target_user.id)
            previous_moved_on = handoff.moved_on&.iso8601
            previous_note = handoff.note
            new_record = handoff.new_record?
            handoff.moved_on = moved_on
            handoff.note = params[:note] if params.key?(:note)
            handoff.moved_by_user = current_user
            next :invalid unless handoff.save

            changes = { "moved_on" => { from: previous_moved_on, to: moved_on.iso8601 } }
            changes["note"] = { from: previous_note, to: handoff.note } if previous_note != handoff.note
            AuditLog.log(
              auditable: handoff, action: new_record ? "created" : "updated", user: current_user,
              changes_made: changes,
              metadata: "#{new_record ? 'Recorded' : 'Changed'} Payroll time handoff for #{@target_user.full_name}: from #{moved_on.iso8601}"
            )
            :saved
          end

          case outcome
          when :saved
            render json: { timekeeping_handoff: handoff.reload.as_summary_json }, status: status
          when :not_found
            render json: { error: NOT_RECORDED_ERROR }, status: :not_found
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
