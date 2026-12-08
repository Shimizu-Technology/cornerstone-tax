# frozen_string_literal: true

# What Tax tells staff about moved timekeeping (PAYROLL_TIME_HANDOFF_ENABLED):
# which workers moved to Cornerstone Payroll, from which Guam date, and where
# the Payroll replacement screens are. Destination URLs are built only from the
# validated PAYROLL_APP_URL origin (PayrollNoticeDestination.app_origin) plus
# fixed paths, never from stored or submitted URLs.
class PayrollTimeHandoff
  WORKER_PATHS = {
    clock: "/clock",
    log_my_day: "/clock/work",
    work_summary: "/clock/summary",
    my_schedule: "/schedule"
  }.freeze

  ADMIN_PATHS = {
    time_review: "/timekeeping-review",
    work_details: "/timekeeping-work-details",
    hours_report: "/timekeeping-hours-report",
    team_schedule: "/timekeeping-schedule",
    live_team: "/timekeeping-team"
  }.freeze

  DISABLED_STATUS = {
    enabled: false,
    current_user_moved: false,
    moved_on: nil,
    moved_workers: [],
    routes: nil
  }.freeze

  class << self
    def enabled?
      UserTimekeepingHandoff.feature_enabled?
    end

    # Replacement routes for this viewer: worker routes for everyone, review
    # routes only for admins. nil when PAYROLL_APP_URL is not a safe origin.
    def routes_for(user)
      origin = PayrollNoticeDestination.app_origin
      return nil unless origin

      paths = WORKER_PATHS
      paths = paths.merge(ADMIN_PATHS) if user.admin?
      paths.transform_values { |path| "#{origin}#{path}" }
    end

    def clock_url
      origin = PayrollNoticeDestination.app_origin
      origin && "#{origin}#{WORKER_PATHS[:clock]}"
    end

    def status_for(user)
      return DISABLED_STATUS unless enabled?

      today = UserTimekeepingHandoff.guam_today
      own = UserTimekeepingHandoff.find_by(user_id: user.id)
      routes = routes_for(user)
      # current_user_moved flips only once today reaches moved_on, so a future
      # (scheduled) date leaves Tax clock-in and Log my day usable until then.
      # moved_on is still reported so screens can show the upcoming move.
      status = {
        enabled: true,
        payroll_configured: routes.present?,
        current_user_moved: own.present? && own.blocks_work_date?(today),
        moved_on: own&.moved_on&.iso8601,
        moved_workers: [],
        any_moved_workers: false,
        all_active_staff_moved: false,
        routes: routes
      }
      return status unless user.admin?

      handoffs = UserTimekeepingHandoff.includes(:user, :moved_by_user).order(:moved_on, :id)
                                       .select { |handoff| handoff.user.staff_role? }
      active_ids = User.active_staff.pluck(:id)
      in_effect_ids = handoffs.select { |handoff| handoff.blocks_work_date?(today) }.map(&:user_id)
      moved_active_ids = in_effect_ids & active_ids
      status.merge(
        # Every recorded row, scheduled future ones included, so admins can
        # still see and change them; `in_effect` says whether today is on or
        # after the moved date.
        moved_workers: handoffs.map { |handoff| worker_summary(handoff).merge(in_effect: handoff.blocks_work_date?(today)) },
        any_moved_workers: handoffs.any?,
        all_active_staff_moved: active_ids.any? && (active_ids - moved_active_ids).empty?
      )
    end

    # { user_id:, name:, email:, moved_on: } for admin views.
    def worker_summary(handoff)
      {
        user_id: handoff.user_id,
        name: handoff.user.full_name,
        email: handoff.user.email,
        moved_on: handoff.moved_on.iso8601
      }
    end

    # Handoffs whose moved_on falls on or before the range end, so the range
    # includes time that now belongs in Payroll. Empty when disabled. With a
    # user_id, only that person's handoff.
    def overlapping(end_date, user_id: nil)
      return [] unless enabled?

      scope = UserTimekeepingHandoff.includes(:user).where("moved_on <= ?", end_date).order(:moved_on, :id)
      scope = scope.where(user_id: user_id) if user_id.present?
      scope.select { |handoff| handoff.user.staff_role? }
    end

    # Non-breaking coverage metadata for reports and exports (nil when the
    # feature is off or no moved worker's handoff date is on or before the
    # range end). Pass user_id for a report filtered to one person.
    def coverage_for_range(end_date, user_id: nil)
      moved = overlapping(end_date, user_id: user_id)
      return nil if moved.empty?

      {
        moved_workers: moved.map do |handoff|
          worker_summary(handoff).merge(covered_until: (handoff.moved_on - 1).iso8601)
        end,
        note: "These workers moved their live time to Cornerstone Payroll. Time from their moved date on is in Payroll; " \
              "their earlier Tax time is unchanged in this report."
      }
    end
  end
end
