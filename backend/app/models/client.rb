# frozen_string_literal: true

class Client < ApplicationRecord
  # System clients are created by the app, not by staff. "internal" is
  # Cornerstone itself: office work, errands, meetings, training, admin.
  SYSTEM_KINDS = %w[internal].freeze
  INTERNAL_NAME = "Internal – Cornerstone"
  PROTECTED_NAME_FIELDS = %w[first_name last_name business_name client_type system_kind].freeze

  before_destroy :prevent_system_client_destroy, prepend: true

  has_many :dependents, dependent: :destroy
  has_many :tax_returns, dependent: :destroy
  has_many :intake_submissions, dependent: :destroy
  has_many :matched_intake_submissions, class_name: "IntakeSubmission", foreign_key: :matched_client_id, dependent: :nullify
  # A client with logged time can't be hard-deleted (archive it instead):
  # nullifying would silently drop that time's attribution and skip the
  # entries' work_version. The app never hard-deletes clients.
  has_many :time_entries, dependent: :restrict_with_error
  has_many :time_entry_allocations, dependent: :restrict_with_error
  has_many :transmittals, dependent: :destroy
  has_many :notifications, dependent: :destroy
  has_one :user, dependent: :nullify
  has_many :client_service_types, dependent: :destroy
  has_many :service_types, through: :client_service_types
  has_many :client_contacts, dependent: :destroy
  has_many :client_operation_assignments, dependent: :destroy
  has_many :operation_templates, through: :client_operation_assignments
  has_many :operation_cycles, dependent: :destroy
  has_many :operation_tasks, dependent: :destroy
  has_many :daily_tasks, dependent: :nullify
  has_many :status_events, class_name: "ClientStatusEvent", dependent: :restrict_with_error
  has_one :payroll_checklist_retirement,
          class_name: "ClientPayrollChecklistRetirement",
          dependent: :restrict_with_error

  validates :first_name, presence: true
  validates :last_name, presence: true
  validates :client_type, inclusion: { in: %w[individual business], allow_nil: true }
  validates :notification_preference, inclusion: { in: %w[email none] }
  validates :system_kind, inclusion: { in: SYSTEM_KINDS }, allow_nil: true
  validate :system_client_protected, on: :update

  scope :individuals, -> { where(client_type: 'individual') }
  scope :businesses, -> { where(client_type: 'business') }
  scope :with_tax_returns, -> { where(has_tax_returns: true) }
  scope :service_only, -> { where(has_tax_returns: false) }
  scope :active, -> { where(archived_at: nil) }
  scope :archived, -> { where.not(archived_at: nil) }
  scope :payroll_checklist_retired, -> { joins(:payroll_checklist_retirement) }
  scope :payroll_checklist_pending, -> { left_outer_joins(:payroll_checklist_retirement).where(client_payroll_checklist_retirements: { id: nil }) }
  # Legacy alias for backward compatibility
  scope :tax_clients, -> { with_tax_returns }

  scope :system, -> { where.not(system_kind: nil) }
  # Pickers list the internal client first, then businesses, then people.
  scope :order_for_pickers, lambda {
    order(Arel.sql("CASE WHEN clients.system_kind = 'internal' THEN 0 WHEN clients.client_type = 'business' THEN 1 ELSE 2 END"))
      .order_by_display_name
  }

  def self.internal
    find_by(system_kind: "internal")
  end

  # Creates the internal client if missing (seeds, tests, fresh databases).
  def self.ensure_internal!
    return internal if internal

    existing = where(business_name: INTERNAL_NAME).order(:id).first
    return existing.tap { |client| client.reactivate_as_internal! } if existing

    create!(first_name: "Internal", last_name: "Cornerstone", business_name: INTERNAL_NAME,
            client_type: "business", has_tax_returns: false, is_new_client: false,
            notification_preference: "none", system_kind: "internal")
  rescue ActiveRecord::RecordNotUnique
    internal
  end

  # Adopts a client that already has the internal name as the internal client.
  # If it was archived, the history records it coming back so Payroll's list
  # doesn't keep showing it as archived.
  def reactivate_as_internal!
    transaction do
      lock!
      was_archived = archived?
      update_columns(system_kind: "internal", archived_at: nil)
      next unless was_archived

      now = Time.current
      status_events.create!(kind: "unarchived", effective_at: now, created_at: now)
    end
  end

  def system?
    system_kind.present?
  end

  def internal?
    system_kind == "internal"
  end

  def archived?
    archived_at.present?
  end

  # Archiving, unarchiving and merging also append to the status history
  # Payroll reads (ClientStatusEvent), in the same transaction. A merge
  # archives the client and records the client it was merged into. The row is
  # locked first so two staff acting at once can't both write an event, and a
  # repeat is a no-op: re-archiving never moves the archive date or erases a
  # merge. Returns true when something changed, false when it was already so.
  def archive!(merged_into: nil, actor: nil)
    transaction do
      lock!
      now = Time.current
      if archived?
        # Already archived: the only thing still worth recording is that it was
        # merged into another client, and only when no merge is on record yet.
        next false unless merged_into && status_events.chronological.last&.kind != "merged"

        status_events.create!(kind: "merged", effective_at: now, merged_into_client: merged_into,
                              actor_user: actor, created_at: now)
      else
        update!(archived_at: now)
        status_events.create!(kind: merged_into ? "merged" : "archived", effective_at: now,
                              merged_into_client: merged_into, actor_user: actor, created_at: now)
      end
      true
    end
  end

  def unarchive!(actor: nil)
    transaction do
      lock!
      next false unless archived?

      now = Time.current
      update!(archived_at: nil)
      status_events.create!(kind: "unarchived", effective_at: now, actor_user: actor, created_at: now)
      true
    end
  end

  def payroll_checklist_retired?
    if association(:payroll_checklist_retirement).loaded?
      payroll_checklist_retirement.present?
    else
      ClientPayrollChecklistRetirement.exists?(client_id: id)
    end
  end

  # Uncached DB check used inside Client.lock! write transactions.
  def payroll_checklist_retired_now?
    ClientPayrollChecklistRetirement.exists?(client_id: id)
  end

  # Encrypt sensitive bank information at rest
  # Requires ACTIVE_RECORD_ENCRYPTION_* environment variables to be set
  encrypts :bank_routing_number_encrypted
  encrypts :bank_account_number_encrypted

  def full_name
    "#{first_name} #{last_name}"
  end

  # The name staff see when choosing or reading a client on time entries and
  # reports: the business name when one is set, otherwise "First Last".
  def display_name
    business_name.to_s.strip.presence || full_name.strip.presence || "Client ##{id}"
  end

  # SQL twin of #display_name, used to sort client pickers and reports. Trims
  # all whitespace (tabs, newlines) the same way Ruby's #strip does.
  DISPLAY_NAME_SQL = "COALESCE(NULLIF(REGEXP_REPLACE(clients.business_name, '^[[:space:]]+|[[:space:]]+$', '', 'g'), ''), " \
                     "TRIM(CONCAT_WS(' ', clients.first_name, clients.last_name)))"

  scope :order_by_display_name, -> { order(Arel.sql("LOWER(#{DISPLAY_NAME_SQL}) ASC"), :id) }

  private

  def system_client_protected
    return unless system_kind_was.present?

    if (changed & PROTECTED_NAME_FIELDS).any?
      errors.add(:base, "#{INTERNAL_NAME} is a system client and can't be renamed")
    end
    errors.add(:base, "#{INTERNAL_NAME} is a system client and can't be archived") if archived_at.present?
  end

  def prevent_system_client_destroy
    return unless system_kind_was.present?

    errors.add(:base, "#{INTERNAL_NAME} is a system client and can't be deleted")
    throw :abort
  end
end
