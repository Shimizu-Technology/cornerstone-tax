# frozen_string_literal: true

require "rails_helper"
require "rake"

RSpec.describe "tax_payroll:export_staff_time_history" do
  include ActiveSupport::Testing::TimeHelpers

  let(:task) { Rake::Task["tax_payroll:export_staff_time_history"] }
  let(:tz) { ActiveSupport::TimeZone[TimeClockService::BUSINESS_TIMEZONE] }
  let(:dir) { Dir.mktmpdir("staff-time-history") }
  let(:output) { File.join(dir, "export.json") }
  let(:alice) { create(:user, :employee, email: "alice@example.test") }
  let(:alpha) { Client.create!(first_name: "A", last_name: "A", client_type: "business", business_name: "Alpha Co") }

  before(:all) do
    Rails.application.load_tasks unless Rake::Task.task_defined?("tax_payroll:export_staff_time_history")
  end

  around do |example|
    keys = %w[OUTPUT START_DATE END_DATE]
    original = keys.index_with { |key| ENV[key] }
    keys.each { |key| ENV.delete(key) }
    example.run
  ensure
    original.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    task.reenable
    FileUtils.rm_rf(dir)
  end

  let!(:entries) do
    [ Date.new(2026, 3, 2), Date.new(2026, 3, 3), Date.new(2026, 5, 1) ].map do |date|
      TimeEntry.create!(user: alice, work_date: date, entry_method: "manual", approval_status: "approved", client: alpha,
                        start_time: tz.parse("#{date} 09:00"), end_time: tz.parse("#{date} 10:15"))
    end
  end

  # Returns what the task printed; its refusals (abort) go to stderr.
  def run_task
    output = StringIO.new
    original = [ $stdout, $stderr ]
    $stdout = output
    $stderr = StringIO.new
    task.reenable
    task.invoke
    output.string
  ensure
    $stdout, $stderr = original
  end

  it "writes a file whose chunks all match the manifest's checksums and counts" do
    ENV.update("OUTPUT" => output, "START_DATE" => "2026-03-01", "END_DATE" => "2026-03-31")

    printed = run_task
    file = JSON.parse(File.read(output, encoding: "UTF-8"))
    manifest = file["manifest"]

    expect(printed).to include("Wrote #{output}", manifest["export_id"], "1 chunk(s), 2 entries")
    expect(manifest).to include("source" => "cornerstone_tax", "chunk_count" => file["chunks"].length,
                                "range" => { "start" => "2026-03-01", "end" => "2026-03-31" })
    expect(manifest["chunk_checksums"]).to eq(file["chunks"].map { |chunk| Payroll::CanonicalJson.checksum(chunk) })
    expect(file["chunks"].each_with_index.map { |chunk, index| [ chunk["export_id"], chunk["index"] ] })
      .to eq(file["chunks"].each_index.map { |index| [ manifest["export_id"], index ] })
    expect(file["chunks"].flat_map { |chunk| chunk["entries"] }.map { |row| row["id"] }).to eq(entries.first(2).map(&:id))
    expect(manifest["expected"]).to include("entries" => 2, "recorded_minutes" => 150, "allocations" => 2)
    expect(File.stat(output).mode & 0o777).to eq(0o600)
    expect(Dir.children(dir)).to eq([ "export.json" ])
  end

  it "writes compact JSON, with the same bytes as the endpoint" do
    ENV.update("OUTPUT" => output, "START_DATE" => "2026-03-01", "END_DATE" => "2026-03-31")
    at = Time.utc(2026, 12, 7, 1, 0, 0)

    travel_to(at) { run_task }

    expected = travel_to(at) { Payroll::StaffTimeHistoryExporter.new(start_date: "2026-03-01", end_date: "2026-03-31").call }
    expect(File.read(output, encoding: "UTF-8")).to eq(JSON.generate(expected))
  end

  it "needs OUTPUT and never overwrites a file" do
    expect { run_task }.to raise_error(SystemExit)

    File.write(output, "keep me")
    ENV["OUTPUT"] = output
    expect { run_task }.to raise_error(SystemExit)
    expect(File.read(output)).to eq("keep me")
  end

  it "refuses a missing folder or a symlink at OUTPUT, before reading anything" do
    ENV["OUTPUT"] = File.join(dir, "missing", "export.json")
    expect(Payroll::StaffTimeHistoryExporter).not_to receive(:new)
    expect { run_task }.to raise_error(SystemExit, /isn't a directory/)

    File.symlink(File.join(dir, "elsewhere.json"), output)
    ENV["OUTPUT"] = output
    expect { run_task }.to raise_error(SystemExit, /already exists/)
    expect(File.exist?(File.join(dir, "elsewhere.json"))).to be(false)
  end

  it "writes atomically with O_EXCL where the file system can't link and never overwrites a racing OUTPUT" do
    ENV.update("OUTPUT" => output, "START_DATE" => "2026-03-01", "END_DATE" => "2026-03-31")
    allow(File).to receive(:link).and_raise(Errno::EXDEV)

    expect(run_task).to include("Wrote #{output}")
    expect(JSON.parse(File.read(output, encoding: "UTF-8"))["manifest"]["expected"]).to include("entries" => 2)
    expect(Dir.children(dir)).to eq([ "export.json" ])

    # Simulate another process creating OUTPUT right after pre-checks, before fallback publish.
    raced_output = File.join(dir, "raced.json")
    ENV["OUTPUT"] = raced_output
    allow(File).to receive(:link) do
      File.write(raced_output, "existing export")
      raise Errno::EXDEV
    end

    expect { run_task }.to raise_error(SystemExit, /already exists/)
    expect(File.read(raced_output)).to eq("existing export")
    expect(Dir.children(dir).sort).to eq([ "export.json", "raced.json" ])
  end

  it "leaves a pre-existing temp file untouched when exclusive temp creation collides" do
    temp = "#{output}.#{Process.pid}.tmp"
    File.write(temp, "other process temp")
    ENV["OUTPUT"] = output

    expect { run_task }.to raise_error(Errno::EEXIST)
    expect(File.read(temp)).to eq("other process temp")
  end

  it "stops cleanly, writing nothing, when Tax holds a value the export can't carry" do
    entries.first.update_column(:break_minutes, -5)
    ENV["OUTPUT"] = output

    expect { run_task }.to raise_error(SystemExit, /time entry ##{entries.first.id} has a negative break/)
    expect(Dir.children(dir)).to be_empty
  end

  it "refuses a bad date range and writes nothing" do
    ENV.update("OUTPUT" => output, "START_DATE" => "2026-03-31", "END_DATE" => "2026-03-01")

    expect { run_task }.to raise_error(SystemExit)
    expect(File.exist?(output)).to be(false)
  end

  it "changes nothing in Tax" do
    ENV["OUTPUT"] = output

    expect { run_task }.not_to(change { [ TimeEntry.order(:id).pluck(:updated_at, :work_version), ReportExport.count, AuditLog.count ] })
  end
end
