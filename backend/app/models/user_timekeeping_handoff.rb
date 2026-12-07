# frozen_string_literal: true

# A staff member whose live time now belongs in Cornerstone Payroll from
# moved_on (a Guam date) onward. Time before moved_on, and everything linked to
# it, stays in Tax untouched. Every read of this record is behind
# feature_enabled?, so with PAYROLL_TIME_HANDOFF_ENABLED off nothing changes.
class UserTimekeepingHandoff < ApplicationRecord
  MOVED_CODE = "timekeeping_moved_to_payroll"
  MOVED_MESSAGE = "Your time is now recorded in Cornerstone Payroll. Use Payroll to clock in or log time from this date."
  EDIT_MOVED_MESSAGE = "This time is on or after the date this person moved to Cornerstone Payroll. Record it in Payroll."

  belongs_to :user
  belongs_to :moved_by_user, class_name: "User", optional: true

  validates :user_id, uniqueness: true
  validates :moved_on, presence: true
  validates :note, length: { maximum: 2_000 }, allow_blank: true
  validate :user_must_be_staff

  # Default-off rollout gate, parsed like PAYROLL_NOTICE_ROUTING_ENABLED.
  def self.feature_enabled?
    ENV["PAYROLL_TIME_HANDOFF_ENABLED"].to_s.strip.downcase == "true"
  end

  # Handoff for a user, or nil when the feature is off or they have not moved.
  def self.active_for(user_or_id)
    return nil unless feature_enabled?

    id = user_or_id.respond_to?(:id) ? user_or_id.id : user_or_id
    return nil if id.blank?

    find_by(user_id: id)
  end

  def self.guam_today
    Time.current.in_time_zone(TimeClockService::BUSINESS_TIMEZONE).to_date
  end

  # New time on or after moved_on belongs in Payroll.
  def blocks_work_date?(date)
    date.present? && date.to_date >= moved_on
  end

  def as_summary_json
    {
      user_id: user_id,
      name: user.full_name,
      email: user.email,
      moved_on: moved_on.iso8601,
      moved_by: moved_by_user ? { id: moved_by_user.id, name: moved_by_user.full_name } : nil,
      note: note,
      updated_at: updated_at.iso8601
    }
  end

  private

  def user_must_be_staff
    errors.add(:user, "must be a staff member") if user && !user.staff_role?
  end
end
