# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Api::V1::Payroll::WorkChoices", type: :request do
  let(:secret) { "spec-work-hours-secret" }
  let(:path) { "/api/v1/payroll/work_choices" }

  def signature_headers(query_string = "", at: Time.current, key: secret, request_path: path)
    timestamp = at.to_i.to_s
    {
      "X-Work-Hours-Timestamp" => timestamp,
      "X-Work-Hours-Signature" => Payroll::WorkHoursSignature.sign(secret: key, method: "GET", path: request_path, query_string: query_string, timestamp: timestamp)
    }
  end

  around do |example|
    previous = ENV["PAYROLL_WORK_HOURS_SECRET"]
    ENV["PAYROLL_WORK_HOURS_SECRET"] = secret
    example.run
  ensure
    ENV["PAYROLL_WORK_HOURS_SECRET"] = previous
  end

  let(:staff) { create(:user, :admin) }
  let!(:internal) { Client.ensure_internal! }
  let!(:alpha) { Client.create!(first_name: "A", last_name: "A", client_type: "business", business_name: "Alpha Co", email: "alpha@example.test") }
  let!(:beta) { Client.create!(first_name: "B", last_name: "B", client_type: "business", business_name: "Beta Co") }
  let!(:bookkeeping) { ServiceType.create!(name: "Bookkeeping") }
  let!(:bank_rec) { ServiceTask.create!(service_type: bookkeeping, name: "Bank reconciliation") }

  def json
    JSON.parse(response.body, symbolize_names: true)
  end

  it "lists current clients, categories and tasks, including the internal client" do
    get path, headers: signature_headers

    expect(response).to have_http_status(:ok)
    expect(json).to include(schema_version: "1.0", source: "cornerstone_tax")
    expect(json[:clients].map { |c| c[:name] }).to include("Internal – Cornerstone", "Alpha Co", "Beta Co")
    expect(json[:clients].find { |c| c[:id] == internal.id }).to include(system_kind: "internal", status: "active", current_client_id: internal.id)
    expect(json[:categories]).to include(a_hash_including(id: bookkeeping.id, name: "Bookkeeping", is_active: true))
    expect(json[:tasks]).to include(a_hash_including(id: bank_rec.id, category_id: bookkeeping.id, is_active: true))
  end

  it "is never cached" do
    get path, headers: signature_headers

    expect(response.headers["Cache-Control"]).to eq("no-store")
  end

  it "sends no contact details" do
    get path, headers: signature_headers

    expect(response.body).not_to include("alpha@example.test")
    expect(json[:clients].first.keys).to match_array(%i[id name client_type system_kind status status_effective_at merged_into_client_id current_client_id])
  end

  it "shows a newly added client, category and task on the next read" do
    get path, headers: signature_headers
    before_revision = json[:catalog_revision]

    gamma = Client.create!(first_name: "G", last_name: "G", client_type: "business", business_name: "Gamma Co")
    payroll_prep = ServiceType.create!(name: "Payroll prep")
    task = ServiceTask.create!(service_type: payroll_prep, name: "Run register")
    get path, headers: signature_headers

    expect(json[:clients].map { |c| c[:id] }).to include(gamma.id)
    expect(json[:categories].map { |c| c[:id] }).to include(payroll_prep.id)
    expect(json[:tasks].map { |t| t[:id] }).to include(task.id)
    expect(json[:catalog_revision]).not_to eq(before_revision)
  end

  it "keeps the revision stable when nothing changed" do
    get path, headers: signature_headers
    first = json[:catalog_revision]
    get path, headers: signature_headers

    expect(json[:catalog_revision]).to eq(first)
  end

  it "keeps archived and deactivated choices, marked, with the archive history" do
    alpha.archive!(actor: staff)
    bank_rec.update!(is_active: false)
    bookkeeping.update!(is_active: false)
    get path, headers: signature_headers

    expect(json[:clients].find { |c| c[:id] == alpha.id }).to include(status: "archived", merged_into_client_id: nil, current_client_id: nil)
    expect(json[:categories].find { |c| c[:id] == bookkeeping.id }[:is_active]).to be(false)
    expect(json[:tasks].find { |t| t[:id] == bank_rec.id }[:is_active]).to be(false)
    expect(json[:client_events]).to include(a_hash_including(client_id: alpha.id, kind: "archived"))
  end

  it "returns an unarchived client to active and keeps both events" do
    alpha.archive!
    alpha.unarchive!
    get path, headers: signature_headers

    expect(json[:clients].find { |c| c[:id] == alpha.id }).to include(status: "active", current_client_id: alpha.id)
    expect(json[:client_events].select { |e| e[:client_id] == alpha.id }.map { |e| e[:kind] }).to eq(%w[archived unarchived])
  end

  it "reports a merged client with the client it now belongs to, following chains" do
    gamma = Client.create!(first_name: "G", last_name: "G", client_type: "business", business_name: "Gamma Co")
    alpha.archive!(merged_into: beta)
    beta.archive!(merged_into: gamma)
    get path, headers: signature_headers

    alpha_row = json[:clients].find { |c| c[:id] == alpha.id }
    expect(alpha_row).to include(status: "merged", merged_into_client_id: beta.id, current_client_id: gamma.id)
    expect(json[:clients].find { |c| c[:id] == beta.id }).to include(status: "merged", current_client_id: gamma.id)
    expect(json[:client_events]).to include(a_hash_including(client_id: alpha.id, kind: "merged", merged_into_client_id: beta.id))
  end

  it "follows a merge chain longer than 20 hops to the client still in use" do
    chain = Array.new(26) { |i| Client.create!(first_name: "C#{i}", last_name: "C", client_type: "business", business_name: "Chain #{i}") }
    chain.each_cons(2) { |from, to| from.archive!(merged_into: to) }
    get path, headers: signature_headers

    rows = json[:clients].index_by { |c| c[:id] }
    expect(rows[chain.first.id]).to include(status: "merged", current_client_id: chain.last.id)
    expect(rows[chain[24].id]).to include(status: "merged", current_client_id: chain.last.id)
    expect(rows[chain.last.id]).to include(status: "active", current_client_id: chain.last.id)
  end

  it "has no current client when a merge chain ends in an archived client" do
    alpha.archive!(merged_into: beta)
    beta.archive!
    get path, headers: signature_headers

    expect(json[:clients].find { |c| c[:id] == alpha.id }).to include(status: "merged", current_client_id: nil)
  end

  it "survives a merge loop without hanging" do
    alpha.archive!(merged_into: beta)
    beta.archive!(merged_into: alpha)
    get path, headers: signature_headers

    expect(json[:clients].find { |c| c[:id] == alpha.id }[:current_client_id]).to be_nil
  end

  describe "authentication" do
    it "rejects a missing signature" do
      get path
      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects a signature made for the work hours path" do
      get path, headers: signature_headers(request_path: "/api/v1/payroll/work_hours")
      expect(response).to have_http_status(:unauthorized)
    end

    it "rejects a wrong secret and a stale timestamp" do
      get path, headers: signature_headers(key: "other")
      expect(response).to have_http_status(:unauthorized)
      get path, headers: signature_headers(at: 10.minutes.ago)
      expect(response).to have_http_status(:unauthorized)
    end

    it "refuses repeated query keys" do
      get "#{path}?a=1&a=2", headers: signature_headers("a=1&a=2")
      expect(response).to have_http_status(:bad_request)
    end

    it "is unavailable when the secret is not configured" do
      ENV["PAYROLL_WORK_HOURS_SECRET"] = ""
      get path, headers: signature_headers
      expect(response).to have_http_status(:service_unavailable)
    end
  end
end
