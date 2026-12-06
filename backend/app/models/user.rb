# frozen_string_literal: true

class User < ApplicationRecord
  # Lock mode for every user row lock used as a mutex (day-log creates,
  # approvals' owner locks, flexible-hours and employment changes). FOR NO KEY
  # UPDATE still serializes those paths with each other, but unlike FOR UPDATE
  # it doesn't block the KEY SHARE lock that inserting a row referencing the
  # user takes (an audit row, a time entry). FOR UPDATE let an approval
  # holding the owner wait on an entry whose editor was waiting to insert its
  # audit row: a deadlock. Nothing relies on blocking those inserts.
  ROW_MUTEX = "FOR NO KEY UPDATE"

  EMPLOYMENT_STATUSES = %w[active terminated].freeze
  STAFF_ROLES = %w[admin employee].freeze
  PENDING_CLERK_ID_PREFIX = "pending_"
  PAYROLL_ONLY_CLERK_ID_PREFIX = "payroll_only_"

  belongs_to :client, optional: true
  belongs_to :terminated_by, class_name: "User", optional: true

  has_many :assigned_tax_returns, class_name: "TaxReturn", foreign_key: "assigned_to_id", dependent: :nullify
  has_many :reviewed_tax_returns, class_name: "TaxReturn", foreign_key: "reviewed_by_id", dependent: :nullify
  has_many :workflow_events, dependent: :nullify
  has_many :audit_logs, dependent: :nullify
  has_many :reviewed_intake_submissions, class_name: "IntakeSubmission", foreign_key: :reviewed_by_id, dependent: :nullify
  # Users are terminated, never deleted (the legacy DELETE terminates). A
  # hard delete must not nullify time ownership or approvals behind the
  # entries' work_version, so it is refused while any such time exists.
  has_many :time_entries, dependent: :restrict_with_error
  has_many :approved_time_entries, class_name: "TimeEntry", foreign_key: "approved_by_id", dependent: :restrict_with_error
  has_many :overtime_approved_time_entries, class_name: "TimeEntry", foreign_key: "overtime_approved_by_id", dependent: :restrict_with_error
  has_many :schedules, dependent: :nullify
  has_many :created_schedules, class_name: "Schedule", foreign_key: "created_by_id", dependent: :nullify
  has_many :uploaded_documents, class_name: "Document", foreign_key: "uploaded_by_id", dependent: :nullify
  has_many :created_transmittals, class_name: "Transmittal", foreign_key: "created_by_id", dependent: :nullify
  has_many :time_period_locks, foreign_key: "locked_by_id", dependent: :nullify
  has_many :generated_report_exports, class_name: "ReportExport", foreign_key: "generated_by_id", dependent: :nullify
  has_many :client_operation_assignments, foreign_key: "created_by_id", dependent: :nullify
  has_many :generated_operation_cycles, class_name: "OperationCycle", foreign_key: "generated_by_id", dependent: :nullify
  has_many :assigned_operation_tasks, class_name: "OperationTask", foreign_key: "assigned_to_id", dependent: :nullify
  has_many :completed_operation_tasks, class_name: "OperationTask", foreign_key: "completed_by_id", dependent: :nullify
  has_many :default_operation_template_tasks, class_name: "OperationTemplateTask", foreign_key: "default_assignee_id", dependent: :nullify
  has_many :created_operation_templates, class_name: "OperationTemplate", foreign_key: "created_by_id", dependent: :nullify
  has_many :assigned_daily_tasks, class_name: "DailyTask", foreign_key: "assigned_to_id", dependent: :nullify
  has_many :reviewed_daily_tasks, class_name: "DailyTask", foreign_key: "reviewed_by_id", dependent: :nullify
  has_many :created_daily_tasks, class_name: "DailyTask", foreign_key: "created_by_id", dependent: :nullify
  has_many :completed_daily_tasks, class_name: "DailyTask", foreign_key: "completed_by_id", dependent: :nullify
  has_many :status_changed_daily_tasks, class_name: "DailyTask", foreign_key: "status_changed_by_id", dependent: :nullify
  has_many :terminated_users, class_name: "User", foreign_key: "terminated_by_id", dependent: :nullify

  validates :clerk_id, presence: true, uniqueness: true
  validates :email, presence: true
  validates :role, inclusion: { in: %w[admin employee client] }
  validates :employment_status, inclusion: { in: EMPLOYMENT_STATUSES }
  validates :terminated_at, presence: true, if: :terminated?
  validates :termination_reason, length: { maximum: 2_000 }, allow_blank: true
  validates :payroll_clerk_id, uniqueness: true, allow_nil: true
  validates :payroll_user_id, uniqueness: true, allow_nil: true
  validates :payroll_grant_id, uniqueness: true, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true
  validate :validate_payroll_shared_staff_identity

  before_validation :normalize_payroll_identity
  before_destroy :prevent_hard_deletion

  scope :admins, -> { where(role: "admin") }
  scope :employees, -> { where(role: "employee") }
  scope :clients, -> { where(role: "client") }
  scope :staff, -> { where(role: STAFF_ROLES) }
  scope :active_employment, -> { where(employment_status: "active") }
  scope :terminated, -> { where(employment_status: "terminated") }
  scope :active_staff, -> { staff.active_employment }
  scope :pending_identity, lambda {
    where(
      "clerk_id IS NULL OR clerk_id LIKE 'pending_%' OR (clerk_id LIKE 'payroll_only_%' AND (payroll_clerk_id IS NULL OR payroll_issuer IS NULL))"
    )
  }
  scope :activated_identity, lambda {
    where.not(clerk_id: nil)
         .where.not("clerk_id LIKE 'pending_%'")
         .where("clerk_id NOT LIKE 'payroll_only_%' OR (payroll_clerk_id IS NOT NULL AND payroll_issuer IS NOT NULL)")
  }

  def self.generate_pending_clerk_id
    "#{PENDING_CLERK_ID_PREFIX}#{SecureRandom.hex(8)}"
  end

  def self.generate_payroll_only_clerk_id
    "#{PAYROLL_ONLY_CLERK_ID_PREFIX}#{SecureRandom.uuid}"
  end

  def full_name
    if first_name.present? || last_name.present?
      "#{first_name} #{last_name}".strip
    else
      email
    end
  end

  # Short display name for UI (first name or email prefix)
  def display_name
    if first_name.present?
      first_name
    else
      email.split("@").first
    end
  end

  def effective_role
    @authorized_staff_role || role
  end

  def with_authorized_staff_role(staff_role)
    unless %w[admin employee].include?(staff_role)
      raise ArgumentError, "Invalid authorized staff role: #{staff_role.inspect}"
    end

    @authorized_staff_role = staff_role
    self
  end

  def admin?
    effective_role == "admin"
  end

  def employee?
    effective_role == "employee"
  end

  def client?
    effective_role == "client"
  end

  def staff?
    admin? || employee?
  end

  def staff_role?
    STAFF_ROLES.include?(role)
  end

  def shared_staff_migrated?
    shared_staff_login_migrated_at.present?
  end

  def payroll_identity_linked?
    payroll_clerk_id.present? && payroll_issuer.present?
  end

  def has_payroll_shared_identity?
    payroll_clerk_id.present? ||
      payroll_issuer.present? ||
      payroll_user_id.present? ||
      payroll_grant_id.present? ||
      shared_staff_login_migrated_at.present?
  end

  def payroll_grant_unlinked?(grant_id)
    return false if grant_id.blank?

    Array(unlinked_payroll_grant_ids).map(&:to_i).include?(grant_id.to_i)
  end

  def payroll_only_clerk_id?
    clerk_id.to_s.start_with?(PAYROLL_ONLY_CLERK_ID_PREFIX)
  end

  def payroll_only_staff?
    staff_role? && payroll_only_clerk_id?
  end

  def pending_legacy_invite?
    clerk_id.blank? || clerk_id.start_with?(PENDING_CLERK_ID_PREFIX)
  end

  def awaiting_payroll_link?
    payroll_only_clerk_id? && !payroll_identity_linked?
  end

  def pending_invite?
    pending_legacy_invite? || awaiting_payroll_link?
  end

  def activated_identity?
    !pending_invite?
  end

  def identity_mode
    return "payroll_only" if payroll_only_clerk_id?
    return "payroll_migrated" if shared_staff_migrated? || payroll_identity_linked?

    "legacy"
  end

  def employment_active?
    employment_status == "active"
  end

  def terminated?
    employment_status == "terminated"
  end

  def terminate!(by:, effective_on: nil, reason: nil)
    with_lock(ROW_MUTEX) do
      unless employment_active?
        errors.add(:employment_status, "is already terminated")
        raise ActiveRecord::RecordInvalid, self
      end

      update!(
        employment_status: "terminated",
        termination_effective_on: effective_on,
        terminated_at: Time.current,
        termination_reason: reason.presence,
        terminated_by: by
      )
    end
  end

  def reactivate!
    with_lock(ROW_MUTEX) do
      unless terminated?
        errors.add(:employment_status, "is already active")
        raise ActiveRecord::RecordInvalid, self
      end

      update!(
        employment_status: "active",
        termination_effective_on: nil,
        terminated_at: nil,
        termination_reason: nil,
        terminated_by: nil
      )
    end
  end

  def portal_active?
    client? && clerk_id.present? && !clerk_id.start_with?(PENDING_CLERK_ID_PREFIX) && !payroll_only_clerk_id?
  end

  def portal_invite_pending?
    client? && clerk_id.present? && clerk_id.start_with?(PENDING_CLERK_ID_PREFIX)
  end

  private

  def normalize_payroll_identity
    self.payroll_clerk_id = payroll_clerk_id.to_s.strip.presence
    raw_issuer = payroll_issuer.to_s.strip
    self.payroll_issuer = raw_issuer.present? ? (IssuerUrl.normalize_issuer(raw_issuer) || raw_issuer) : nil
  end

  def validate_payroll_shared_staff_identity
    if payroll_only_clerk_id? && !staff_role?
      errors.add(:base, "Payroll-only staff accounts cannot be assigned the client role")
    end

    if has_payroll_shared_identity? && !staff_role?
      errors.add(:base, "Payroll shared staff identity can only be linked to staff accounts")
    end

    if has_payroll_shared_identity? && pending_legacy_invite?
      errors.add(:base, "Payroll shared staff identity requires a bound Tax clerk_id")
    end

    if payroll_issuer.present? && IssuerUrl.normalize_issuer(payroll_issuer).nil?
      errors.add(:payroll_issuer, "must be a valid http(s) URL")
    end

    if payroll_clerk_id.present? && payroll_issuer.blank?
      errors.add(:payroll_issuer, "must be present when payroll_clerk_id is set")
    elsif payroll_issuer.present? && payroll_clerk_id.blank?
      errors.add(:payroll_clerk_id, "must be present when payroll_issuer is set")
    end

    if payroll_clerk_id.present? && payroll_clerk_id.start_with?(PENDING_CLERK_ID_PREFIX)
      errors.add(:payroll_clerk_id, "cannot be a pending placeholder")
    elsif payroll_clerk_id.present? && payroll_clerk_id.start_with?(PAYROLL_ONLY_CLERK_ID_PREFIX)
      errors.add(:payroll_clerk_id, "cannot use the payroll_only_ sentinel prefix")
    end
  end

  def prevent_hard_deletion
    errors.add(:base, "Users cannot be permanently deleted; terminate or deactivate the account instead")
    throw(:abort)
  end
end
