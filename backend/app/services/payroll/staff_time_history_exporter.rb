# frozen_string_literal: true

module Payroll
  # Staff Time History v1: Tax's recorded staff time, as one manifest and
  # checksummed chunks, for Cornerstone Payroll's Tax time history page
  # (Payroll's docs/STAFF_TIME_HISTORY_IMPORT.md). Every time entry in the
  # range is sent as Tax holds it, whatever its state: pending, denied,
  # unassigned, duration-only, locked, exported, open on the clock, or on
  # Internal – Cornerstone. With it go the entry's work lines (splits), the
  # saved report exports that overlap the range, the tax return and operation
  # task each entry is linked to, and the correction reason Tax recorded for
  # an edit to exported time.
  #
  # Read-only: runs under while_preventing_writes on one snapshot, captures
  # no report export and protects no entries.
  #
  # Contract: docs/PAYROLL_STAFF_TIME_HISTORY_EXPORT.md
  class StaffTimeHistoryExporter
    SCHEMA_VERSION = "1.0"
    SOURCE = "cornerstone_tax"
    LIMITS = { entries: 2_000, exports: 500, practice_references: 2_000 }.freeze
    MAX_CHUNKS = 10_000
    EXPORT_ID = /\A[A-Za-z0-9._:-]{1,128}\z/
    APPROVAL_STATES = %w[approved pending denied none].freeze
    # How TimeEntriesController#audit_metadata_with_correction records the
    # reason given for changing exported time.
    CORRECTION_MARKER = "; correction reason: "
    # What export_row reads; the snapshot, filters, issues, report context and
    # employee list are heavy JSONB the export never uses.
    EXPORT_COLUMNS = %i[id public_id export_type checksum state readiness_status protects_entries start_date end_date
                        generated_at stale_at stale_reason entry_ids summary].freeze

    class InvalidRange < ArgumentError; end

    def initialize(start_date: nil, end_date: nil, export_id: nil, generated_at: nil, limits: {})
      @start_date = parse_date!(start_date, "start_date")
      @end_date = parse_date!(end_date, "end_date")
      raise InvalidRange, "end_date must be on or after start_date" if @start_date && @end_date && @end_date < @start_date
      raise InvalidRange, "export id must match #{EXPORT_ID.source}" unless export_id.nil? || export_id.to_s.match?(EXPORT_ID)

      @export_id = export_id&.to_s
      @generated_at = generated_at
      @limits = LIMITS.merge(limits.to_h.symbolize_keys.slice(*LIMITS.keys))
    end

    # { "manifest" => {...}, "chunks" => [...] }
    def call
      ActiveRecord::Base.while_preventing_writes do
        TimeEntry.consistent_read { build }
      end
    end

    private

    attr_reader :limits

    def build
      generated_at = @generated_at || Time.current
      range = resolve_range
      entries = TimeEntry.where(work_date: range).includes(:work_lines).order(:id).to_a
      entry_ids = TimeEntry.where(work_date: range).select(:id)
      corrections = corrections_for(entry_ids)
      references = references_for(entries, entry_ids)

      entry_rows = entries.map { |entry| CanonicalJson.normalize(entry_row(entry, corrections[entry.id])) }
      export_rows = ReportExport.where("start_date <= ? AND end_date >= ?", range.end, range.begin).select(*EXPORT_COLUMNS).order(:id)
                                .map { |export| CanonicalJson.normalize(export_row(export)) }
      reference_rows = references.map { |row| CanonicalJson.normalize(row) }

      slices = chunk_slices(entry_rows, export_rows, reference_rows)
      export_id = @export_id || default_export_id(range, generated_at, slices)
      chunks = slices.each_with_index.map do |slice, index|
        { "export_id" => export_id, "index" => index }.merge(slice)
      end

      manifest = {
        "schema_version" => SCHEMA_VERSION,
        "source" => SOURCE,
        "export_id" => export_id,
        "generated_at" => CanonicalJson.timestamp(generated_at),
        "range" => { "start" => range.begin.iso8601, "end" => range.end.iso8601 },
        "chunk_count" => chunks.length,
        "chunk_checksums" => chunks.map { |chunk| CanonicalJson.checksum(chunk) },
        "expected" => expected(entry_rows, export_rows, reference_rows),
        "users" => users_for(entries)
      }
      { "manifest" => manifest, "chunks" => chunks }
    end

    def parse_date!(value, name)
      return nil if value.nil? || value == ""
      return value if value.instance_of?(Date)
      raise InvalidRange, "#{name} must be a date (YYYY-MM-DD)" unless value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}\z/)

      Date.iso8601(value)
    rescue Date::Error
      raise InvalidRange, "#{name} must be a date (YYYY-MM-DD)"
    end

    # Without dates, everything Tax has recorded, through today (Guam time).
    def resolve_range
      return @start_date..@end_date if @start_date && @end_date

      today = Time.current.in_time_zone(TimeClockService::BUSINESS_TIMEZONE).to_date
      first, last = TimeEntry.pick(Arel.sql("MIN(work_date)"), Arel.sql("MAX(work_date)"))
      finish = @end_date || [ last, today, @start_date ].compact.max
      start = @start_date || [ first, finish ].compact.min
      start..finish
    end

    def entry_row(entry, correction)
      raise CanonicalJson::Error, "time entry ##{entry.id} has a negative break (#{entry.break_minutes} minutes); correct it in Tax before exporting" if entry.break_minutes&.negative?

      row = {
        "id" => entry.id,
        "work_version" => entry.work_version,
        "user_id" => entry.user_id,
        "work_date" => entry.work_date,
        "clock_in_at" => entry.clock_in_at,
        "clock_out_at" => entry.clock_out_at,
        # The entry's start and end as staff see them (Guam time); a manual
        # entry has these without clock punches, a duration-only one has neither.
        "start_time" => local_time(entry.start_time),
        "end_time" => local_time(entry.end_time),
        "hours" => entry.hours,
        "break_minutes" => entry.break_minutes,
        "entry_method" => entry.entry_method,
        "status" => entry.status,
        "approval_status" => entry.approval_status,
        "overtime_status" => entry.overtime_status,
        "client_id" => entry.client_id,
        "category_id" => entry.service_type_id,
        "task_id" => entry.service_task_id,
        "tax_return_id" => entry.tax_return_id,
        "period_type" => entry.period_type,
        "period_start" => entry.period_start,
        "locked_at" => entry.locked_at,
        "updated_at" => entry.updated_at,
        "allocations" => entry.work_lines.map { |line| allocation_row(line) }
      }
      correction ? row.merge("correction" => correction) : row
    end

    def allocation_row(line)
      {
        "id" => line.id,
        "position" => line.position,
        "hours" => line.hours,
        "client_id" => line.client_id,
        "category_id" => line.service_type_id,
        "task_id" => line.service_task_id,
        "period_type" => line.period_type,
        "period_start" => line.period_start
      }
    end

    def local_time(value)
      value&.in_time_zone(TimeClockService::BUSINESS_TIMEZONE)&.strftime("%H:%M")
    end

    def export_row(export)
      {
        "public_id" => export.public_id,
        "export_type" => export.export_type,
        "checksum" => export.checksum,
        "state" => export.state,
        "readiness_status" => export.readiness_status,
        "protects_entries" => export.protects_entries,
        "start_date" => export.start_date,
        "end_date" => export.end_date,
        "generated_at" => export.generated_at,
        "stale_at" => export.stale_at,
        "stale_reason" => export.stale_reason,
        "entry_ids" => Array(export.entry_ids),
        "summary" => export.summary.is_a?(Hash) ? export.summary : {}
      }
    end

    # The newest correction reason recorded for each entry's edits, with who
    # gave it and when.
    def corrections_for(entry_ids)
      logs = AuditLog.where(auditable_type: "TimeEntry", auditable_id: entry_ids, action: "updated")
                     .where("metadata LIKE ?", "%#{AuditLog.sanitize_sql_like(CORRECTION_MARKER)}%")
                     .select(:id, :auditable_id, :user_id, :metadata, :created_at)
                     .order(:auditable_id, :created_at, :id).to_a
      emails = User.where(id: logs.filter_map(&:user_id).uniq).pluck(:id, :email).to_h
      logs.group_by(&:auditable_id).transform_values do |entry_logs|
        log = entry_logs.last
        {
          "reason" => log.metadata.split(CORRECTION_MARKER, 2).last.strip,
          "authorized_by" => log.user_id && (emails[log.user_id] || "Tax user ##{log.user_id}"),
          "authorized_at" => CanonicalJson.timestamp(log.created_at)
        }
      end
    end

    def references_for(entries, entry_ids)
      returns = TaxReturn.where(id: entries.filter_map(&:tax_return_id).uniq).includes(:client).index_by(&:id)
      tax_returns = entries.select(&:tax_return_id).map do |entry|
        tax_return = returns[entry.tax_return_id]
        { "kind" => "tax_return", "id" => entry.tax_return_id, "entry_id" => entry.id,
          "label" => tax_return && return_label(tax_return), "status" => tax_return&.filing_status }.compact
      end
      tasks = OperationTask.where(linked_time_entry_id: entry_ids).order(:linked_time_entry_id, :id).map do |task|
        { "kind" => "operation_task", "id" => task.id, "entry_id" => task.linked_time_entry_id, "client_id" => task.client_id,
          "label" => task.title.to_s.strip.presence, "status" => task.status }.compact
      end
      (tax_returns + tasks).sort_by { |row| [ row["entry_id"], row["kind"], row["id"] ] }
    end

    def return_label(tax_return)
      "#{tax_return.tax_year} #{tax_return.return_type.to_s.humanize.downcase} return · #{tax_return.client&.display_name}".strip
    end

    # Entries fill chunks in id order, each with its practice references; a
    # chunk ends at the entry or reference limit. Saved exports go in the
    # first chunks (Payroll applies a chunk's exports before its entries).
    def chunk_slices(entry_rows, export_rows, reference_rows)
      references_by_entry = reference_rows.group_by { |row| row["entry_id"] }
      slices = []
      current = new_slice
      entry_rows.each do |entry|
        refs = references_by_entry.fetch(entry["id"], [])
        if current["entries"].any? &&
           (current["entries"].length >= limits[:entries] || current["practice_references"].length + refs.length > limits[:practice_references])
          slices << current
          current = new_slice
        end
        current["entries"] << entry
        current["practice_references"].concat(refs)
      end
      slices << current
      export_rows.each_slice(limits[:exports]).with_index do |rows, index|
        slices << new_slice if index >= slices.length
        slices[index]["exports"] = rows
      end
      raise InvalidRange, "the export would need more than #{MAX_CHUNKS} chunks; choose a shorter date range" if slices.length > MAX_CHUNKS

      slices
    end

    def new_slice
      { "entries" => [], "exports" => [], "practice_references" => [] }
    end

    # Names this export: when it was generated and a digest of what it holds.
    def default_export_id(range, generated_at, slices)
      digest = CanonicalJson.checksum("range" => [ range.begin.iso8601, range.end.iso8601 ], "chunks" => slices)
      "tax-sth-#{generated_at.utc.strftime('%Y%m%dT%H%M%SZ')}-#{digest.first(12)}"
    end

    def expected(entry_rows, export_rows, reference_rows)
      by_status = Hash.new(0).merge(APPROVAL_STATES.index_with(0))
      entry_rows.each { |row| by_status[row["approval_status"].presence || "none"] += 1 }
      {
        "entries" => entry_rows.length,
        "allocations" => entry_rows.sum { |row| row["allocations"].length },
        "exports" => export_rows.length,
        "practice_references" => reference_rows.length,
        # Payroll's StaffTimeHistory.minutes_for, entry by entry.
        "recorded_minutes" => entry_rows.sum { |row| (BigDecimal(row["hours"].to_s) * 60).round.to_i },
        "by_approval_status" => by_status
      }
    end

    # Tax users with time in the export, with their role as of now.
    def users_for(entries)
      User.where(id: entries.filter_map(&:user_id).uniq).order(:id).pluck(:id, :role, :email)
          .map { |id, role, email| CanonicalJson.normalize("id" => id, "role" => role, "email" => email) }
    end
  end
end
