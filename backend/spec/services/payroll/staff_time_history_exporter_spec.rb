# frozen_string_literal: true

require "rails_helper"

RSpec.describe Payroll::StaffTimeHistoryExporter do
  include ActiveSupport::Testing::TimeHelpers

  let(:tz) { ActiveSupport::TimeZone[TimeClockService::BUSINESS_TIMEZONE] }
  let(:monday) { Date.new(2026, 3, 2) }
  let(:alice) { create(:user, :employee, email: "alice@example.test") }
  let(:bob) { create(:user, :admin, email: "bob@example.test") }
  let!(:internal) { Client.ensure_internal! }
  let(:alpha) { Client.create!(first_name: "A", last_name: "A", client_type: "business", business_name: "Alpha Co") }
  let(:beta) { Client.create!(first_name: "B", last_name: "B", client_type: "business", business_name: "Beta Co") }
  let(:bookkeeping) { ServiceType.create!(name: "Bookkeeping") }
  let(:bank_rec) { ServiceTask.create!(service_type: bookkeeping, name: "Bank reconciliation") }
  let(:office) { ServiceType.create!(name: "Office & errands", internal: true) }
  let(:range) { { start_date: monday.iso8601, end_date: (monday + 13).iso8601 } }

  def entry(user, date, from, to, lines: nil, **attrs)
    record = TimeEntry.new({ user: user, work_date: date, entry_method: "manual", approval_status: "approved",
                             start_time: tz.parse("#{date} #{from}"), end_time: tz.parse("#{date} #{to}") }.merge(attrs))
    record.work_lines_input = lines if lines
    record.save!
    record
  end

  def operation_task_for(time_entry, client:, title:)
    template = OperationTemplate.create!(name: "History #{SecureRandom.hex(4)}", category: "general", recurrence_type: "monthly", created_by: bob)
    template_task = template.operation_template_tasks.create!(title: title, position: 1)
    cycle = OperationCycle.create!(client: client, operation_template: template, period_start: monday.beginning_of_month,
                                   period_end: monday.end_of_month, cycle_label: "March", generation_mode: "manual", status: "active", generated_by: bob)
    OperationTask.create!(operation_cycle: cycle, operation_template_task: template_task, client: client, title: title, position: 1,
                          status: "done", linked_time_entry_id: time_entry.id)
  end

  def export(**options)
    described_class.new(**range, **options).call
  end

  def entries_of(payload)
    payload["chunks"].flat_map { |chunk| chunk["entries"] }
  end

  def entry_row(payload, record)
    entries_of(payload).find { |row| row["id"] == record.id }
  end

  describe "a history with every kind of entry" do
    let!(:tax_return) { TaxReturn.create!(client: alpha, tax_year: 2025) }
    let!(:split) do
      entry(alice, monday, "08:00", "12:00", tax_return: tax_return, lines: [
        { client_id: alpha.id, service_type_id: bookkeeping.id, service_task_id: bank_rec.id, period_type: "month", period_start: "2026-02-01", minutes: 150 },
        { client_id: internal.id, service_type_id: office.id, minutes: 30 },
        { client_id: nil, minutes: 60 }
      ])
    end
    let!(:pending) { entry(alice, monday + 1, "09:00", "11:00", approval_status: "pending", client: beta) }
    let!(:denied) { entry(alice, monday + 1, "13:00", "13:45", approval_status: "denied", overtime_status: "denied", client: beta) }
    let!(:unassigned) { entry(bob, monday + 2, "09:00", "10:00", approval_status: nil, entry_method: "clock", client: nil) }
    let!(:internal_time) { entry(bob, monday + 2, "10:00", "11:30", client: internal, service_type: office) }
    let!(:duration_only) do
      record = TimeEntry.new(user: alice, work_date: monday + 3, entry_method: "manual", approval_status: "pending", hours: 1.75)
      record.work_lines_input = [ { client_id: alpha.id, service_type_id: bookkeeping.id, minutes: 60 }, { client_id: beta.id, minutes: 45 } ]
      record.save!
      record
    end
    let!(:locked) { entry(bob, monday + 4, "08:00", "16:00", client: alpha, locked_at: Time.utc(2026, 3, 10, 1, 0, 0)) }
    let!(:open_clock) do
      TimeEntry.create!(user: bob, work_date: monday + 7, entry_method: "clock", status: "clocked_in", hours: 0,
                        start_time: tz.parse("#{monday + 7} 09:00"), clock_in_at: tz.parse("#{monday + 7} 09:00"))
    end
    let!(:outside) { entry(alice, monday + 30, "09:00", "10:00", client: alpha) }
    let!(:corrected) { entry(alice, monday + 8, "09:00", "12:00", client: alpha) }
    let!(:saved_export) do
      ReportExport.create!(export_type: "payroll_time_summary", readiness_status: "complete", start_date: monday, end_date: monday + 13,
                           checksum: "c" * 64, generated_at: Time.utc(2026, 3, 16, 0, 0, 0), last_downloaded_at: Time.utc(2026, 3, 16, 0, 0, 0),
                           protects_entries: true, entry_ids: [ split.id, corrected.id, 999_999 ], summary: { "total_hours" => 6.0, "rate" => 0.5 })
    end
    let!(:old_export) do
      ReportExport.create!(export_type: "payroll_hours_pdf", readiness_status: "draft", start_date: monday - 30, end_date: monday - 20,
                           checksum: "d" * 64, generated_at: Time.utc(2026, 2, 1), last_downloaded_at: Time.utc(2026, 2, 1), entry_ids: [])
    end
    let!(:linked_task) { operation_task_for(split, client: beta, title: "Payroll cycle · March") }

    before do
      # An edit to exported time, the way TimeEntriesController#update records it.
      corrected.update!(end_time: tz.parse("#{corrected.work_date} 12:30"))
      AuditLog.log(auditable: corrected, action: "updated", user: bob, metadata: "3.5h on #{corrected.work_date}")
      AuditLog.log(auditable: corrected, action: "updated", user: bob,
                   metadata: "3.5h on #{corrected.work_date}; correction reason: Client called: lunch wasn't taken")
      ReportExport.invalidate_for_entry!(entry_id: corrected.id, changed_by: bob, correction_reason: "Client called: lunch wasn't taken")
    end

    it "sends every entry in the range as Tax holds it, with its splits, and nothing outside the range" do
      payload = export
      ids = entries_of(payload).map { |row| row["id"] }

      expect(ids).to eq([ split, pending, denied, unassigned, internal_time, duration_only, locked, open_clock, corrected ].map(&:id))
      expect(ids).not_to include(outside.id)

      split_row = entry_row(payload, split)
      expect(split_row).to include("user_id" => alice.id, "work_date" => monday.iso8601, "hours" => 4, "entry_method" => "manual",
                                   "status" => "completed", "approval_status" => "approved", "tax_return_id" => tax_return.id,
                                   "client_id" => alpha.id, "category_id" => bookkeeping.id, "task_id" => bank_rec.id,
                                   "work_version" => split.reload.work_version, "start_time" => "08:00", "end_time" => "12:00",
                                   "clock_in_at" => nil, "locked_at" => nil, "updated_at" => split.updated_at.utc.iso8601)
      expect(split_row["allocations"]).to eq(split.work_lines.map do |line|
        { "id" => line.id, "position" => line.position, "hours" => line.hours.frac.zero? ? line.hours.to_i : line.hours.to_f, "client_id" => line.client_id,
          "category_id" => line.service_type_id, "task_id" => line.service_task_id, "period_type" => line.period_type,
          "period_start" => line.period_start&.iso8601 }
      end)
      expect(split_row["allocations"].map { |line| line["hours"] }).to eq([ 2.5, 0.5, 1 ])
      expect(split_row["allocations"].first).to include("period_type" => "month", "period_start" => "2026-02-01")
      expect(split_row).not_to have_key("correction")
    end

    it "keeps pending, denied, unassigned, duration-only, locked, open and Internal – Cornerstone entries as they are" do
      payload = export

      expect(entry_row(payload, pending)).to include("approval_status" => "pending", "client_id" => beta.id, "hours" => 2)
      expect(entry_row(payload, denied)).to include("approval_status" => "denied", "overtime_status" => "denied", "hours" => 0.75)
      expect(entry_row(payload, unassigned)).to include("approval_status" => nil, "client_id" => nil, "entry_method" => "clock")
      expect(entry_row(payload, unassigned)["allocations"].sole).to include("client_id" => nil, "hours" => 1)
      expect(entry_row(payload, internal_time)).to include("client_id" => internal.id, "category_id" => office.id, "hours" => 1.5)
      expect(entry_row(payload, duration_only)).to include("start_time" => nil, "end_time" => nil, "clock_in_at" => nil, "hours" => 1.75)
      expect(entry_row(payload, duration_only)["allocations"].map { |line| [ line["client_id"], line["hours"] ] }).to eq([ [ alpha.id, 1 ], [ beta.id, 0.75 ] ])
      expect(entry_row(payload, locked)).to include("locked_at" => "2026-03-10T01:00:00Z", "hours" => 8)
      expect(entry_row(payload, open_clock)).to include("status" => "clocked_in", "hours" => 0, "clock_in_at" => open_clock.clock_in_at.utc.iso8601,
                                                        "clock_out_at" => nil, "allocations" => [])
    end

    it "carries the newest correction reason Tax recorded for an edit to exported time" do
      row = entry_row(export, corrected)
      log = AuditLog.where(auditable: corrected).order(:id).last

      expect(row["correction"]).to eq("reason" => "Client called: lunch wasn't taken", "authorized_by" => "bob@example.test",
                                      "authorized_at" => log.created_at.utc.iso8601)
      expect(row["work_version"]).to eq(corrected.reload.work_version)
      expect(row["hours"]).to eq(3.5)
    end

    it "lists the saved exports that overlap the range, stale ones included, with the entries they cover" do
      exports = export["chunks"].flat_map { |chunk| chunk["exports"] }

      expect(exports.map { |row| row["public_id"] }).to eq([ saved_export.public_id ])
      expect(exports.sole).to eq(
        "public_id" => saved_export.public_id, "export_type" => "payroll_time_summary", "checksum" => "c" * 64, "state" => "stale",
        "readiness_status" => "complete", "protects_entries" => true, "start_date" => monday.iso8601, "end_date" => (monday + 13).iso8601,
        "generated_at" => "2026-03-16T00:00:00Z", "stale_at" => saved_export.reload.stale_at.utc.iso8601,
        "stale_reason" => saved_export.stale_reason, "entry_ids" => [ split.id, corrected.id, 999_999 ],
        "summary" => { "total_hours" => 6, "rate" => 0.5 }
      )
      expect(saved_export.stale_reason).to include("Client called")
    end

    it "references each entry's tax return and the operation task linked to it" do
      references = export["chunks"].flat_map { |chunk| chunk["practice_references"] }

      expect(references).to eq([
        { "kind" => "operation_task", "id" => linked_task.id, "entry_id" => split.id, "client_id" => beta.id,
          "label" => "Payroll cycle · March", "status" => "done" },
        { "kind" => "tax_return", "id" => tax_return.id, "entry_id" => split.id, "label" => "2025 individual return · Alpha Co",
          "status" => "not_filed" }
      ])
    end

    it "states what it holds in the manifest, matching the chunks exactly" do
      payload = export
      manifest = payload["manifest"]
      rows = entries_of(payload)

      expect(manifest).to include("schema_version" => "1.0", "source" => "cornerstone_tax", "chunk_count" => 1,
                                  "range" => { "start" => monday.iso8601, "end" => (monday + 13).iso8601 })
      expect(manifest["export_id"]).to match(/\Atax-sth-\d{8}T\d{6}Z-[0-9a-f]{12}\z/)
      expect(manifest["export_id"]).to match(described_class::EXPORT_ID)
      expect(manifest["expected"]).to eq(
        "entries" => 9, "allocations" => rows.sum { |row| row["allocations"].length }, "exports" => 1, "practice_references" => 2,
        "recorded_minutes" => 240 + 120 + 45 + 60 + 90 + 105 + 480 + 0 + 210,
        "by_approval_status" => { "approved" => 4, "pending" => 2, "denied" => 1, "none" => 2 }
      )
      expect(manifest["users"]).to eq([ { "id" => alice.id, "role" => "employee", "email" => "alice@example.test" },
                                        { "id" => bob.id, "role" => "admin", "email" => "bob@example.test" } ])
      expect(manifest["chunk_checksums"]).to eq(payload["chunks"].map { |chunk| Payroll::CanonicalJson.checksum(chunk) })
      expect(payload["chunks"].sole).to include("export_id" => manifest["export_id"], "index" => 0)
    end

    it "lists users by their role as of the export" do
      alice.update!(role: "client")

      expect(export["manifest"]["users"].first).to include("id" => alice.id, "role" => "client")
    end

    it "writes nothing to the database" do
      before = [ TimeEntry, TimeEntryAllocation, ReportExport, AuditLog, OperationTask ].map { |model| model.order(:id).pluck(:updated_at) }
      statements = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] }
      begin
        export
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      expect(statements.grep(/\A\s*(INSERT|UPDATE|DELETE|CREATE|ALTER|DROP|TRUNCATE)\b/i)).to be_empty
      expect([ TimeEntry, TimeEntryAllocation, ReportExport, AuditLog, OperationTask ].map { |model| model.order(:id).pluck(:updated_at) }).to eq(before)
    end

    it "refuses any write while it reads" do
      allow(TimeEntry).to receive(:consistent_read).and_wrap_original do |original, &block|
        original.call do
          TimeEntry.where(id: split.id).update_all(hours: 1)
          block.call
        end
      end

      expect { export }.to raise_error(ActiveRecord::ReadOnlyError)
      expect(split.reload.hours).to eq(4)
    end

    it "is the same export when nothing changed, and a new one when it did" do
      at = Time.utc(2026, 12, 7, 1, 2, 3)
      first = export(generated_at: at)

      expect(export(generated_at: at)).to eq(first)
      expect(first["manifest"]["export_id"]).to start_with("tax-sth-20261207T010203Z-")

      pending.update!(approval_status: "approved")
      second = export(generated_at: at)
      expect(second["manifest"]["export_id"]).not_to eq(first["manifest"]["export_id"])
      expect(second["manifest"]["chunk_checksums"]).not_to eq(first["manifest"]["chunk_checksums"])
    end

    it "keeps every number readable the same way after the browser's JSON round trip" do
      floats = []
      walk = lambda do |value|
        case value
        when Hash then value.each_value(&walk)
        when Array then value.each(&walk)
        when Float then floats << value
        end
      end
      walk.call(export)

      expect(floats).not_to be_empty
      expect(floats).to all(satisfy { |value| value != value.round && !value.to_s.include?("e") })
    end
  end

  describe "chunks" do
    let!(:tax_return) { TaxReturn.create!(client: alpha, tax_year: 2025) }
    let!(:rows) do
      Array.new(5) { |i| entry(alice, monday + i, "09:00", "10:00", client: alpha, tax_return: tax_return) }
    end
    let!(:exports) do
      Array.new(3) do |i|
        ReportExport.create!(export_type: "detailed_entries_csv", readiness_status: "complete", start_date: monday, end_date: monday + 6,
                             checksum: i.to_s * 64, generated_at: Time.utc(2026, 3, 9), last_downloaded_at: Time.utc(2026, 3, 9), entry_ids: [ rows[i].id ])
      end
    end

    before { operation_task_for(rows[0], client: alpha, title: "Close March") }

    it "splits at the entry, reference and export limits, keeping each entry's references with it" do
      payload = export(limits: { entries: 2, practice_references: 2, exports: 1 })
      chunks = payload["chunks"]

      # rows[0] has two references, so it fills its chunk's reference limit alone.
      expect(chunks.map { |chunk| chunk["entries"].map { |row| row["id"] } }).to eq([ [ rows[0].id ], [ rows[1].id, rows[2].id ], [ rows[3].id, rows[4].id ] ])
      expect(chunks.map { |chunk| chunk["practice_references"].map { |ref| [ ref["kind"], ref["entry_id"] ] } }).to eq([
        [ [ "operation_task", rows[0].id ], [ "tax_return", rows[0].id ] ],
        [ [ "tax_return", rows[1].id ], [ "tax_return", rows[2].id ] ],
        [ [ "tax_return", rows[3].id ], [ "tax_return", rows[4].id ] ]
      ])
      expect(chunks.map { |chunk| chunk["exports"].map { |row| row["public_id"] } }).to eq(exports.map { |row| [ row.public_id ] })
      expect(chunks.map { |chunk| chunk["index"] }).to eq([ 0, 1, 2 ])
      expect(payload["manifest"]).to include("chunk_count" => 3)
      expect(payload["manifest"]["chunk_checksums"]).to eq(chunks.map { |chunk| Payroll::CanonicalJson.checksum(chunk) })
      expect(payload["manifest"]["expected"]).to include("entries" => 5, "exports" => 3, "practice_references" => 6, "recorded_minutes" => 300)
    end

    it "adds chunks for saved exports beyond the entry chunks" do
      chunks = export(limits: { entries: 10, exports: 1 })["chunks"]

      expect(chunks.map { |chunk| [ chunk["entries"].length, chunk["exports"].length ] }).to eq([ [ 5, 1 ], [ 0, 1 ], [ 0, 1 ] ])
    end

    it "refuses an export that would need more than 10,000 chunks" do
      now = Time.current
      TimeEntry.insert_all(Array.new(10_000) do |i|
        { user_id: alice.id, work_date: monday + 1, entry_method: "manual", status: "completed", hours: 0.25, approval_status: "approved",
          work_version: 0, created_at: now, updated_at: now + i }
      end)

      expect { export(limits: { entries: 1 }) }.to raise_error(described_class::InvalidRange, /more than 10000 chunks/)
    end

    it "never ends a chunk before it holds an entry" do
      chunks = export(limits: { entries: 1, practice_references: 0 })["chunks"]

      expect(chunks.first["entries"]).not_to be_empty
      expect(chunks.map { |chunk| chunk["entries"].length }).to eq([ 1, 1, 1, 1, 1 ])
    end

    it "holds at most 2,000 entries in a chunk" do
      now = Time.current
      TimeEntry.insert_all(Array.new(2_001) do |i|
        { user_id: alice.id, work_date: monday + 1, entry_method: "manual", status: "completed", hours: 0.25, approval_status: "approved",
          work_version: 0, created_at: now, updated_at: now + i }
      end)

      payload = export
      expect(payload["chunks"].map { |chunk| chunk["entries"].length }).to eq([ 2_000, 6 ])
      expect(payload["manifest"]["expected"]).to include("entries" => 2_006, "recorded_minutes" => 300 + (2_001 * 15))
    end
  end

  describe "odd rows" do
    let!(:unassigned) { entry(alice, monday, "09:00", "10:00", approval_status: nil) }
    let!(:blank) { entry(alice, monday + 1, "09:00", "10:00") }
    let!(:legacy) { entry(alice, monday + 2, "09:00", "10:00") }

    it "counts a blank or unexpected approval status without failing, a blank one as none" do
      blank.update_column(:approval_status, "")
      legacy.update_column(:approval_status, "escalated")

      expect(export["manifest"]["expected"]["by_approval_status"])
        .to eq("approved" => 0, "pending" => 0, "denied" => 0, "none" => 2, "escalated" => 1)
    end

    it "refuses a negative break, naming the entry" do
      legacy.update_column(:break_minutes, -15)

      expect { export }.to raise_error(Payroll::CanonicalJson::Error, /time entry ##{legacy.id} has a negative break \(-15 minutes\)/)
    end

    it "keeps non-ASCII text, and the manifest's checksums, through a JSON round trip" do
      client = Client.create!(first_name: "A", last_name: "A", client_type: "business", business_name: "Café 会計 😀")
      tax_return = TaxReturn.create!(client: client, tax_year: 2025)
      entry(alice, monday + 3, "09:00", "10:00", client: client, tax_return: tax_return)
      alice.update!(email: "élodie@example.test")

      payload = export
      parsed = JSON.parse(JSON.generate(payload))

      expect(parsed).to eq(payload)
      expect(parsed["chunks"].flat_map { |chunk| chunk["practice_references"] }.sole["label"]).to include("Café 会計 😀")
      expect(parsed["manifest"]["users"].sole["email"]).to eq("élodie@example.test")
      expect(parsed["manifest"]["chunk_checksums"]).to eq(parsed["chunks"].map { |chunk| Payroll::CanonicalJson.checksum(chunk) })
    end

    it "doesn't load the saved exports' unused JSONB columns" do
      ReportExport.create!(export_type: "payroll_time_summary", readiness_status: "complete", start_date: monday, end_date: monday + 6,
                           checksum: "e" * 64, generated_at: Time.utc(2026, 3, 9), last_downloaded_at: Time.utc(2026, 3, 9),
                           entry_snapshot: [ { "id" => 1 } ], filters: { "a" => 1 }, report_context: { "b" => 2 })
      statements = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") { |*, payload| statements << payload[:sql] }
      begin
        expect(export["chunks"].flat_map { |chunk| chunk["exports"] }.length).to eq(1)
      ensure
        ActiveSupport::Notifications.unsubscribe(subscriber)
      end

      sql = statements.find { |statement| statement.match?(/FROM "report_exports"/) }
      expect(sql).to include('"report_exports"."public_id"')
      expect(sql).not_to match(/entry_snapshot|"filters"|"issues"|report_context|employee_ids|\*/)
    end
  end

  describe "dates" do
    it "sends an empty range as one empty chunk" do
      payload = export

      expect(payload["chunks"]).to eq([ { "export_id" => payload["manifest"]["export_id"], "index" => 0, "entries" => [], "exports" => [], "practice_references" => [] } ])
      expect(payload["manifest"]).to include("chunk_count" => 1, "users" => [])
      expect(payload["manifest"]["expected"]).to eq("entries" => 0, "allocations" => 0, "exports" => 0, "practice_references" => 0, "recorded_minutes" => 0,
                                                    "by_approval_status" => { "approved" => 0, "pending" => 0, "denied" => 0, "none" => 0 })
    end

    it "doesn't look up the first and last work dates when both are given" do
      expect(TimeEntry).not_to receive(:pick)

      export
    end

    it "covers everything Tax recorded, through today, when no dates are given" do
      first = entry(alice, Date.new(2025, 1, 6), "09:00", "10:00")
      travel_to(Time.utc(2026, 12, 7, 0, 0, 0)) do
        payload = described_class.new.call

        expect(payload["manifest"]["range"]).to eq("start" => "2025-01-06", "end" => "2026-12-07")
        expect(entries_of(payload).map { |row| row["id"] }).to eq([ first.id ])
      end
    end

    it "refuses dates that aren't plain ISO dates, and an end before the start" do
      [ "2026-3-2", "03/02/2026", "2026-02-30", "2026-03-02T00:00:00Z", 20_260_302 ].each do |bad|
        expect { described_class.new(start_date: bad) }.to raise_error(described_class::InvalidRange, /start_date/)
      end
      expect { described_class.new(start_date: "2026-03-10", end_date: "2026-03-01") }.to raise_error(described_class::InvalidRange, /on or after/)
      expect { described_class.new(export_id: "has spaces") }.to raise_error(described_class::InvalidRange, /export id/)
    end
  end
end
