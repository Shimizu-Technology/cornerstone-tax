# frozen_string_literal: true

require "digest"
require "json"

class PayrollChecklistRetirementService
  VALID_DISPOSITIONS = %w[completed_in_tax transferred_to_c03].freeze

  Result = Struct.new(
    :success,
    :retirement,
    :errors,
    :unaccounted_steps,
    :idempotent_replay,
    :conflict,
    :code,
    :http_status,
    keyword_init: true
  ) do
    def success? = !!success
    def idempotent_replay? = !!idempotent_replay
    def conflict? = !!conflict
  end

  def self.preflight(client)
    retirement = ClientPayrollChecklistRetirement.includes(:retired_by).find_by(client_id: client.id)
    active_assignments_count = client.client_operation_assignments
      .joins(:operation_template)
      .where(assignment_status: "active", operation_templates: { category: "payroll" })
      .count
    historical_cycles_count = client.operation_cycles
      .joins(:operation_template)
      .where(operation_templates: { category: "payroll" })
      .count

    open_cycles = client.operation_cycles
      .joins(:operation_template)
      .includes(:operation_template, operation_tasks: [ :assigned_to, :completed_by, :operation_template_task ])
      .where(status: "active", operation_templates: { category: "payroll" })
      .order(:period_start, :id)

    serialized_open_cycles = open_cycles.map do |cycle|
      tasks = cycle.operation_tasks.sort_by { |task| [ task.position, task.id ] }
      outstanding_tasks = tasks.reject(&:done?)

      {
        id: cycle.id,
        cycle_label: cycle.cycle_label,
        operation_template_name: cycle.operation_template&.name,
        period_start: cycle.period_start.iso8601,
        period_end: cycle.period_end.iso8601,
        pay_date: cycle.pay_date&.iso8601,
        status: cycle.status,
        done_count: tasks.count(&:done?),
        total_count: tasks.size,
        outstanding_count: outstanding_tasks.size,
        tasks: tasks.map do |task|
          mapping = ClientPayrollChecklistRetirement.c03_mapping_for_title(task.title)
          {
            id: task.id,
            title: task.title,
            position: task.position,
            status: task.status,
            done: task.done?,
            assigned_to: task.assigned_to ? { id: task.assigned_to.id, name: task.assigned_to.full_name } : nil,
            notes: task.notes,
            proof_url: task.proof_url,
            evidence_note: task.evidence_note,
            c03_step_key: mapping[:c03_step_key],
            c03_label: mapping[:c03_label]
          }
        end
      }
    end

    outstanding_steps_count = serialized_open_cycles.sum { |cycle| cycle[:outstanding_count] }

    {
      client_id: client.id,
      client_name: client.display_name,
      status: retirement ? "retired" : "pending",
      payroll_run_board_url: retirement ? retirement.resolved_payroll_run_board_url : ClientPayrollChecklistRetirement.default_payroll_run_board_url,
      payroll_run_board_label: ClientPayrollChecklistRetirement::PAYROLL_RUN_BOARD_DESTINATION_LABEL,
      active_payroll_assignments_count: active_assignments_count,
      historical_payroll_cycles_count: historical_cycles_count,
      open_payroll_cycles: serialized_open_cycles,
      outstanding_steps_count: outstanding_steps_count,
      ready_without_step_dispositions: outstanding_steps_count.zero?,
      retirement: retirement&.as_summary_json
    }
  end

  def initialize(
    client:,
    retired_by:,
    c03_verified_at:,
    c03_verified_by:,
    c03_verification_reference:,
    step_dispositions: [],
    payroll_company_id: nil,
    payroll_run_board_url: nil,
    notes: nil,
    idempotency_key: nil
  )
    @client = client
    @retired_by = retired_by
    @raw_c03_verified_at = c03_verified_at
    @c03_verified_by = c03_verified_by.to_s.strip
    @c03_verification_reference = c03_verification_reference.to_s.strip
    @raw_step_dispositions = Array(step_dispositions)
    @payroll_company_id = payroll_company_id.to_s.strip.presence
    @payroll_run_board_url = payroll_run_board_url.to_s.strip.presence
    @notes = notes.to_s.strip.presence
    @idempotency_key = idempotency_key.to_s.strip.presence
  end

  def call
    parsed_verified_at = parse_timestamp(@raw_c03_verified_at)
    normalized_dispositions = normalize_step_dispositions(@raw_step_dispositions)
    fingerprint = @idempotency_key.present? ? compute_fingerprint(parsed_verified_at, normalized_dispositions) : nil

    ActiveRecord::Base.transaction do
      @client.lock!

      existing = ClientPayrollChecklistRetirement.includes(:retired_by).find_by(client_id: @client.id)
      if existing
        return handle_existing_retirement(existing, fingerprint)
      end

      validation_errors = validate_verification_inputs(parsed_verified_at)
      if validation_errors.any?
        return failure(errors: validation_errors, code: "invalid_retirement_request", http_status: :unprocessable_entity)
      end

      open_cycles = OperationCycle
        .joins(:operation_template)
        .includes(:operation_template, operation_tasks: [ :assigned_to, :completed_by, :operation_template_task ])
        .where(client_id: @client.id, status: "active", operation_templates: { category: "payroll" })
        .order(:period_start, :id)
        .lock("FOR UPDATE OF operation_cycles")
        .to_a

      disposition_check = validate_open_cycle_dispositions(open_cycles, normalized_dispositions)
      if disposition_check[:errors].any?
        return failure(
          errors: disposition_check[:errors],
          unaccounted_steps: disposition_check[:unaccounted_steps],
          code: "open_payroll_steps_unaccounted",
          http_status: :unprocessable_entity
        )
      end

      retired_at = Time.current
      dispositions_by_task_id = disposition_check[:by_task_id]
      open_cycles_disposition = apply_open_cycle_dispositions!(open_cycles, dispositions_by_task_id, retired_at)

      pause_payroll_assignments!(retired_at)

      retirement = ClientPayrollChecklistRetirement.create!(
        client: @client,
        retired_by: @retired_by,
        retired_at: retired_at,
        c03_verified_at: parsed_verified_at,
        c03_verified_by: @c03_verified_by,
        c03_verification_reference: @c03_verification_reference,
        payroll_company_id: @payroll_company_id,
        payroll_run_board_url: @payroll_run_board_url,
        open_cycles_disposition: open_cycles_disposition,
        notes: @notes,
        idempotency_key: @idempotency_key,
        request_fingerprint: fingerprint
      )

      AuditLog.log(
        auditable: @client,
        action: "updated",
        user: @retired_by,
        changes_made: {
          payroll_checklist_status: { from: "active", to: "retired" },
          c03_verification_reference: { from: nil, to: @c03_verification_reference },
          open_cycles_accounted: { from: open_cycles.size, to: 0 }
        },
        metadata: "Retired Tax payroll checklist (C-03 ref: #{@c03_verification_reference})"
      )

      Result.new(
        success: true,
        retirement: retirement,
        errors: [],
        unaccounted_steps: [],
        idempotent_replay: false,
        conflict: false,
        code: nil,
        http_status: :created
      )
    end
  rescue ActiveRecord::RecordNotUnique
    existing = ClientPayrollChecklistRetirement.includes(:retired_by).find_by(client_id: @client.id)
    return handle_existing_retirement(existing, fingerprint) if existing

    raise
  rescue ActiveRecord::RecordInvalid => e
    failure(
      errors: e.record.errors.full_messages,
      code: "retirement_validation_failed",
      http_status: :unprocessable_entity
    )
  end

  private

  def handle_existing_retirement(existing, fingerprint)
    if @idempotency_key.present? &&
       existing.idempotency_key.present? &&
       existing.idempotency_key == @idempotency_key &&
       existing.request_fingerprint == fingerprint
      return Result.new(
        success: true,
        retirement: existing,
        errors: [],
        unaccounted_steps: [],
        idempotent_replay: true,
        conflict: false,
        code: nil,
        http_status: :ok
      )
    end

    Result.new(
      success: false,
      retirement: existing,
      errors: [ "Payroll checklist is already retired for this client" ],
      unaccounted_steps: [],
      idempotent_replay: false,
      conflict: true,
      code: "payroll_checklist_already_retired",
      http_status: :conflict
    )
  end

  def parse_timestamp(raw)
    return nil if raw.blank?
    return raw.in_time_zone if raw.is_a?(Time) || raw.is_a?(ActiveSupport::TimeWithZone)
    return raw.to_time.in_time_zone if raw.is_a?(Date)

    Time.zone.parse(raw.to_s)
  rescue ArgumentError, TypeError
    nil
  end

  def normalize_step_dispositions(items)
    items.map do |raw|
      hash = raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : raw.to_h
      hash = hash.transform_keys(&:to_s)
      {
        operation_task_id: hash["operation_task_id"].to_i,
        disposition: hash["disposition"].to_s.strip,
        owner: hash["owner"].to_s.strip,
        proof: hash["proof"].to_s.strip,
        note: hash["note"].to_s.strip.presence
      }
    end
  end

  def compute_fingerprint(parsed_verified_at, normalized_dispositions)
    canonical = {
      client_id: @client.id,
      c03_verified_at: parsed_verified_at&.utc&.iso8601 || @raw_c03_verified_at.to_s.strip,
      c03_verified_by: @c03_verified_by,
      c03_verification_reference: @c03_verification_reference,
      payroll_company_id: @payroll_company_id,
      payroll_run_board_url: @payroll_run_board_url,
      notes: @notes,
      step_dispositions: normalized_dispositions.sort_by { |entry| entry[:operation_task_id] }
    }
    Digest::SHA256.hexdigest(JSON.generate(canonical))
  end

  def validate_verification_inputs(parsed_verified_at)
    errors = []
    errors << "C-03 verification timestamp is required and must be a valid date/time" if parsed_verified_at.blank?
    errors << "C-03 verified_by is required" if @c03_verified_by.blank?
    errors << "C-03 verification reference is required" if @c03_verification_reference.blank?
    if @payroll_run_board_url.present? && !ClientPayrollChecklistRetirement.safe_http_url?(@payroll_run_board_url)
      errors << "Payroll Run Board URL must be a valid https URL"
    end
    errors
  end

  def validate_open_cycle_dispositions(open_cycles, normalized_dispositions)
    errors = []
    unaccounted_steps = []

    unfinished_tasks = open_cycles.flat_map do |cycle|
      cycle.operation_tasks.sort_by { |task| [ task.position, task.id ] }.reject(&:done?)
    end
    unfinished_by_id = unfinished_tasks.index_by(&:id)

    by_task_id = {}
    normalized_dispositions.each do |entry|
      task_id = entry[:operation_task_id]
      if task_id <= 0 || !unfinished_by_id.key?(task_id)
        errors << "Step disposition references unknown or already completed task ##{task_id}"
        next
      end
      if by_task_id.key?(task_id)
        errors << "Duplicate step disposition provided for task ##{task_id}"
        next
      end
      by_task_id[task_id] = entry
    end

    unfinished_tasks.each do |task|
      entry = by_task_id[task.id]
      if entry.nil?
        unaccounted_steps << {
          operation_cycle_id: task.operation_cycle_id,
          operation_task_id: task.id,
          title: task.title,
          reason: "disposition required"
        }
        next
      end

      step_errors = []
      unless VALID_DISPOSITIONS.include?(entry[:disposition])
        step_errors << "disposition must be one of #{VALID_DISPOSITIONS.join(', ')}"
      end
      step_errors << "owner is required" if entry[:owner].blank?
      step_errors << "proof is required" if entry[:proof].blank?

      if step_errors.any?
        unaccounted_steps << {
          operation_cycle_id: task.operation_cycle_id,
          operation_task_id: task.id,
          title: task.title,
          reason: step_errors.join("; ")
        }
      end
    end

    if unaccounted_steps.any?
      errors << "All open payroll cycles and unfinished steps must be accounted for with owner and proof before retiring"
    end

    { errors: errors, unaccounted_steps: unaccounted_steps, by_task_id: by_task_id }
  end

  def apply_open_cycle_dispositions!(open_cycles, dispositions_by_task_id, retired_at)
    open_cycles.map do |cycle|
      tasks = cycle.operation_tasks.sort_by { |task| [ task.position, task.id ] }
      step_records = []

      tasks.each do |task|
        next if task.done?

        disp = dispositions_by_task_id.fetch(task.id)
        previous_status = task.status
        mapping = ClientPayrollChecklistRetirement.c03_mapping_for_title(task.title)

        if disp[:disposition] == "completed_in_tax"
          handoff_note = "Closed at C-03 handoff (owner: #{disp[:owner]}, proof: #{disp[:proof]})"
          handoff_note = "#{handoff_note} — #{disp[:note]}" if disp[:note].present?

          task.assign_attributes(
            status: "done",
            completed_at: retired_at,
            completed_by: @retired_by,
            evidence_note: task.evidence_note.presence || disp[:proof],
            notes: [ task.notes.presence, handoff_note ].compact.join("\n")
          )
          task.save!
        end

        step_records << {
          "operation_task_id" => task.id,
          "title" => task.title,
          "position" => task.position,
          "previous_status" => previous_status,
          "disposition" => disp[:disposition],
          "c03_step_key" => mapping[:c03_step_key],
          "c03_label" => mapping[:c03_label],
          "owner" => disp[:owner],
          "proof" => disp[:proof],
          "note" => disp[:note]
        }
      end

      all_done = tasks.all?(&:done?)
      final_status = all_done ? "completed" : "cancelled"
      previous_cycle_status = cycle.status
      cycle.update!(status: final_status)

      {
        "operation_cycle_id" => cycle.id,
        "cycle_label" => cycle.cycle_label,
        "period_start" => cycle.period_start.iso8601,
        "period_end" => cycle.period_end.iso8601,
        "previous_status" => previous_cycle_status,
        "final_status" => final_status,
        "steps" => step_records
      }
    end
  end

  def pause_payroll_assignments!(retired_at)
    retired_date = retired_at.to_date

    ClientOperationAssignment
      .joins(:operation_template)
      .where(client_id: @client.id, operation_templates: { category: "payroll" })
      .lock("FOR UPDATE OF client_operation_assignments")
      .each do |assignment|
        attrs = {
          assignment_status: "paused",
          auto_generate: false
        }
        if assignment.starts_on.blank? || retired_date >= assignment.starts_on
          attrs[:ends_on] = [ assignment.ends_on, retired_date ].compact.min
        end
        assignment.update!(attrs)
      end
  end

  def failure(errors:, code:, http_status:, unaccounted_steps: [])
    Result.new(
      success: false,
      retirement: nil,
      errors: Array(errors),
      unaccounted_steps: unaccounted_steps,
      idempotent_replay: false,
      conflict: http_status == :conflict,
      code: code,
      http_status: http_status
    )
  end
end
