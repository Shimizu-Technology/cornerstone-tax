# frozen_string_literal: true

module Api
  module V1
    class TimeEntriesController < BaseController
      PENDING_APPROVAL_SORTS = %w[work_date created_at employee hours approval_type category client service].freeze
      PENDING_APPROVAL_DIRECTIONS = %w[asc desc].freeze
      PENDING_APPROVAL_TYPES = %w[time_entry overtime both].freeze
      UNASSIGNED_ISSUES = %w[client any].freeze
      # Most entries one "Approve unscheduled-only entries" confirm takes.
      UNSCHEDULED_BATCH_LIMIT = 500
      WORK_LINE_PARAMS = %i[client_id description service_type_id service_task_id period_type period_start hours minutes duration exact_hours].freeze
      WORK_LINE_INCLUDES = [ :client, :service_type, :service_task, { time_entry: :time_category } ].freeze

      before_action :authenticate_user!
      before_action :require_staff!
      before_action :set_time_entry, only: [ :show, :update, :destroy, :approve, :deny, :approve_overtime, :deny_overtime, :mark_completed ]
      before_action :require_time_entry_owner_or_admin!, only: [ :update, :destroy ]
      before_action :require_admin!, only: [ :approve, :deny, :approve_overtime, :deny_overtime, :bulk_approve,
                                             :unscheduled_only_approvals, :approve_unscheduled_only, :stuck_clock_entries, :mark_completed ]

      # GET /api/v1/time_entries
      def index
        @time_entries = current_user.admin? ? TimeEntry.all : TimeEntry.for_user(current_user)
        @time_entries = @time_entries.includes(:user, :client, :tax_return, :time_category, :schedule, :approved_by,
                                               :overtime_approved_by, :time_entry_breaks, :service_type, :service_task,
                                               :linked_operation_tasks, work_lines: WORK_LINE_INCLUDES)

        if params[:user_id].present? && current_user.admin?
          @time_entries = @time_entries.where(user_id: params[:user_id])
        end

        if params[:date].present?
          @time_entries = @time_entries.for_date(Date.parse(params[:date]))
        elsif params[:week].present?
          week_start = Date.parse(params[:week])
          week_end = week_start + 6.days
          @time_entries = @time_entries.where(work_date: week_start..week_end)
        elsif params[:start_date].present? && params[:end_date].present?
          @time_entries = @time_entries.where(work_date: Date.parse(params[:start_date])..Date.parse(params[:end_date]))
        end

        @time_entries = @time_entries.where(time_category_id: params[:time_category_id]) if params[:time_category_id].present?
        @time_entries = @time_entries.with_work_line_value(:client_id, params[:client_id]) if params[:client_id].present?
        @time_entries = @time_entries.with_work_line_value(:service_type_id, params[:service_type_id]) if params[:service_type_id].present?
        @time_entries = @time_entries.with_work_line_value(:service_task_id, params[:service_task_id]) if params[:service_task_id].present?
        @time_entries = @time_entries.where(entry_method: params[:entry_method]) if params[:entry_method].present?

        period_filter = work_period_filter_params
        return if performed?
        @time_entries = @time_entries.for_work_period(period_filter[:period_type], period_filter[:period_start]) if period_filter

        if params[:approval_status].present?
          @time_entries = @time_entries.where(approval_status: approval_status_value(params[:approval_status]))
        end

        if params[:overtime_status].present?
          @time_entries = @time_entries.where(overtime_status: params[:overtime_status])
        end

        if params[:exclude_approval_statuses].present?
          statuses = Array(params[:exclude_approval_statuses])
          @time_entries = @time_entries.where("approval_status IS NULL OR approval_status NOT IN (?)", statuses)
        end

        @time_entries = @time_entries.order(work_date: :desc, created_at: :desc)

        summary = calculate_summary(@time_entries)

        page = (params[:page] || 1).to_i
        per_page = (params[:per_page] || 50).to_i.clamp(1, 500)
        total_count = summary[:entry_count]
        @time_entries = @time_entries.offset((page - 1) * per_page).limit(per_page)

        render json: {
          time_entries: @time_entries.map { |entry| serialize_time_entry(entry) },
          pagination: {
            current_page: page,
            per_page: per_page,
            total_count: total_count,
            total_pages: (total_count.to_f / per_page).ceil,
            truncated: total_count > page * per_page
          },
          summary: summary
        }
      end

      # GET /api/v1/time_entries/:id
      def show
        unless current_user.admin? || @time_entry.user_id == current_user.id
          return render json: { error: "Time entry not found" }, status: :not_found
        end

        render json: { time_entry: serialize_time_entry(@time_entry) }
      end

      # POST /api/v1/time_entries
      def create
        if period_locked_for_date?(time_entry_params[:work_date])
          return render json: { error: "This time period is locked and cannot be modified" }, status: :forbidden
        end

        entry_owner = resolve_entry_owner
        return unless entry_owner
        return if render_moved_to_payroll_for(entry_owner, time_entry_params[:work_date])

        @time_entry = entry_owner.time_entries.build(time_entry_params.except(:user_id, :breaks, :work_lines))
        @time_entry.entry_method = "manual"
        @time_entry.work_lines_input = submitted_work_lines
        @time_entry.enforce_work_requirement = true

        if current_user.admin?
          @time_entry.admin_override = true if entry_owner.id != current_user.id
          @time_entry.approval_status = "approved"
        else
          @time_entry.approval_status = "pending"
        end

        existing_day_log = nil
        saved = TimeEntry.transaction do
          # One day log per person per day unless another is asked for
          # deliberately. The owner's row lock serializes concurrent creates.
          if @time_entry.duration_only? && !additional_day_log?
            entry_owner.lock!(User::ROW_MUTEX)
            existing_day_log = entry_owner.time_entries.where(work_date: @time_entry.work_date, entry_method: "manual",
                                                              start_time: nil, end_time: nil)
                                          .where("approval_status IS NULL OR approval_status <> 'denied'").order(:id).first
            raise ActiveRecord::Rollback if existing_day_log
          end
          @time_entry.save
        end

        if existing_day_log
          render_version_conflict(eager_reload(existing_day_log),
                                  message: "A day log already exists for this day. Edit it, or save these lines as a separate day log.")
        elsif saved
          AuditLog.log(
            auditable: @time_entry,
            action: "created",
            user: current_user,
            metadata: "#{@time_entry.hours}h on #{@time_entry.work_date} (manual, #{@time_entry.approval_status})"
          )

          render json: { time_entry: serialize_time_entry(@time_entry) }, status: :created
        else
          render json: { error: @time_entry.errors.full_messages.join(", ") }, status: :unprocessable_entity
        end
      end

      # PATCH /api/v1/time_entries/:id
      def update
        target_work_date = time_entry_params[:work_date].presence || @time_entry.work_date
        if period_locked_for_date?(target_work_date) || period_locked_for_date?(@time_entry.work_date)
          return render json: { error: "This time period is locked and cannot be modified" }, status: :forbidden
        end

        unless @time_entry.editable_by?(current_user)
          message = @time_entry.locked? ? "This time entry is locked and cannot be edited" : "You can only edit your own time entries"
          return render json: { error: message }, status: :forbidden
        end

        # Corrections to time from before the move stay allowed; moving an
        # entry onto, or editing one on, a moved day is refused.
        return if render_moved_to_payroll_for(@time_entry.user, target_work_date, @time_entry.work_date,
                                              message: UserTimekeepingHandoff::EDIT_MOVED_MESSAGE)

        return unless require_correction_reason_for_exported_entry!

        old_values = {
          hours: @time_entry.hours.to_f,
          work_date: @time_entry.work_date.iso8601,
          description: @time_entry.description,
          time_category_id: @time_entry.time_category_id,
          client_id: @time_entry.client_id,
          service_type_id: @time_entry.service_type_id,
          service_task_id: @time_entry.service_task_id,
          period_type: @time_entry.period_type,
          period_start: @time_entry.period_start&.iso8601,
          overtime_status: @time_entry.overtime_status,
          start_time: @time_entry.formatted_start_time,
          end_time: @time_entry.formatted_end_time,
          work_lines: work_lines_audit_value(@time_entry)
        }

        update_params = time_entry_params.except(:user_id, :breaks, :work_lines).to_h.symbolize_keys
        @time_entry.work_lines_input = submitted_work_lines
        @time_entry.enforce_work_requirement = true
        old_break_signature = break_signature(@time_entry)
        raw_clock_params = raw_time_entry_params.slice(:work_date, :start_time, :end_time)
        normalize_clock_entry_time_update(@time_entry, update_params, raw_clock_params)
        return if performed?

        break_update = build_break_update(@time_entry, update_params)
        return if performed?
        update_params[:break_minutes] = break_update[:total_minutes] if break_update

        saved = false
        break_replace_error = nil
        version_conflict = false
        @time_entry.transaction do
          # Serialize edits of one entry (see TimeEntry#lock_for_work_lines!).
          @time_entry.lock_for_work_lines!
          # Optimistic check on the locked row: the client edited the
          # version it sent; anything newer means someone else saved first.
          if expected_version && @time_entry.work_version != expected_version
            version_conflict = true
            raise ActiveRecord::Rollback
          end
          saved = @time_entry.update(update_params)
          if saved && break_update
            break_replace_error = replace_break_records(@time_entry, break_update[:breaks])
            raise ActiveRecord::Rollback if break_replace_error
          end
          raise ActiveRecord::Rollback unless saved

          # Decided after the lock, on the saved row. Staff edits that change
          # attendance (date, times, hours, breaks) go back to an admin; old_values
          # were read before the lock, so an entry a clock-out completed meanwhile
          # also counts as changed and goes to review. Edits to work lines only (client, what was
          # done, category, task, period) keep the approval as it is, as long
          # as the hours stay the same.
          if !current_user.admin? && @time_entry.status == "completed" &&
             attendance_changed?(old_values, old_break_signature)
            @time_entry.update!(
              approval_status: "pending",
              approved_by_id: nil,
              approved_at: nil,
              approval_note: append_review_note(@time_entry.approval_note)
            )
          end

          if @time_entry.status == "completed" &&
             (old_values[:hours] != @time_entry.hours.to_f || old_values[:work_date] != @time_entry.work_date.iso8601)
            new_overtime = TimeClockService.check_overtime_status(@time_entry.user, @time_entry, include_entry_hours: false)
            overtime_attrs = { overtime_status: new_overtime }

            if !current_user.admin? || old_values[:overtime_status].in?([ "approved", "denied" ])
              overtime_attrs[:overtime_approved_by_id] = nil
              overtime_attrs[:overtime_approved_at] = nil
              overtime_attrs[:overtime_note] = nil
            end

            @time_entry.update!(overtime_attrs)
          end

          new_values = {
            hours: @time_entry.hours.to_f,
            work_date: @time_entry.work_date.iso8601,
            description: @time_entry.description,
            time_category_id: @time_entry.time_category_id,
            client_id: @time_entry.client_id,
            service_type_id: @time_entry.service_type_id,
            service_task_id: @time_entry.service_task_id,
            period_type: @time_entry.period_type,
            period_start: @time_entry.period_start&.iso8601,
            overtime_status: @time_entry.overtime_status,
            start_time: @time_entry.formatted_start_time,
            end_time: @time_entry.formatted_end_time,
            work_lines: work_lines_audit_value(@time_entry.reload)
          }

          changes = old_values.each_with_object({}) do |(key, old_val), hash|
            new_val = new_values[key]
            hash[key] = { from: old_val, to: new_val } if old_val != new_val
          end

          AuditLog.log(
            auditable: @time_entry,
            action: "updated",
            user: current_user,
            changes_made: changes.presence,
            metadata: audit_metadata_with_correction("#{@time_entry.hours}h on #{@time_entry.work_date}")
          )

          invalidate_payroll_exports!
        end

        if version_conflict
          render_version_conflict(eager_reload(@time_entry))
        elsif break_replace_error
          render json: { error: break_replace_error }, status: :unprocessable_entity
        elsif saved
          render json: { time_entry: serialize_time_entry(eager_reload(@time_entry)) }
        else
          render json: { error: @time_entry.errors.full_messages.join(", ") }, status: :unprocessable_entity
        end
      end

      # DELETE /api/v1/time_entries/:id
      def destroy
        if period_locked_for_date?(@time_entry.work_date)
          return render json: { error: "This time period is locked and cannot be modified" }, status: :forbidden
        end

        unless @time_entry.deletable_by?(current_user)
          message = @time_entry.locked? ? "This time entry is locked and cannot be deleted" : "You can only delete your own time entries"
          return render json: { error: message }, status: :forbidden
        end

        return unless require_correction_reason_for_exported_entry!

        entry_info = "#{@time_entry.hours}h on #{@time_entry.work_date}"
        entry_id = @time_entry.id

        TimeEntry.transaction do
          @time_entry.lock_for_work_lines!
          @time_entry.destroy!

          AuditLog.create!(
            auditable_type: "TimeEntry",
            auditable_id: entry_id,
            action: "deleted",
            user: current_user,
            metadata: audit_metadata_with_correction(entry_info)
          )

          invalidate_payroll_exports!
        end

        head :no_content
      end

      # ── Clock Actions ──

      # POST /api/v1/time_entries/clock_in
      def clock_in
        if current_user.admin? && params[:user_id].present?
          admin_override = current_user
          target_user = User.active_staff.find(params[:user_id])
        elsif current_user.admin? && params[:admin_override].present?
          admin_override = current_user
          target_user = current_user
        else
          admin_override = nil
          target_user = current_user
        end

        entry = TimeClockService.clock_in(user: target_user, admin_override_by: admin_override)
        render json: { time_entry: serialize_time_entry(eager_reload(entry)) }, status: :created
      rescue TimeClockService::MovedToPayrollError => e
        render_moved_to_payroll(e.moved_on, message: e.message)
      rescue TimeClockService::ClockError => e
        render json: { error: e.message }, status: :unprocessable_entity
      end

      # POST /api/v1/time_entries/clock_out
      def clock_out
        target_user = resolve_clock_target_user
        admin_override = (current_user.admin? && target_user.id != current_user.id) ? current_user : nil
        permitted = params.permit(:corrected_end_time, :description, :time_entry_id, *TimeClockService::CLOCK_OUT_WORK_FIELDS,
                                  work_lines: WORK_LINE_PARAMS)
        entry = TimeClockService.clock_out(
          user: target_user,
          admin_override_by: admin_override,
          corrected_end_time: permitted[:corrected_end_time],
          description: permitted[:description],
          work_details: permitted.slice(*TimeClockService::CLOCK_OUT_WORK_FIELDS).to_h.symbolize_keys,
          expected_entry_id: permitted[:time_entry_id],
          work_lines: params.key?(:work_lines) ? Array(permitted[:work_lines]).map(&:to_h) : nil
        )
        render json: { time_entry: serialize_time_entry(eager_reload(entry)) }
      rescue TimeClockService::ClockError => e
        render json: { error: e.message }, status: :unprocessable_entity
      end

      # POST /api/v1/time_entries/start_break
      def start_break
        target_user = resolve_clock_target_user
        admin_override = (current_user.admin? && target_user.id != current_user.id) ? current_user : nil
        entry = TimeClockService.start_break(user: target_user, admin_override_by: admin_override)
        render json: { time_entry: serialize_time_entry(eager_reload(entry)) }
      rescue TimeClockService::ClockError => e
        render json: { error: e.message }, status: :unprocessable_entity
      end

      # POST /api/v1/time_entries/end_break
      def end_break
        target_user = resolve_clock_target_user
        admin_override = (current_user.admin? && target_user.id != current_user.id) ? current_user : nil
        entry = TimeClockService.end_break(user: target_user, admin_override_by: admin_override)
        render json: { time_entry: serialize_time_entry(eager_reload(entry)) }
      rescue TimeClockService::ClockError => e
        render json: { error: e.message }, status: :unprocessable_entity
      end

      # GET /api/v1/time_entries/current_status
      def current_status
        status = TimeClockService.current_status(user: current_user)
        status[:is_admin] = current_user.admin?
        render json: status
      end

      # ── Approval Actions ──

      # GET /api/v1/time_entries/pending_approvals
      def pending_approvals
        return render json: { error: "Admin access required" }, status: :forbidden unless current_user.admin?

        filters = pending_approval_filter_params
        return if performed?

        filtered_entries = apply_pending_approval_filters(pending_approval_entries_scope, filters)
        sorted_entries = apply_pending_approval_sort(filtered_entries, filters[:sort], filters[:direction])

        page = [ (params[:page] || 1).to_i, 1 ].max
        per_page = (params[:per_page] || 250).to_i.clamp(1, 500)
        summary = pending_approvals_summary(filtered_entries)
        total_count = summary[:entry_count]
        entries = sorted_entries.offset((page - 1) * per_page).limit(per_page)

        render json: {
          pending_entries: entries.map { |entry| serialize_time_entry(entry) },
          count: total_count,
          pagination: {
            current_page: page,
            per_page: per_page,
            total_count: total_count,
            total_pages: (total_count.to_f / per_page).ceil,
            truncated: total_count > page * per_page
          },
          summary: summary,
          filters: serialize_pending_approval_filters(filters),
          sort: {
            field: filters[:sort],
            direction: filters[:direction]
          }
        }
      end

      # POST /api/v1/time_entries/:id/approve
      def approve
        entry = with_export_invalidation(@time_entry, approval_change_reason("Time entry approved")) do
          TimeClockService.approve_entry(entry: @time_entry, approved_by: current_user, note: params[:note])
        end
        render json: { time_entry: serialize_time_entry(eager_reload(entry)) }
      rescue TimeClockService::AuthorizationError => e
        render json: { error: e.message }, status: :forbidden
      rescue TimeClockService::ClockError => e
        render json: { error: e.message }, status: :unprocessable_entity
      end

      # POST /api/v1/time_entries/:id/deny
      def deny
        entry = with_export_invalidation(@time_entry, approval_change_reason("Time entry denied")) do
          TimeClockService.deny_entry(entry: @time_entry, denied_by: current_user, note: params[:note])
        end
        render json: { time_entry: serialize_time_entry(eager_reload(entry)) }
      rescue TimeClockService::AuthorizationError => e
        render json: { error: e.message }, status: :forbidden
      rescue TimeClockService::ClockError => e
        render json: { error: e.message }, status: :unprocessable_entity
      end

      # GET /api/v1/time_entries/stuck_clock_entries
      # Entries left clocked in with an end time (see TimeEntry.stuck_clocked_in).
      # They never count and the stale clock job leaves them alone, so admins
      # see them here with a "Mark completed" action.
      def stuck_clock_entries
        entries = time_entry_serializer_scope.merge(TimeEntry.stuck_clocked_in).order(:work_date, :id).limit(200)
        render json: { time_entries: entries.map { |entry| serialize_time_entry(entry) } }
      end

      # POST /api/v1/time_entries/:id/mark_completed [expected_version]
      def mark_completed
        # Fast path; the service checks again under the period-lock guard.
        if period_locked_for_date?(@time_entry.work_date)
          return render json: { error: "This time period is locked. Unlock it to mark the entry completed." }, status: :forbidden
        end
        return render json: { error: "This time entry is locked and cannot be edited" }, status: :forbidden if @time_entry.locked?

        expected = params[:expected_version].presence && Integer(params[:expected_version], exception: false)
        entry = TimeClockService.mark_stuck_entry_completed(entry: @time_entry, by: current_user, expected_version: expected)
        render json: { time_entry: serialize_time_entry(eager_reload(entry)) }
      rescue TimeClockService::AuthorizationError, TimeClockService::PeriodLockedError => e
        render json: { error: e.message }, status: :forbidden
      rescue TimeClockService::ClockError => e
        render json: { error: e.message }, status: :unprocessable_entity
      end

      # POST /api/v1/time_entries/:id/approve_overtime
      def approve_overtime
        entry = with_export_invalidation(@time_entry, approval_change_reason("Overtime approved")) do
          TimeClockService.approve_overtime(entry: @time_entry, approved_by: current_user, note: params[:note])
        end
        render json: { time_entry: serialize_time_entry(eager_reload(entry)) }
      rescue TimeClockService::AuthorizationError => e
        render json: { error: e.message }, status: :forbidden
      rescue TimeClockService::ClockError => e
        render json: { error: e.message }, status: :unprocessable_entity
      end

      # POST /api/v1/time_entries/:id/deny_overtime
      def deny_overtime
        entry = with_export_invalidation(@time_entry, approval_change_reason("Overtime denied")) do
          TimeClockService.deny_overtime(entry: @time_entry, denied_by: current_user, note: params[:note])
        end
        render json: { time_entry: serialize_time_entry(eager_reload(entry)) }
      rescue TimeClockService::AuthorizationError => e
        render json: { error: e.message }, status: :forbidden
      rescue TimeClockService::ClockError => e
        render json: { error: e.message }, status: :unprocessable_entity
      end

      # POST /api/v1/time_entries/bulk_approve
      def bulk_approve
        entry_ids = Array(params[:entry_ids]).filter_map do |value|
          integer_id = value.to_i
          integer_id if integer_id.positive?
        end.uniq

        if entry_ids.empty?
          return render json: { error: "Select at least one pending entry to approve" }, status: :unprocessable_entity
        end

        if entry_ids.length > 100
          return render json: { error: "Approve at most 100 entries at a time" }, status: :unprocessable_entity
        end

        note = params[:note].presence

        updated_entry_ids = []
        error_message = nil
        ActiveRecord::Base.transaction do
          # Multi-row locks are always taken in id order, so two bulk
          # approvals over overlapping entries cannot deadlock.
          lock_entry_owners!(entry_ids)
          entries_by_id = TimeEntry.where(id: entry_ids).order(:id).lock.index_by(&:id)
          missing_ids = entry_ids - entries_by_id.keys
          if missing_ids.any?
            error_message = "One or more selected entries could not be found"
            raise ActiveRecord::Rollback
          end

          overtime_context = build_bulk_overtime_context(entries_by_id.values)

          entry_ids.each do |entry_id|
            entry = entries_by_id.fetch(entry_id)
            unless entry.approval_status == "pending" || entry.overtime_status == "pending"
              error_message = "One or more selected entries are no longer pending approval"
              raise ActiveRecord::Rollback
            end

            if entry.approval_status == "pending"
              error_message = approve_bulk_time_entry(entry, note, overtime_context)
              raise ActiveRecord::Rollback if error_message
            end

            if entry.overtime_status == "pending"
              error_message = approve_bulk_overtime(entry, note)
              raise ActiveRecord::Rollback if error_message
            end

            invalidate_exports_for_entry!(entry, approval_change_reason("Time entry and/or overtime approved in bulk", note))

            updated_entry_ids << entry.id
          end
        end

        if error_message
          return render json: { error: error_message }, status: :unprocessable_entity
        end

        updated_entries = eager_load_time_entries(updated_entry_ids)

        render json: {
          time_entries: updated_entries.map { |entry| serialize_time_entry(entry) },
          count: updated_entries.length
        }
      rescue TimeClockService::AuthorizationError => e
        render json: { error: e.message }, status: :forbidden
      rescue TimeClockService::ClockError => e
        render json: { error: e.message }, status: :unprocessable_entity
      end

      # GET /api/v1/time_entries/unscheduled_only_approvals
      # Preview for "Approve unscheduled-only entries": pending entries whose
      # only reason is a clock-in without a schedule. Entries that still miss
      # required work details are counted separately and left in the queue.
      def unscheduled_only_approvals
        qualifying, needs_details = partition_unscheduled_only(
          TimeEntry.unscheduled_only_pending.includes(:user, work_lines: [ :client, :service_type ]).order(:work_date, :id).to_a
        )
        # One confirm takes at most UNSCHEDULED_BATCH_LIMIT entries, so the
        # preview is that batch (oldest first) and every figure describes it.
        ready = qualifying.first(UNSCHEDULED_BATCH_LIMIT)

        by_user = ready.group_by(&:user).map do |user, entries|
          { id: user.id, name: user.full_name, entry_count: entries.size, hours: entries.sum { |entry| entry.hours.to_f }.round(2) }
        end.sort_by { |row| row[:name].to_s }

        render json: {
          entry_ids: ready.map(&:id),
          # Send these back on confirm: an entry whose version changed since
          # the preview is skipped, never approved.
          entries: ready.map { |entry| { id: entry.id, version: entry.work_version } },
          count: ready.size,
          hours: ready.sum { |entry| entry.hours.to_f }.round(2),
          oldest_work_date: ready.first&.work_date&.iso8601,
          newest_work_date: ready.map(&:work_date).max&.iso8601,
          by_user: by_user,
          needs_work_details_count: needs_details.size,
          # All qualifying entries; more than count means run it again after.
          total_count: qualifying.size,
          batch_limit: UNSCHEDULED_BATCH_LIMIT
        }
      end

      # POST /api/v1/time_entries/approve_unscheduled_only
      #   { entries: [{ id:, version: }, ...] } from the preview
      # Approves the previewed entries that still qualify. Under the period
      # lock guard and row locks (id order) each entry is re-checked:
      #   - changed_count: its version moved since the preview (or it's gone);
      #   - ineligible_count: it no longer qualifies (a period was locked, a
      #     correction or overtime was added, work details are missing).
      # Skipped entries are never approved. Each approval writes an audit row.
      def approve_unscheduled_only
        previewed = unscheduled_preview_versions
        return if performed?

        approved_ids = []
        changed = 0
        ineligible = 0
        error_message = nil
        ActiveRecord::Base.transaction do
          # Same guard as locking a period (TimePeriodLock), taken before the
          # period check in unscheduled_only_pending below.
          TimePeriodLock.serialize_with_approvals!
          lock_entry_owners!(previewed.keys)
          locked = TimeEntry.where(id: previewed.keys).order(:id).lock.to_a
          unchanged = locked.select { |entry| entry.work_version == previewed[entry.id] }
          changed = previewed.size - unchanged.size
          qualifying_ids = TimeEntry.unscheduled_only_pending.where(id: unchanged.map(&:id)).pluck(:id).to_set
          ready, = partition_unscheduled_only(unchanged.select { |entry| qualifying_ids.include?(entry.id) })
          ineligible = unchanged.size - ready.size
          overtime_context = build_bulk_overtime_context(ready)

          ready.each do |entry|
            error_message = approve_bulk_time_entry(entry, nil, overtime_context)
            raise ActiveRecord::Rollback if error_message

            AuditLog.log(auditable: entry, action: "updated", user: current_user,
                         changes_made: { "approval_status" => { from: "pending", to: "approved" } },
                         metadata: "Approved in bulk: unscheduled-only")
            invalidate_exports_for_entry!(entry, "Unscheduled-only entry approved in bulk")
            approved_ids << entry.id
          end
        end
        return render json: { error: error_message }, status: :unprocessable_entity if error_message

        render json: { approved_count: approved_ids.size, skipped_count: changed + ineligible, changed_count: changed,
                       ineligible_count: ineligible, approved_entry_ids: approved_ids }
      end

      # GET /api/v1/time_entries/unassigned
      # Admin clean-up list: completed, non-denied entries with at least one
      # work line that has no client (issue=client, the default) or that
      # misses anything the cutover rule asks for (issue=any).
      def unassigned
        return render json: { error: "Admin access required" }, status: :forbidden unless current_user.admin?

        start_date = parse_pending_date_param(:start_date)
        return if performed?
        end_date = parse_pending_date_param(:end_date)
        return if performed?
        user_id = positive_integer_filter_param(:user_id)
        return if performed?
        issue = allowed_filter_param(:issue, UNASSIGNED_ISSUES)
        return if performed?
        issue ||= "client"

        # Read the rule's settings once, so the list, its labels and the
        # summary can't disagree if an admin changes them mid-request.
        cutover = TimeEntryWorkRequirement.cutover_date
        task_required = TimeEntryWorkRequirement.task_required?
        lines = unassigned_lines_scope(issue, cutover: cutover, task_required: task_required)
        entries = TimeEntry.where(status: "completed")
                           .where("time_entries.approval_status IS NULL OR time_entries.approval_status <> 'denied'")
                           .where(id: lines.select(:time_entry_id))
        entries = entries.where("time_entries.work_date >= ?", start_date) if start_date
        entries = entries.where("time_entries.work_date <= ?", end_date) if end_date
        entries = entries.where(user_id: user_id) if user_id

        matching_lines = lines.where(time_entry_id: entries.select(:id))
        by_user = matching_lines.joins(time_entry: :user).group("users.id")
                                .pluck("users.id", Arel.sql("MIN(users.first_name)"), Arel.sql("MIN(users.last_name)"),
                                       Arel.sql("COUNT(DISTINCT time_entry_allocations.time_entry_id)"),
                                       Arel.sql("COALESCE(SUM(time_entry_allocations.hours), 0)"))
                                .map { |id, first, last, count, hours| { id: id, name: "#{first} #{last}".strip, entry_count: count.to_i, hours: hours.to_f.round(2) } }
                                .sort_by { |row| -row[:hours] }

        page = [ (params[:page] || 1).to_i, 1 ].max
        per_page = (params[:per_page] || 50).to_i.clamp(1, 200)
        total_count = entries.count
        page_entries = time_entry_serializer_scope.where(id: entries.select(:id))
                                                  .order(work_date: :desc, start_time: :desc, id: :desc)
                                                  .offset((page - 1) * per_page).limit(per_page)

        render json: {
          time_entries: page_entries.map do |entry|
            # A missing client is flagged on any date; category and task only
            # from the cutover, matching the list above.
            details_required = cutover.present? && entry.work_date >= cutover
            serialize_time_entry(entry).merge(
              line_issues: entry.work_lines.map do |line|
                { id: line.id, missing: TimeEntryWorkRequirement.missing_for_line(line, task_required: task_required, details_required: details_required) }
              end
            )
          end,
          summary: {
            entry_count: total_count,
            hours: matching_lines.sum(:hours).to_f.round(2),
            by_user: by_user,
            cutover_date: cutover&.iso8601,
            task_required: task_required
          },
          pagination: {
            current_page: page,
            per_page: per_page,
            total_count: total_count,
            total_pages: (total_count.to_f / per_page).ceil
          },
          filters: { start_date: start_date&.iso8601, end_date: end_date&.iso8601, user_id: user_id, issue: issue }.compact
        }
      end

      # GET /api/v1/time_entries/work_line_suggestions
      # Shortcuts for the work-line editor, from the person's own lines in the
      # last 90 days: recent clients (most recent first) and recent
      # descriptions per client. Admins may pass user_id.
      def work_line_suggestions
        owner_id = current_user.admin? && params[:user_id].present? ? params[:user_id].to_i : current_user.id
        rows = TimeEntryAllocation.joins(:time_entry)
                                  .where(time_entries: { user_id: owner_id, work_date: 90.days.ago.to_date.. })
                                  .order("time_entries.work_date DESC", "time_entry_allocations.id DESC")
                                  .limit(400)
                                  .pluck(:client_id, :description)

        recent_client_ids = rows.filter_map(&:first).uniq.first(8)
        clients_by_id = Client.active.where(id: recent_client_ids).index_by(&:id)
        descriptions = rows.each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |(client_id, description), memo|
          text = description.to_s.strip
          next if text.empty?

          list = memo[client_id.to_s]
          list << text unless list.include?(text) || list.size >= 6
        end

        render json: {
          recent_clients: recent_client_ids.filter_map { |id| clients_by_id[id] && WorkLineSerializer.client_payload(clients_by_id[id]) },
          descriptions_by_client: descriptions,
          work_details_required_from: TimeEntryWorkRequirement.cutover_date&.iso8601,
          work_task_required: TimeEntryWorkRequirement.task_required?
        }
      end

      # GET /api/v1/time_entries/whos_working
      def whos_working
        return render json: { error: "Admin access required" }, status: :forbidden unless current_user.admin?

        render json: { workers: WhosWorkingQuery.call }
      end

      private

      def unassigned_lines_scope(issue, cutover:, task_required:)
        lines = TimeEntryAllocation.all
        return lines.where(client_id: nil) if issue == "client"

        # A missing client counts on any date. A missing category (any
        # client) and the task rule apply only from the cutover, like the
        # rest of the cutover rule's server checks, so older lines without a
        # category don't flood the list. Comments are optional.
        conditions = "time_entry_allocations.client_id IS NULL"
        if cutover
          details_missing = "time_entry_allocations.service_type_id IS NULL"
          if task_required
            details_missing += " OR (time_entry_allocations.service_task_id IS NULL AND EXISTS (SELECT 1 FROM service_tasks WHERE " \
                               "service_tasks.service_type_id = time_entry_allocations.service_type_id AND service_tasks.is_active = TRUE))"
          end
          conditions += " OR (EXISTS (SELECT 1 FROM time_entries details_cutover WHERE details_cutover.id = time_entry_allocations.time_entry_id " \
                        "AND details_cutover.work_date >= #{connection_quote(cutover)}) AND (#{details_missing}))"
        end
        lines.where(conditions)
      end

      def connection_quote(value)
        ActiveRecord::Base.connection.quote(value)
      end

      def with_export_invalidation(entry, reason)
        TimeEntry.transaction do
          updated_entry = yield
          invalidate_exports_for_entry!(entry, reason)
          updated_entry
        end
      end

      def invalidate_exports_for_entry!(entry, reason)
        ReportExport.invalidate_for_entry!(
          entry_id: entry.id,
          changed_by: current_user,
          reason: reason
        )
      end

      def approval_change_reason(action, note = params[:note])
        note.present? ? "#{action}; note: #{note.to_s.strip}" : action
      end

      def require_correction_reason_for_exported_entry!
        return true if active_payroll_exports.empty?
        return true if correction_reason.present?

        render json: {
          error: "A correction reason is required because this entry was already exported to payroll.",
          code: "correction_reason_required",
          export_references: active_payroll_exports.map(&:public_id)
        }, status: :unprocessable_entity
        false
      end

      def active_payroll_exports
        @active_payroll_exports ||= ReportExport.active_for_entry(@time_entry.id).order(generated_at: :desc).to_a
      end

      def correction_reason
        @correction_reason ||= params[:correction_reason].to_s.strip.presence
      end

      def invalidate_payroll_exports!
        return if active_payroll_exports.empty?

        ReportExport.invalidate_for_entry!(
          entry_id: @time_entry.id,
          correction_reason: correction_reason,
          changed_by: current_user
        )
      end

      def audit_metadata_with_correction(base)
        correction_reason.present? ? "#{base}; correction reason: #{correction_reason}" : base
      end

      def eager_reload(entry)
        time_entry_serializer_scope.find(entry.id)
      end

      def eager_load_time_entries(entry_ids)
        entries_by_id = time_entry_serializer_scope.where(id: entry_ids).index_by(&:id)
        entry_ids.filter_map { |entry_id| entries_by_id[entry_id] }
      end

      def time_entry_serializer_scope
        TimeEntry.includes(:user, :client, :tax_return, :time_category, :schedule, :approved_by,
                          :overtime_approved_by, :time_entry_breaks, :service_type, :service_task,
                          :linked_operation_tasks, work_lines: WORK_LINE_INCLUDES)
      end

      # Work lines sent with a create/update, or nil when the request did not
      # include them (the entry's single line then follows the entry).
      # Optional optimistic-concurrency token (TimeEntry#work_version) the
      # client last saw; absent for clock-out and older clients.
      def expected_version
        raw = params[:expected_version]
        raw = params.dig(:time_entry, :expected_version) if raw.blank? && params[:time_entry].respond_to?(:key?)
        return nil if raw.blank?

        Integer(raw.to_s, 10)
      rescue ArgumentError
        nil
      end

      def additional_day_log?
        ActiveModel::Type::Boolean.new.cast(params[:additional_day_log] || params.dig(:time_entry, :additional_day_log))
      end

      def render_version_conflict(current_entry, message: "This entry was changed elsewhere after you started. Nothing was saved.")
        render json: { error: message, code: "version_conflict", time_entry: serialize_time_entry(current_entry) }, status: :conflict
      end

      def submitted_work_lines
        payload = params[:time_entry]
        return nil unless payload.respond_to?(:key?) && (payload.key?(:work_lines) || payload.key?("work_lines"))

        Array(params.require(:time_entry).permit(work_lines: WORK_LINE_PARAMS)[:work_lines]).map(&:to_h)
      end

      def break_signature(entry)
        entry.time_entry_breaks.reload.sort_by(&:start_time).map { |entry_break| [ entry_break.start_time.to_i, entry_break.end_time&.to_i ] }
      end

      def attendance_changed?(old_values, old_break_signature)
        old_values[:hours] != @time_entry.hours.to_f ||
          old_values[:work_date] != @time_entry.work_date.iso8601 ||
          old_values[:start_time] != @time_entry.formatted_start_time ||
          old_values[:end_time] != @time_entry.formatted_end_time ||
          old_break_signature != break_signature(@time_entry)
      end

      def work_lines_audit_value(entry)
        entry.work_lines.map do |line|
          [ line.client_id, line.service_type_id, line.service_task_id, line.period_type, line.period_start&.iso8601,
            line.hours.to_f, line.description ].join("|")
        end
      end

      # Approvals project overtime from each person's approved hours, so two
      # approvals for the same person must not read that total at the same
      # time. Lock the owners (id order) before any entry; every approval path
      # takes users before entries, so they can't deadlock.
      def lock_entry_owners!(entry_ids)
        user_ids = TimeEntry.where(id: entry_ids).distinct.pluck(:user_id).compact.sort
        User.where(id: user_ids).order(:id).lock(User::ROW_MUTEX).pluck(:id)
      end

      # { id => version } from the preview; renders 422 when it's missing or
      # malformed (a version is required so a stale preview can't approve).
      def unscheduled_preview_versions
        rows = params[:entries]
        rows = rows.to_unsafe_h.values if rows.respond_to?(:to_unsafe_h)
        rows = Array(rows)
        malformed = { json: { error: "Each entry needs its id and version from the preview. Refresh the preview." }, status: :unprocessable_entity }
        previewed = rows.each_with_object({}) do |row, memo|
          row = row.to_unsafe_h if row.respond_to?(:to_unsafe_h)
          # Only { id:, version: } objects; an array or scalar row is refused
          # here rather than failing in a conversion.
          return render(**malformed) unless row.is_a?(Hash)

          id = Integer(row["id"] || row[:id], exception: false)
          version = Integer(row["version"] || row[:version], exception: false)
          return render(**malformed) unless id&.positive? && version && version >= 0

          memo[id] = version
        end
        return render(json: { error: "Nothing to approve. Refresh the preview." }, status: :unprocessable_entity) if previewed.empty?
        if previewed.size > UNSCHEDULED_BATCH_LIMIT
          return render(json: { error: "Approve at most #{UNSCHEDULED_BATCH_LIMIT} entries at a time" }, status: :unprocessable_entity)
        end

        previewed
      end

      # [ready, needs_work_details]: entries that would fail the work-detail
      # rule at approval stay in the queue for a person to fix.
      def partition_unscheduled_only(entries)
        cutover = TimeEntryWorkRequirement.cutover_date
        entries.partition { |entry| TimeEntryWorkRequirement.errors_for(entry, cutover).empty? }
      end

      def approve_bulk_time_entry(entry, note, overtime_context)
        requirement_errors = TimeEntryWorkRequirement.errors_for(entry)
        return "Entry ##{entry.id} can't be approved yet: #{requirement_errors.to_sentence}" if requirement_errors.any?

        overtime_check_required = bulk_overtime_check_required?(entry)
        attrs = {
          approval_status: "approved",
          approved_by: current_user,
          approved_at: Time.current,
          approval_note: combine_approval_note(entry.approval_note, note)
        }

        attrs[:overtime_status] = projected_overtime_status(entry, overtime_context) if overtime_check_required

        unless entry.update(attrs)
          return bulk_approval_validation_error(entry)
        end

        add_entry_to_bulk_overtime_context(entry, overtime_context) if overtime_check_required
        nil
      end

      def approve_bulk_overtime(entry, note)
        unless entry.update(
          overtime_status: "approved",
          overtime_approved_by: current_user,
          overtime_approved_at: Time.current,
          overtime_note: note
        )
          return bulk_approval_validation_error(entry)
        end

        nil
      end

      def bulk_approval_validation_error(entry)
        entry.errors.full_messages.to_sentence.presence || "One or more selected entries could not be approved"
      end

      def build_bulk_overtime_context(entries)
        entries_requiring_check = entries.select { |entry| bulk_overtime_check_required?(entry) }
        daily_hours = Hash.new(0.0)
        weekly_hours = Hash.new(0.0)

        if entries_requiring_check.any?
          user_ids = entries_requiring_check.map(&:user_id).compact.uniq
          dates = entries_requiring_check.map(&:work_date).uniq
          week_start = dates.min.beginning_of_week(:sunday)
          week_end = dates.max.end_of_week(:sunday)

          TimeEntry.countable.where(user_id: user_ids, work_date: dates).group(:user_id, :work_date).sum(:hours).each do |(user_id, work_date), hours|
            daily_hours[[ user_id, work_date ]] = hours.to_f
          end

          TimeEntry.countable.where(user_id: user_ids, work_date: week_start..week_end).pluck(:user_id, :work_date, :hours).each do |user_id, work_date, hours|
            weekly_hours[[ user_id, work_date.beginning_of_week(:sunday) ]] += hours.to_f
          end
        end

        {
          daily_hours: daily_hours,
          weekly_hours: weekly_hours,
          daily_threshold: (Setting.get("overtime_daily_threshold_hours") || "8").to_f,
          weekly_threshold: (Setting.get("overtime_weekly_threshold_hours") || "40").to_f
        }
      end

      def bulk_overtime_check_required?(entry)
        entry.status == "completed" && entry.overtime_status.in?([ nil, "none" ])
      end

      def projected_overtime_status(entry, overtime_context)
        daily_hours = overtime_context[:daily_hours][[ entry.user_id, entry.work_date ]] + entry.hours.to_f
        weekly_hours = overtime_context[:weekly_hours][[ entry.user_id, entry.work_date.beginning_of_week(:sunday) ]] + entry.hours.to_f

        daily_overtime = overtime_context[:daily_threshold].positive? && daily_hours > overtime_context[:daily_threshold]
        weekly_overtime = overtime_context[:weekly_threshold].positive? && weekly_hours > overtime_context[:weekly_threshold]

        daily_overtime || weekly_overtime ? "pending" : "none"
      end

      def add_entry_to_bulk_overtime_context(entry, overtime_context)
        overtime_context[:daily_hours][[ entry.user_id, entry.work_date ]] += entry.hours.to_f
        overtime_context[:weekly_hours][[ entry.user_id, entry.work_date.beginning_of_week(:sunday) ]] += entry.hours.to_f
      end

      def combine_approval_note(existing_note, new_note)
        [ existing_note.presence, new_note.presence ]
          .compact
          .flat_map { |note_part| note_part.split(" | ").map(&:strip) }
          .reject(&:blank?)
          .uniq
          .join(" | ")
          .presence
      end

      def resolve_clock_target_user
        if current_user.admin? && params[:user_id].present?
          User.active_staff.find(params[:user_id])
        else
          current_user
        end
      end

      def set_time_entry
        @time_entry = time_entry_serializer_scope.find(params[:id])
      rescue ActiveRecord::RecordNotFound
        render json: { error: "Time entry not found" }, status: :not_found
      end

      def require_time_entry_owner_or_admin!
        return if current_user.admin? || @time_entry.user_id == current_user.id

        action = action_name == "destroy" ? "delete" : "edit"
        render json: { error: "You can only #{action} your own time entries" }, status: :forbidden
      end

      def time_entry_params
        permitted = params.require(:time_entry).permit(
          :work_date,
          :start_time,
          :end_time,
          :hours,
          :description,
          :time_category_id,
          :client_id,
          :tax_return_id,
          :break_minutes,
          :user_id,
          :service_type_id,
          :service_task_id,
          :period_type,
          :period_start,
          breaks: [ :id, :start_time, :end_time, :_destroy ],
          work_lines: WORK_LINE_PARAMS
        )
        normalize_manual_time(permitted, :start_time)
        normalize_manual_time(permitted, :end_time)
        permitted
      end

      def normalize_manual_time(params_hash, field)
        val = params_hash[field]
        return unless val.present? && val.is_a?(String) && val.match?(/\A\d{1,2}:\d{2}\z/)

        h, m = val.split(":").map(&:to_i)
        return unless h.between?(0, 23) && m.between?(0, 59)

        tz = ActiveSupport::TimeZone[TimeClockService::BUSINESS_TIMEZONE]
        params_hash[field] = tz.local(2000, 1, 1, h, m, 0)
      end

      def normalize_clock_entry_time_update(entry, params_hash, raw_params = {})
        return unless entry.clock_entry?

        target_work_date = raw_params[:work_date].presence || params_hash[:work_date].presence || entry.work_date
        # A form that resends the clock times it showed (HH:MM) must not
        # truncate the recorded seconds: an unchanged time is left as it is.
        drop_unchanged_clock_time(entry, params_hash, raw_params, :start_time, target_work_date)
        drop_unchanged_clock_time(entry, params_hash, raw_params, :end_time, target_work_date) unless entry.active?
        start_value = raw_params[:start_time].presence || params_hash[:start_time]
        corrected_start = time_on_work_date(start_value, Date.parse(target_work_date.to_s)) if start_value.present?

        if corrected_start
          if entry.active? && corrected_start > Time.current
            return render json: { error: "Clock-in time cannot be in the future for an active entry" }, status: :unprocessable_entity
          end

          unless replacing_breaks?
            first_break = entry.time_entry_breaks.order(:start_time).first
            if first_break && corrected_start >= first_break.start_time
              return render json: { error: "Clock-in time must be before the first break" }, status: :unprocessable_entity
            end
          end

          params_hash[:start_time] = corrected_start
          params_hash[:clock_in_at] = corrected_start
        end

        if entry.active?
          params_hash.delete(:end_time)
          params_hash.delete(:hours)
        else
          end_value = raw_params[:end_time].presence || params_hash[:end_time]
          return unless end_value.present?

          start_reference = corrected_start || entry.start_time
          corrected_end = time_on_work_date(end_value, Date.parse(target_work_date.to_s), after: start_reference)

          if corrected_end > Time.current
            return render json: { error: "Clock-out time cannot be in the future" }, status: :unprocessable_entity
          end

          params_hash[:end_time] = corrected_end
          params_hash[:clock_out_at] = corrected_end
        end
      rescue Date::Error, ArgumentError
        render json: { error: "Clock times are invalid" }, status: :unprocessable_entity
      end

      def drop_unchanged_clock_time(entry, params_hash, raw_params, field, target_work_date)
        value = raw_params[field].presence
        current = entry.public_send(field)
        return unless value.is_a?(String) && current.present? && target_work_date.to_s == entry.work_date.iso8601

        match = value.match(/\A(\d{1,2}):(\d{2})\z/)
        return unless match
        return unless format("%02d:%02d", match[1].to_i, match[2].to_i) == current.in_time_zone(TimeClockService::BUSINESS_TIMEZONE).strftime("%H:%M")

        raw_params.delete(field)
        params_hash.delete(field)
      end

      def raw_time_entry_params
        params.require(:time_entry).permit(:work_date, :start_time, :end_time).to_h.symbolize_keys
      end

      def replacing_breaks?
        payload = params[:time_entry]
        return false unless payload.respond_to?(:key?)

        payload.key?(:breaks) || payload.key?("breaks")
      end

      def build_break_update(entry, update_params)
        raw_breaks = params.require(:time_entry)[:breaks]
        return nil if raw_breaks.nil?

        raw_break_rows = Array(raw_breaks).filter { |raw_break| raw_break.respond_to?(:to_h) || raw_break.respond_to?(:to_unsafe_h) }
        return nil if raw_break_rows.empty? && !entry.time_entry_breaks.exists?

        if entry.active?
          render json: { error: "Break details can only be corrected after clock-out" }, status: :unprocessable_entity
          return nil
        end

        work_date = Date.parse((update_params[:work_date].presence || entry.work_date).to_s)
        start_boundary = time_on_work_date(update_params[:start_time].presence || entry.start_time, work_date)
        end_boundary = time_on_work_date(update_params[:end_time].presence || entry.end_time, work_date, after: start_boundary)

        normalized = raw_break_rows.filter_map do |raw_break|
          raw_break = raw_break.respond_to?(:to_unsafe_h) ? raw_break.to_unsafe_h : raw_break.to_h
          next if ActiveModel::Type::Boolean.new.cast(raw_break[:_destroy] || raw_break["_destroy"])

          start_value = raw_break[:start_time] || raw_break["start_time"]
          end_value = raw_break[:end_time] || raw_break["end_time"]
          next if start_value.blank? && end_value.blank?

          if start_value.blank? || end_value.blank?
            render json: { error: "Each break needs both a start and end time" }, status: :unprocessable_entity
            return nil
          end

          break_start = time_on_work_date(start_value, work_date, after: start_boundary - 1.second)
          break_end = time_on_work_date(end_value, work_date, after: break_start)

          if break_start < start_boundary || break_end > end_boundary
            render json: { error: "Breaks must fall within the entry start and end time" }, status: :unprocessable_entity
            return nil
          end

          { start_time: break_start, end_time: break_end, duration_minutes: ((break_end - break_start) / 60).round }
        end

        sorted = normalized.sort_by { |row| row[:start_time] }
        sorted.each_cons(2) do |left, right|
          if left[:end_time] > right[:start_time]
            render json: { error: "Breaks cannot overlap" }, status: :unprocessable_entity
            return nil
          end
        end

        { breaks: sorted, total_minutes: sorted.sum { |row| row[:duration_minutes].to_i } }
      rescue Date::Error, ArgumentError
        render json: { error: "Break times are invalid" }, status: :unprocessable_entity
        nil
      end

      def time_on_work_date(value, work_date, after: nil)
        if value.respond_to?(:in_time_zone) && !value.is_a?(String)
          local = value.in_time_zone(TimeClockService::BUSINESS_TIMEZONE)
          hour = local.hour
          minute = local.min
        else
          match = value.to_s.match(/\A(\d{1,2}):(\d{2})\z/)
          raise ArgumentError, "Invalid time" unless match

          hour = match[1].to_i
          minute = match[2].to_i
          raise ArgumentError, "Invalid time" unless hour.between?(0, 23) && minute.between?(0, 59)
        end

        tz = ActiveSupport::TimeZone[TimeClockService::BUSINESS_TIMEZONE]
        resolved = tz.local(work_date.year, work_date.month, work_date.day, hour, minute, 0)
        resolved += 1.day if after.present? && resolved <= after
        resolved
      end

      def replace_break_records(entry, break_rows)
        entry.time_entry_breaks.destroy_all
        break_rows.each do |row|
          entry_break = entry.time_entry_breaks.create(row)
          return entry_break.errors.full_messages.to_sentence unless entry_break.persisted?
        end
        nil
      end

      def resolve_entry_owner
        requested_user_id = time_entry_params[:user_id]
        return current_user if requested_user_id.blank?

        unless current_user.admin?
          render json: { error: "Only admins can create entries for other users" }, status: :forbidden
          return nil
        end

        user = User.active_staff.find_by(id: requested_user_id)
        unless user
          render json: { error: "Selected user is invalid" }, status: :unprocessable_entity
          return nil
        end

        user
      end

      # 409 for new Tax time on or after a worker's Payroll handoff date.
      # Only active while PAYROLL_TIME_HANDOFF_ENABLED is on and the worker has
      # a recorded handoff; returns true when it rendered the refusal.
      def render_moved_to_payroll_for(user, *dates, message: UserTimekeepingHandoff::MOVED_MESSAGE)
        handoff = UserTimekeepingHandoff.active_for(user)
        return false unless handoff

        blocked = dates.any? do |value|
          handoff.blocks_work_date?(Date.parse(value.to_s)) if value.present?
        rescue Date::Error
          false
        end
        return false unless blocked

        render_moved_to_payroll(handoff.moved_on, message: message)
        true
      end

      def render_moved_to_payroll(moved_on, message:)
        render json: {
          error: message,
          code: UserTimekeepingHandoff::MOVED_CODE,
          moved_on: moved_on.iso8601,
          payroll_clock_url: PayrollTimeHandoff.clock_url
        }, status: :conflict
      end

      def period_locked_for_date?(date)
        return false if date.blank?

        TimePeriodLock.locked_for_date?(Date.parse(date.to_s))
      rescue Date::Error
        false
      end

      def serialize_time_entry(entry)
        tz = TimeClockService::BUSINESS_TIMEZONE
        entry_user = entry.user
        linked_operation_task = entry.linked_operation_tasks.first

        {
          id: entry.id,
          # Exact change token for expected_version (see TimeEntry#work_version).
          version: entry.work_version,
          work_date: entry.work_date.iso8601,
          start_time: entry.start_time&.in_time_zone(tz)&.strftime("%H:%M"),
          end_time: entry.end_time&.in_time_zone(tz)&.strftime("%H:%M"),
          formatted_start_time: entry.formatted_start_time,
          formatted_end_time: entry.formatted_end_time,
          hours: entry.hours.to_f,
          break_minutes: entry.break_minutes,
          description: entry.description,
          entry_method: entry.entry_method,
          status: entry.status,
          admin_override: entry.admin_override,
          attendance_status: entry.attendance_status,
          approval_status: entry.approval_status,
          overtime_status: entry.overtime_status,
          approval_reasons: approval_reasons_for(entry),
          clock_in_at: entry.clock_in_at&.iso8601,
          clock_out_at: entry.clock_out_at&.iso8601,
          approved_by: entry.approved_by ? {
            id: entry.approved_by.id,
            full_name: entry.approved_by.full_name
          } : nil,
          approved_at: entry.approved_at&.iso8601,
          approval_note: entry.approval_note,
          overtime_approved_by: entry.overtime_approved_by ? {
            id: entry.overtime_approved_by.id,
            full_name: entry.overtime_approved_by.full_name
          } : nil,
          overtime_approved_at: entry.overtime_approved_at&.iso8601,
          overtime_note: entry.overtime_note,
          schedule: entry.schedule ? {
            id: entry.schedule.id,
            start_time: entry.schedule.formatted_start_time,
            end_time: entry.schedule.formatted_end_time
          } : nil,
          breaks: entry.time_entry_breaks.sort_by(&:start_time).map { |entry_break|
            {
              id: entry_break.id,
              start_time: entry_break.start_time.iso8601,
              end_time: entry_break.end_time&.iso8601,
              duration_minutes: entry_break.duration_minutes,
              active: entry_break.active?
            }
          },
          user: entry_user ? {
            id: entry_user.id,
            email: entry_user.email,
            display_name: entry_user.display_name,
            full_name: entry_user.full_name
          } : nil,
          time_category: entry.time_category ? {
            id: entry.time_category.id,
            name: entry.time_category.name
          } : nil,
          client: entry.client ? {
            id: entry.client.id,
            name: entry.client.display_name
          } : nil,
          tax_return: entry.tax_return ? {
            id: entry.tax_return.id,
            tax_year: entry.tax_return.tax_year
          } : nil,
          service_type: entry.service_type ? {
            id: entry.service_type.id,
            name: entry.service_type.name,
            color: entry.service_type.color
          } : nil,
          service_task: entry.service_task ? {
            id: entry.service_task.id,
            name: entry.service_task.name
          } : nil,
          period_type: entry.period_type,
          period_start: entry.period_start&.iso8601,
          period_label: entry.period_label,
          duration_only: entry.duration_only?,
          work_lines: entry.work_lines.map { |line| WorkLineSerializer.call(line) },
          linked_operation_task: linked_operation_task ? {
            id: linked_operation_task.id,
            title: linked_operation_task.title
          } : nil,
          locked_at: entry.locked_at&.iso8601,
          created_at: entry.created_at.iso8601,
          updated_at: entry.updated_at.iso8601(6)
        }
      end

      def calculate_summary(entries)
        aggregate_scope = entries.except(:includes, :eager_load, :preload, :order, :limit, :offset)
        row = aggregate_scope.pick(
          Arel.sql("COALESCE(SUM(time_entries.hours), 0)"),
          Arel.sql("COALESCE(SUM(time_entries.break_minutes), 0)"),
          Arel.sql("COUNT(time_entries.id)")
        )
        total_hours, total_break_minutes, entry_count = row || [ 0, 0, 0 ]
        {
          total_hours: total_hours.to_f,
          total_break_hours: (total_break_minutes.to_i / 60.0).round(2),
          entry_count: entry_count.to_i
        }
      end

      def approval_status_value(value)
        value.to_s == "approved_or_standard" ? [ "approved", nil ] : value
      end

      def pending_approval_filter_params
        exact_date = parse_pending_date_param(:date)
        return if performed?

        start_date = parse_pending_date_param(:start_date)
        return if performed?

        end_date = parse_pending_date_param(:end_date)
        return if performed?

        through_date = parse_pending_date_param(:through_date)
        return if performed?

        since_date = parse_pending_date_param(:since_date)
        return if performed?

        if exact_date
          start_date = exact_date
          end_date = exact_date
        end

        if start_date && end_date && end_date < start_date
          render json: { error: "end_date must be on or after start_date" }, status: :unprocessable_entity
          return
        end

        sort = params[:sort].presence || "work_date"
        sort = "work_date" unless PENDING_APPROVAL_SORTS.include?(sort)

        direction = params[:direction].to_s.downcase
        direction = "asc" unless PENDING_APPROVAL_DIRECTIONS.include?(direction)

        user_id = positive_integer_filter_param(:user_id)
        return if performed?

        time_category_id = positive_integer_filter_param(:time_category_id)
        return if performed?

        client_id = positive_integer_filter_param(:client_id)
        return if performed?

        service_type_id = positive_integer_filter_param(:service_type_id)
        return if performed?

        service_task_id = positive_integer_filter_param(:service_task_id)
        return if performed?

        approval_type = allowed_filter_param(:approval_type, PENDING_APPROVAL_TYPES)
        return if performed?

        entry_method = allowed_filter_param(:entry_method, TimeEntry::ENTRY_METHODS)
        return if performed?

        {
          start_date: start_date,
          end_date: end_date,
          through_date: through_date,
          since_date: since_date,
          user_id: user_id,
          time_category_id: time_category_id,
          client_id: client_id,
          service_type_id: service_type_id,
          service_task_id: service_task_id,
          approval_type: approval_type,
          entry_method: entry_method,
          sort: sort,
          direction: direction
        }
      end

      # Reads optional period_type / period_start filters. Returns nil when
      # neither is given; renders 422 for unsupported values.
      def work_period_filter_params
        return nil if params[:period_type].blank? && params[:period_start].blank?

        period_type = allowed_filter_param(:period_type, TimeEntry::PERIOD_TYPES)
        return if performed?

        period_start = parse_pending_date_param(:period_start)
        return if performed?

        { period_type: period_type, period_start: period_start }
      end

      def parse_pending_date_param(key)
        return nil if params[key].blank?

        Date.iso8601(params[key].to_s)
      rescue Date::Error
        render json: { error: "#{key} must be a valid ISO 8601 date (YYYY-MM-DD)" }, status: :unprocessable_entity
        nil
      end

      def positive_integer_filter_param(key)
        return nil if params[key].blank?

        value = Integer(params[key], 10)
        return value if value.positive?

        render json: { error: "#{key} must be a positive integer" }, status: :unprocessable_entity
        nil
      rescue ArgumentError
        render json: { error: "#{key} must be a positive integer" }, status: :unprocessable_entity
        nil
      end

      def allowed_filter_param(key, allowed_values)
        return nil if params[key].blank?

        value = params[key].to_s
        return value if allowed_values.include?(value)

        render json: { error: "#{key} is not supported" }, status: :unprocessable_entity
        nil
      end

      def serialize_pending_approval_filters(filters)
        filters.compact.transform_values do |value|
          value.respond_to?(:iso8601) ? value.iso8601 : value
        end
      end

      def apply_pending_approval_filters(entries, filters)
        return entries if performed?

        if filters[:start_date] && filters[:end_date]
          entries = entries.where(work_date: filters[:start_date]..filters[:end_date])
        elsif filters[:start_date]
          entries = entries.where("time_entries.work_date >= ?", filters[:start_date])
        elsif filters[:end_date]
          entries = entries.where("time_entries.work_date <= ?", filters[:end_date])
        end

        entries = entries.where("time_entries.work_date <= ?", filters[:through_date]) if filters[:through_date]
        entries = entries.where("time_entries.work_date >= ?", filters[:since_date]) if filters[:since_date]
        entries = entries.where(user_id: filters[:user_id]) if filters[:user_id]
        entries = entries.where(time_category_id: filters[:time_category_id]) if filters[:time_category_id]
        entries = entries.with_work_line_value(:client_id, filters[:client_id]) if filters[:client_id]
        entries = entries.with_work_line_value(:service_type_id, filters[:service_type_id]) if filters[:service_type_id]
        entries = entries.with_work_line_value(:service_task_id, filters[:service_task_id]) if filters[:service_task_id]
        entries = entries.where(entry_method: filters[:entry_method]) if filters[:entry_method]

        case filters[:approval_type]
        when "time_entry"
          entries = entries.where(approval_status: "pending")
        when "overtime"
          entries = entries.where(overtime_status: "pending")
        when "both"
          entries = entries.where(approval_status: "pending", overtime_status: "pending")
        end

        entries
      end

      def apply_pending_approval_sort(entries, sort, direction)
        dir = direction == "desc" ? :desc : :asc
        time_entries_table = TimeEntry.arel_table

        case sort
        when "created_at"
          entries.order(created_at: dir, work_date: :asc, start_time: :asc, id: :asc)
        when "employee"
          users_table = User.arel_table
          entries.joins(:user).order(
            lower_order(users_table[:last_name], dir),
            lower_order(users_table[:first_name], dir),
            lower_order(users_table[:email], dir),
            work_date: :asc,
            start_time: :asc,
            id: :asc
          )
        when "hours"
          entries.order(hours: dir, work_date: :asc, start_time: :asc, id: :asc)
        when "approval_type"
          entries.order(
            approval_type_order(time_entries_table, dir),
            work_date: :asc,
            start_time: :asc,
            id: :asc
          )
        when "category"
          entries.left_outer_joins(:service_type, :time_category).order(
            lower_order(Arel.sql("COALESCE(service_types.name, time_categories.name)"), dir),
            work_date: :asc,
            start_time: :asc,
            id: :asc
          )
        when "client"
          entries.left_outer_joins(:client).order(
            lower_order(Arel.sql(Client::DISPLAY_NAME_SQL), dir),
            work_date: :asc,
            start_time: :asc,
            id: :asc
          )
        when "service"
          services_table = ServiceType.arel_table
          entries.left_outer_joins(:service_type).order(
            lower_order(services_table[:name], dir),
            work_date: :asc,
            start_time: :asc,
            id: :asc
          )
        else
          entries.order(work_date: dir, start_time: dir, created_at: dir, id: dir)
        end
      end

      def lower_order(attribute, direction)
        Arel::Nodes::NamedFunction.new("LOWER", [ attribute ]).public_send(direction)
      end

      def approval_type_order(time_entries_table, direction)
        Arel::Nodes::Case.new
          .when(time_entries_table[:approval_status].eq("pending").and(time_entries_table[:overtime_status].eq("pending"))).then(0)
          .when(time_entries_table[:approval_status].eq("pending")).then(1)
          .when(time_entries_table[:overtime_status].eq("pending")).then(2)
          .else(3)
          .public_send(direction)
      end

      def pending_approvals_summary(entries)
        scope = pending_approval_summary_scope(entries)
        row = scope.pick(
          Arel.sql("COALESCE(SUM(time_entries.hours), 0)"),
          Arel.sql("COUNT(time_entries.id)"),
          Arel.sql("MIN(time_entries.work_date)"),
          Arel.sql("MAX(time_entries.work_date)"),
          Arel.sql("SUM(CASE WHEN time_entries.approval_status = 'pending' THEN 1 ELSE 0 END)"),
          Arel.sql("SUM(CASE WHEN time_entries.overtime_status = 'pending' THEN 1 ELSE 0 END)"),
          Arel.sql("SUM(CASE WHEN time_entries.entry_method = 'manual' THEN 1 ELSE 0 END)"),
          Arel.sql("SUM(CASE WHEN time_entries.entry_method = 'clock' THEN 1 ELSE 0 END)")
        )
        total_hours, entry_count, oldest_work_date, newest_work_date, pending_time_count, pending_overtime_count, manual_count, clock_count = row || [ 0, 0, nil, nil, 0, 0, 0, 0 ]

        counts_by_date = scope.group(:work_date).order(:work_date).pluck(
          :work_date,
          Arel.sql("COUNT(time_entries.id)"),
          Arel.sql("COALESCE(SUM(time_entries.hours), 0)")
        ).map do |date, count, hours|
          { work_date: date.iso8601, count: count.to_i, hours: hours.to_f.round(2) }
        end

        counts_by_client = scope.left_outer_joins(:client).group("clients.id").pluck(
          "clients.id",
          Arel.sql("MIN(#{Client::DISPLAY_NAME_SQL})"),
          Arel.sql("COUNT(time_entries.id)"),
          Arel.sql("COALESCE(SUM(time_entries.hours), 0)")
        ).map do |id, client_name, count, hours|
          {
            id: id,
            name: id ? client_name : "No client",
            count: count.to_i,
            hours: hours.to_f.round(2)
          }
        end

        {
          total_hours: total_hours.to_f.round(2),
          entry_count: entry_count.to_i,
          oldest_work_date: oldest_work_date&.iso8601,
          newest_work_date: newest_work_date&.iso8601,
          pending_time_entry_count: pending_time_count.to_i,
          pending_overtime_count: pending_overtime_count.to_i,
          manual_count: manual_count.to_i,
          clock_count: clock_count.to_i,
          counts_by_date: counts_by_date,
          counts_by_client: counts_by_client
        }
      end

      def pending_approval_summary_scope(entries)
        ids_scope = entries.except(:includes, :eager_load, :preload, :order, :limit, :offset).select("time_entries.id")
        TimeEntry.where(id: ids_scope)
      end

      def pending_approval_entries_scope
        TimeEntry
          .preload(:user, :schedule, :approved_by, :overtime_approved_by, :time_entry_breaks,
                   :time_category, :client, :tax_return, :service_type, :service_task,
                   :linked_operation_tasks, work_lines: WORK_LINE_INCLUDES)
          .where("time_entries.approval_status = ? OR time_entries.overtime_status = ?", "pending", "pending")
      end

      def approval_reasons_for(entry)
        reasons = []
        note = entry.approval_note.to_s.downcase

        if entry.approval_status == "pending"
          reasons << { key: "corrected_clock_out", label: "Corrected clock-out" } if note.include?("corrected clock-out")
          reasons << { key: "employee_edited", label: "Employee edited" } if note.include?("employee edited")

          if entry.manual_entry?
            reasons << { key: "manual_entry", label: "Manual entry" }
          elsif entry.clock_entry? && (entry.schedule_id.blank? || note.include?("without a schedule"))
            reasons << { key: "unscheduled_clock", label: "Unscheduled clock" }
          elsif reasons.empty?
            reasons << { key: "time_review", label: "Needs time review" }
          end
        end

        reasons << { key: "overtime", label: "Overtime" } if entry.overtime_status == "pending"
        reasons << { key: "admin_override", label: "Admin override" } if entry.admin_override?

        reasons.uniq { |reason| reason[:key] }
      end

      def append_review_note(existing_note)
        review_note = "Employee edited time entry — awaiting admin review"
        return review_note if existing_note.blank?
        return existing_note if existing_note.include?(review_note)

        "#{existing_note}\n\n#{review_note}"
      end
    end
  end
end
