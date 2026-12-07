# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::Payroll::StaffTimeHistory", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:secret) { "spec-work-hours-secret" }
  let(:path) { "/api/v1/payroll/staff_time_history" }
  let(:tz) { ActiveSupport::TimeZone[TimeClockService::BUSINESS_TIMEZONE] }
  let(:monday) { Date.new(2026, 3, 2) }
  let(:alice) { create(:user, :employee, email: "alice@example.test") }
  let(:alpha) { Client.create!(first_name: "A", last_name: "A", client_type: "business", business_name: "Alpha Co") }

  # Signs like Payroll will (docs/PAYROLL_WORK_HOURS_FEED.md).
  def signature_headers(query_string = "", at: Time.current, key: secret, request_path: path)
    timestamp = at.to_i.to_s
    {
      "X-Work-Hours-Timestamp" => timestamp,
      "X-Work-Hours-Signature" => Payroll::WorkHoursSignature.sign(secret: key, method: "GET", path: request_path, query_string: query_string, timestamp: timestamp)
    }
  end

  def signed_get(query = "", **options)
    get(query.empty? ? path : "#{path}?#{query}", headers: signature_headers(query, **options))
  end

  around do |example|
    previous = ENV["PAYROLL_WORK_HOURS_SECRET"]
    ENV["PAYROLL_WORK_HOURS_SECRET"] = secret
    example.run
  ensure
    ENV["PAYROLL_WORK_HOURS_SECRET"] = previous
  end

  let!(:in_range) do
    TimeEntry.create!(user: alice, work_date: monday, entry_method: "manual", approval_status: "approved", client: alpha,
                      start_time: tz.parse("#{monday} 09:00"), end_time: tz.parse("#{monday} 11:30"))
  end
  let!(:out_of_range) do
    TimeEntry.create!(user: alice, work_date: monday + 40, entry_method: "manual", approval_status: "pending", client: alpha,
                      start_time: tz.parse("#{monday + 40} 09:00"), end_time: tz.parse("#{monday + 40} 10:00"))
  end

  def json
    JSON.parse(response.body)
  end

  it "returns the Staff Time History v1 export for the dates asked for, never cached" do
    signed_get("start_date=2026-03-01&end_date=2026-03-31")

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq("application/json")
    expect(response.headers["Cache-Control"]).to eq("no-store")
    manifest = json["manifest"]
    expect(manifest).to include("schema_version" => "1.0", "source" => "cornerstone_tax", "chunk_count" => 1,
                                "range" => { "start" => "2026-03-01", "end" => "2026-03-31" })
    expect(json["chunks"].sole["entries"].map { |row| row["id"] }).to eq([ in_range.id ])
    expect(json["chunks"].sole["entries"].sole).to include("hours" => 2.5, "client_id" => alpha.id)
    expect(manifest["expected"]).to include("entries" => 1, "recorded_minutes" => 150)
  end

  it "sends chunks whose checksums match the manifest after parsing, as Payroll checks them" do
    signed_get

    expect(response).to have_http_status(:ok)
    expect(json["manifest"]["chunk_checksums"]).to eq(json["chunks"].map { |chunk| Payroll::CanonicalJson.checksum(chunk) })
    expect(json["chunks"].flat_map { |chunk| chunk["entries"] }.map { |row| row["id"] }).to eq([ in_range.id, out_of_range.id ])
  end

  it "sends non-ASCII text as UTF-8 JSON that keeps its checksums" do
    client = Client.create!(first_name: "A", last_name: "A", client_type: "business", business_name: "Café 会計 😀")
    TimeEntry.create!(user: alice, work_date: monday + 1, entry_method: "manual", approval_status: "approved", client: client,
                      tax_return: TaxReturn.create!(client: client, tax_year: 2025),
                      start_time: tz.parse("#{monday + 1} 09:00"), end_time: tz.parse("#{monday + 1} 10:00"))

    signed_get("start_date=2026-03-01&end_date=2026-03-31")

    expect(response).to have_http_status(:ok)
    expect(response.headers["Content-Type"]).to eq("application/json; charset=utf-8")
    expect(response.body.dup.force_encoding("UTF-8")).to include("Café 会計 😀")
    expect(json["manifest"]["chunk_checksums"]).to eq(json["chunks"].map { |chunk| Payroll::CanonicalJson.checksum(chunk) })
  end

  it "changes nothing in Tax" do
    expect { signed_get("start_date=2026-03-01&end_date=2026-03-31") }
      .not_to(change { [ TimeEntry.order(:id).pluck(:updated_at, :work_version), ReportExport.count, AuditLog.count ] })
  end

  it "refuses a bad date range with 400" do
    signed_get("start_date=2026-03-31&end_date=2026-03-01")
    expect(response).to have_http_status(:bad_request)
    expect(json["error"]).to include("on or after")

    signed_get("start_date=March")
    expect(response).to have_http_status(:bad_request)
    expect(json["error"]).to include("start_date")
  end

  it "refuses with 422, never cached, when Tax holds a value the export can't carry" do
    in_range.update_column(:break_minutes, -5)

    signed_get("start_date=2026-03-01&end_date=2026-03-31")

    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.headers["Cache-Control"]).to eq("no-store")
    expect(json["error"]).to include("time entry ##{in_range.id}", "negative break")
  end

  it "refuses with 400 an export that would need more than the most chunks" do
    stub_const("Payroll::StaffTimeHistoryExporter::LIMITS", Payroll::StaffTimeHistoryExporter::LIMITS.merge(entries: 1))
    stub_const("Payroll::StaffTimeHistoryExporter::MAX_CHUNKS", 1)

    signed_get

    expect(response).to have_http_status(:bad_request)
    expect(response.headers["Cache-Control"]).to eq("no-store")
    expect(json["error"]).to include("more than 1 chunks")
  end

  describe "authentication" do
    it "rejects a missing signature with no-store" do
      get path
      expect(response).to have_http_status(:unauthorized)
      expect(response.headers["Cache-Control"]).to eq("no-store")
    end

    it "rejects a signature made for another payroll path" do
      get path, headers: signature_headers(request_path: "/api/v1/payroll/work_choices")
      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects a wrong secret and a stale timestamp" do
      get path, headers: signature_headers(key: "other")
      expect(response).to have_http_status(:unauthorized)
      get path, headers: signature_headers(at: 10.minutes.ago)
      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects a captured request replayed after the window, or replayed with other dates" do
      captured = signature_headers("start_date=2026-03-01&end_date=2026-03-31")

      get "#{path}?start_date=2026-01-01&end_date=2026-12-31", headers: captured
      expect(response).to have_http_status(:unauthorized)

      travel 6.minutes do
        get "#{path}?start_date=2026-03-01&end_date=2026-03-31", headers: captured
        expect(response).to have_http_status(:unauthorized)
      end
    end

    it "refuses repeated query keys before checking the signature" do
      query = "start_date=2026-03-01&start_date=2026-01-01"
      get "#{path}?#{query}", headers: signature_headers(query)
      expect(response).to have_http_status(:bad_request)
      expect(json["error"]).to include("start_date")
    end

    it "is unavailable when the secret is not configured" do
      ENV["PAYROLL_WORK_HOURS_SECRET"] = ""
      get path, headers: signature_headers
      expect(response).to have_http_status(:service_unavailable)
    end

    it "sends no staff time without a valid signature" do
      get path, headers: signature_headers(key: "other")
      expect(response.body).not_to include("alice@example.test")
    end
  end
end
