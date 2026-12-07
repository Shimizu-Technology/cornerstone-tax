# frozen_string_literal: true

require "uri"

class ClientPayrollChecklistRetirement < ApplicationRecord
  RETIRED_ERROR_MESSAGE = "Payroll checklist has been retired for this client; manage payroll runs in Cornerstone Payroll Run Board"
  PAYROLL_RUN_BOARD_DESTINATION_LABEL = "Cornerstone Payroll → Client Inbox → Payroll Run Board"

  STEP_CROSSWALK = {
    "get_hours" => {
      c03_step_key: "pre_commit_intake",
      c03_label: "Pre-commit hours intake (C-03)"
    },
    "get_hours_from_client" => {
      c03_step_key: "pre_commit_intake",
      c03_label: "Pre-commit hours intake (C-03)"
    },
    "calc_payroll" => {
      c03_step_key: "pre_commit_calc_approve_commit",
      c03_label: "Calculate, approve & commit (C-03)"
    },
    "calculate_payroll" => {
      c03_step_key: "pre_commit_calc_approve_commit",
      c03_label: "Calculate, approve & commit (C-03)"
    },
    "prep_fit_grt" => {
      c03_step_key: "prep_tax_checks",
      c03_label: "Prepare FIT/GRT checks (prep_tax_checks)"
    },
    "prepare_fit_grt_checks" => {
      c03_step_key: "prep_tax_checks",
      c03_label: "Prepare FIT/GRT checks (prep_tax_checks)"
    },
    "drop_fit_grt" => {
      c03_step_key: "drop_tax_checks",
      c03_label: "Drop FIT/GRT checks (drop_tax_checks)"
    },
    "drop_fit_grt_checks_treasurer_of_guam" => {
      c03_step_key: "drop_tax_checks",
      c03_label: "Drop FIT/GRT checks (drop_tax_checks)"
    },
    "prep_payroll_checks" => {
      c03_step_key: "prep_payroll_checks",
      c03_label: "Prepare payroll checks (prep_payroll_checks)"
    },
    "prepare_payroll_checks" => {
      c03_step_key: "prep_payroll_checks",
      c03_label: "Prepare payroll checks (prep_payroll_checks)"
    },
    "deliver_payroll_checks" => {
      c03_step_key: "deliver_payroll_checks",
      c03_label: "Deliver payroll checks to client (deliver_payroll_checks)"
    },
    "deliver_payroll_checks_to_client" => {
      c03_step_key: "deliver_payroll_checks",
      c03_label: "Deliver payroll checks to client (deliver_payroll_checks)"
    }
  }.freeze

  # Default-off rollout gate. Only the retirement UI and the retirement endpoints
  # (PayrollChecklistRetirementsController) depend on it; the write fences for
  # already-retired clients stay active regardless of the flag.
  def self.feature_enabled?
    ENV["PAYROLL_CHECKLIST_RETIREMENT_ENABLED"].to_s.strip.downcase == "true"
  end

  belongs_to :client
  belongs_to :retired_by, class_name: "User", optional: true

  validates :client_id, presence: true, uniqueness: true
  validates :retired_at, presence: true
  validates :c03_verified_at, presence: true
  validates :c03_verified_by, presence: true
  validates :c03_verification_reference, presence: true
  validate :payroll_run_board_url_must_be_safe_http_url
  validate :idempotency_fields_paired
  validate :immutable_once_recorded, on: :update

  before_destroy :prevent_destroy_once_recorded

  def self.c03_mapping_for_title(title)
    key = title.to_s.parameterize(separator: "_")
    STEP_CROSSWALK[key] || {
      c03_step_key: "c03_payroll_run_board",
      c03_label: "Payroll Run Board fulfillment (C-03)"
    }
  end

  def self.default_payroll_run_board_url(payroll_company_id: nil)
    base = ENV["PAYROLL_APP_BASE_URL"].to_s.strip.sub(%r{/+\z}, "")
    return nil if base.blank?
    return nil unless safe_http_url?(base)

    path = "#{base}/app/client-inbox"
    company_id = payroll_company_id.to_s.strip
    return path if company_id.blank?

    "#{path}?client=#{URI.encode_www_form_component(company_id)}"
  end

  def self.safe_http_url?(raw)
    return false if raw.blank?

    uri = URI.parse(raw.to_s.strip)
    return false unless uri.is_a?(URI::HTTP)
    return true if uri.scheme == "https" && uri.host.present?

    if !Rails.env.production? && uri.scheme == "http" && %w[localhost 127.0.0.1].include?(uri.host)
      return true
    end

    false
  rescue URI::InvalidURIError
    false
  end

  def resolved_payroll_run_board_url
    explicit = payroll_run_board_url.to_s.strip
    return explicit if explicit.present? && self.class.safe_http_url?(explicit)

    self.class.default_payroll_run_board_url(payroll_company_id: payroll_company_id)
  end

  def disposition_for_cycle(cycle_id)
    Array(open_cycles_disposition).find { |entry| entry["operation_cycle_id"].to_i == cycle_id.to_i }
  end

  def disposition_for_task(task_id)
    Array(open_cycles_disposition).each do |cycle_entry|
      step = Array(cycle_entry["steps"]).find { |entry| entry["operation_task_id"].to_i == task_id.to_i }
      return step if step.present?
    end
    nil
  end

  def as_summary_json
    cycles = Array(open_cycles_disposition)
    steps = cycles.flat_map { |cycle| Array(cycle["steps"]) }

    {
      id: id,
      client_id: client_id,
      retired_at: retired_at.iso8601,
      retired_by: retired_by ? { id: retired_by.id, name: retired_by.full_name } : nil,
      c03_verified_at: c03_verified_at.iso8601,
      c03_verified_by: c03_verified_by,
      c03_verification_reference: c03_verification_reference,
      payroll_company_id: payroll_company_id,
      payroll_run_board_url: resolved_payroll_run_board_url,
      payroll_run_board_label: PAYROLL_RUN_BOARD_DESTINATION_LABEL,
      notes: notes,
      open_cycles_disposition: cycles,
      open_cycles_accounted_count: cycles.size,
      transferred_steps_count: steps.count { |step| step["disposition"] == "transferred_to_c03" },
      completed_at_handoff_steps_count: steps.count { |step| step["disposition"] == "completed_in_tax" }
    }
  end

  private

  def payroll_run_board_url_must_be_safe_http_url
    return if payroll_run_board_url.blank?
    return if self.class.safe_http_url?(payroll_run_board_url)

    errors.add(:payroll_run_board_url, "must be a valid https URL")
  end

  def idempotency_fields_paired
    return if idempotency_key.blank? == request_fingerprint.blank?

    errors.add(:idempotency_key, "must include a request fingerprint")
  end

  def immutable_once_recorded
    errors.add(:base, "Payroll checklist retirement record is immutable once recorded")
  end

  def prevent_destroy_once_recorded
    errors.add(:base, "Payroll checklist retirement record cannot be deleted")
    throw :abort
  end
end
