# frozen_string_literal: true

class OperationTemplate < ApplicationRecord
  RECURRENCE_TYPES = %w[weekly biweekly monthly quarterly custom].freeze
  CATEGORIES = %w[payroll bookkeeping compliance general custom].freeze

  belongs_to :created_by, class_name: "User", optional: true

  has_many :operation_template_tasks, dependent: :destroy
  has_many :client_operation_assignments, dependent: :destroy
  has_many :operation_cycles, dependent: :destroy

  validates :name, presence: true, uniqueness: true
  validates :recurrence_type, inclusion: { in: RECURRENCE_TYPES }
  validates :category, inclusion: { in: CATEGORIES }
  validates :recurrence_interval, numericality: { greater_than: 0, only_integer: true }, allow_nil: true
  validate :custom_recurrence_requires_interval
  validate :cannot_reclassify_payroll_template_for_retired_clients, on: :update

  scope :active, -> { where(is_active: true) }
  scope :ordered, -> { order(:name) }
  scope :payroll, -> { where(category: "payroll") }
  scope :non_payroll, -> { where.not(category: "payroll") }

  def payroll?
    category == "payroll"
  end

  private

  def custom_recurrence_requires_interval
    return unless recurrence_type == "custom" && recurrence_interval.blank?

    errors.add(:recurrence_interval, "is required when recurrence type is custom")
  end

  def cannot_reclassify_payroll_template_for_retired_clients
    return unless category_was == "payroll" && category != "payroll"

    retired_client_ids = ClientPayrollChecklistRetirement.select(:client_id)
    has_retired_references =
      client_operation_assignments.where(client_id: retired_client_ids).exists? ||
      operation_cycles.where(client_id: retired_client_ids).exists?

    return unless has_retired_references

    errors.add(:category, "cannot be changed from payroll while retired clients reference this template")
  end
end
