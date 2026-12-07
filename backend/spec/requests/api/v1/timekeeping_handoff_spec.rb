# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Moved-worker time handoff (PAYROLL_TIME_HANDOFF_ENABLED)", type: :request do
  let(:admin) { create(:user, :admin) }
  let(:worker) { create(:user, :employee, first_name: "Moved", last_name: "Worker") }
  let(:other_worker) { create(:user, :employee, first_name: "Stays", last_name: "Here") }
  let(:payroll_url) { "https://payroll.example.com" }
  let(:guam_today) { Time.current.in_time_zone(TimeClockService::BUSINESS_TIMEZONE).to_date }

  let(:auth_headers_for) { ->(user) { { "Authorization" => "Bearer test_token_#{user.id}" } } }

  def json
    JSON.parse(response.body, symbolize_names: true)
  end

  def with_env(overrides)
    previous = overrides.keys.index_with { |key| ENV[key] }
    overrides.each { |key, value| ENV[key] = value }
    yield
  ensure
    previous.each { |key, value| ENV[key] = value }
  end

  let(:portal_client) do
    create(:user, role: "client", client: Client.create!(first_name: "Port", last_name: "Al"))
  end

  def move!(user, on:)
    UserTimekeepingHandoff.create!(user: user, moved_on: on, moved_by_user: admin)
  end

  around do |example|
    with_env("PAYROLL_TIME_HANDOFF_ENABLED" => "true", "PAYROLL_APP_URL" => payroll_url) { example.run }
  end

  describe "flag off (default)" do
    around do |example|
      with_env("PAYROLL_TIME_HANDOFF_ENABLED" => nil) { example.run }
    end

    it "returns a disabled status with no routes or worker details" do
      move!(worker, on: guam_today)

      get "/api/v1/timekeeping_handoff_status", headers: auth_headers_for[admin]

      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(json).to eq(enabled: false, current_user_moved: false, moved_on: nil, moved_workers: [], routes: nil)
    end

    it "answers 404 on every admin handoff endpoint" do
      get "/api/v1/admin/timekeeping_handoffs", headers: auth_headers_for[admin]
      expect(response).to have_http_status(:not_found)

      post "/api/v1/admin/timekeeping_handoffs", params: { user_id: worker.id, moved_on: guam_today.iso8601 },
                                                 headers: auth_headers_for[admin]
      expect(response).to have_http_status(:not_found)

      delete "/api/v1/admin/timekeeping_handoffs/#{worker.id}", headers: auth_headers_for[admin]
      expect(response).to have_http_status(:not_found)
      expect(UserTimekeepingHandoff.count).to eq(0)
    end

    it "does not block clocking in, manual entries or edits even for a recorded handoff" do
      move!(worker, on: guam_today - 1)

      post "/api/v1/time_entries/clock_in", headers: auth_headers_for[worker]
      expect(response).to have_http_status(:created)

      entry = create(:time_entry, user: other_worker, work_date: guam_today)
      move!(other_worker, on: guam_today - 1)
      patch "/api/v1/time_entries/#{entry.id}", params: { time_entry: { description: "still editable" } },
                                                headers: auth_headers_for[other_worker]
      expect(response).to have_http_status(:ok)

      post "/api/v1/time_entries",
           params: { time_entry: { work_date: guam_today.iso8601, start_time: "09:00", end_time: "10:00" } },
           headers: auth_headers_for[worker]
      expect(response.status).not_to eq(409)
    end

    it "leaves the time summary and hours report without handoff metadata" do
      move!(worker, on: Date.new(2026, 6, 20))

      get "/api/v1/admin/hours_report", params: { start_date: "2026-06-16", end_date: "2026-06-30" },
                                        headers: auth_headers_for[admin]
      expect(json).not_to have_key(:timekeeping_handoff)
      expect(Payroll::TimeSummaryBuilder.new(start_date: "2026-06-16", end_date: "2026-06-30").call)
        .not_to have_key(:timekeeping_handoff)
    end
  end

  describe "GET /api/v1/timekeeping_handoff_status" do
    it "gives a moved worker their own date and worker routes only" do
      move!(worker, on: guam_today)
      move!(other_worker.tap { |u| u }, on: guam_today + 5)

      get "/api/v1/timekeeping_handoff_status", headers: auth_headers_for[worker]

      expect(response).to have_http_status(:ok)
      expect(response.headers["Cache-Control"]).to include("no-store")
      expect(json).to include(enabled: true, payroll_configured: true, current_user_moved: true,
                              moved_on: guam_today.iso8601, moved_workers: [])
      expect(json[:routes]).to eq(
        clock: "https://payroll.example.com/clock",
        log_my_day: "https://payroll.example.com/clock/work",
        work_summary: "https://payroll.example.com/clock/summary",
        my_schedule: "https://payroll.example.com/schedule"
      )
      expect(response.body).not_to include(other_worker.email)
    end

    it "reports an unmoved worker as not moved" do
      get "/api/v1/timekeeping_handoff_status", headers: auth_headers_for[other_worker]

      expect(json).to include(enabled: true, current_user_moved: false, moved_on: nil)
      expect(json[:routes].keys).to eq(%i[clock log_my_day work_summary my_schedule])
    end

    it "gives admins the moved-worker summary and review routes" do
      other_worker
      move!(worker, on: guam_today)

      get "/api/v1/timekeeping_handoff_status", headers: auth_headers_for[admin]

      expect(json[:any_moved_workers]).to be(true)
      expect(json[:all_active_staff_moved]).to be(false)
      expect(json[:moved_workers]).to eq([ { user_id: worker.id, name: "Moved Worker", email: worker.email,
                                             moved_on: guam_today.iso8601, in_effect: true } ])
      expect(json[:routes]).to include(
        time_review: "https://payroll.example.com/timekeeping-review",
        work_details: "https://payroll.example.com/timekeeping-work-details",
        hours_report: "https://payroll.example.com/timekeeping-hours-report",
        team_schedule: "https://payroll.example.com/timekeeping-schedule",
        live_team: "https://payroll.example.com/timekeeping-team"
      )
    end

    it "flags when every active staff member has moved" do
      [ admin, worker ].each { |user| move!(user, on: guam_today) }

      get "/api/v1/timekeeping_handoff_status", headers: auth_headers_for[admin]

      expect(json[:all_active_staff_moved]).to be(true)
    end

    it "gives no routes when PAYROLL_APP_URL is not a safe origin" do
      with_env("PAYROLL_APP_URL" => "http://payroll.example.com") do
        get "/api/v1/timekeeping_handoff_status", headers: auth_headers_for[worker]
      end

      expect(json).to include(enabled: true, payroll_configured: false, routes: nil)
    end

    it "denies client users and the signed-out" do
      get "/api/v1/timekeeping_handoff_status"
      expect(response).to have_http_status(:unauthorized)

      get "/api/v1/timekeeping_handoff_status", headers: auth_headers_for[portal_client]
      expect(response).to have_http_status(:forbidden)
    end

    context "when moved_on is a scheduled future date" do
      it "keeps the worker unmoved today but still reports the date" do
        move!(worker, on: guam_today + 1)

        get "/api/v1/timekeeping_handoff_status", headers: auth_headers_for[worker]

        expect(json).to include(enabled: true, current_user_moved: false, moved_on: (guam_today + 1).iso8601)
      end

      it "flips to moved on the moved_on date itself" do
        move!(worker, on: guam_today)

        get "/api/v1/timekeeping_handoff_status", headers: auth_headers_for[worker]

        expect(json).to include(current_user_moved: true, moved_on: guam_today.iso8601)
      end

      it "does not count scheduled workers as all staff moved, but lists them for admins" do
        [ admin, worker ].each { |user| move!(user, on: guam_today + 1) }

        get "/api/v1/timekeeping_handoff_status", headers: auth_headers_for[admin]

        expect(json).to include(current_user_moved: false, any_moved_workers: true, all_active_staff_moved: false)
        expect(json[:moved_workers].map { |row| [ row[:user_id], row[:moved_on], row[:in_effect] ] })
          .to contain_exactly([ admin.id, (guam_today + 1).iso8601, false ], [ worker.id, (guam_today + 1).iso8601, false ])
      end

      it "only counts in-effect handoffs toward all staff moved" do
        move!(admin, on: guam_today)
        move!(worker, on: guam_today + 1)

        get "/api/v1/timekeeping_handoff_status", headers: auth_headers_for[admin]
        expect(json[:all_active_staff_moved]).to be(false)

        UserTimekeepingHandoff.find_by!(user_id: worker.id).update!(moved_on: guam_today)
        get "/api/v1/timekeeping_handoff_status", headers: auth_headers_for[admin]
        expect(json[:all_active_staff_moved]).to be(true)
      end
    end
  end

  describe "admin management" do
    it "records, changes and reverts a handoff with audit entries" do
      post "/api/v1/admin/timekeeping_handoffs",
           params: { user_id: worker.id, moved_on: "2026-12-15", note: "Pilot group" },
           headers: auth_headers_for[admin]
      expect(response).to have_http_status(:created)
      expect(json[:timekeeping_handoff]).to include(user_id: worker.id, moved_on: "2026-12-15", note: "Pilot group")
      handoff = UserTimekeepingHandoff.find_by!(user_id: worker.id)
      expect(handoff.moved_by_user).to eq(admin)

      put "/api/v1/admin/timekeeping_handoffs/#{worker.id}", params: { moved_on: "2026-12-22" },
                                                              headers: auth_headers_for[admin]
      expect(response).to have_http_status(:ok)
      expect(handoff.reload.moved_on).to eq(Date.new(2026, 12, 22))
      expect(handoff.note).to eq("Pilot group")

      get "/api/v1/admin/timekeeping_handoffs", headers: auth_headers_for[admin]
      expect(json[:timekeeping_handoffs].map { |row| row[:moved_on] }).to eq([ "2026-12-22" ])

      delete "/api/v1/admin/timekeeping_handoffs/#{worker.id}", headers: auth_headers_for[admin]
      expect(response).to have_http_status(:no_content)
      expect(UserTimekeepingHandoff.count).to eq(0)

      logs = AuditLog.where(auditable_type: "UserTimekeepingHandoff").order(:id)
      expect(logs.map(&:action)).to eq(%w[created updated deleted])
      expect(logs.map(&:user_id).uniq).to eq([ admin.id ])
    end

    it "upserts through POST for an existing handoff" do
      move!(worker, on: Date.new(2026, 12, 15))

      post "/api/v1/admin/timekeeping_handoffs", params: { user_id: worker.id, moved_on: "2026-12-18" },
                                                 headers: auth_headers_for[admin]

      expect(UserTimekeepingHandoff.where(user_id: worker.id).pluck(:moved_on)).to eq([ Date.new(2026, 12, 18) ])
    end

    it "rejects bad dates, unknown people and non-admins" do
      post "/api/v1/admin/timekeeping_handoffs", params: { user_id: worker.id, moved_on: "12/15/2026" },
                                                 headers: auth_headers_for[admin]
      expect(response).to have_http_status(:unprocessable_entity)

      post "/api/v1/admin/timekeeping_handoffs", params: { user_id: 0, moved_on: "2026-12-15" },
                                                 headers: auth_headers_for[admin]
      expect(response).to have_http_status(:not_found)

      post "/api/v1/admin/timekeeping_handoffs", params: { user_id: worker.id, moved_on: "2026-12-15" },
                                                 headers: auth_headers_for[other_worker]
      expect(response).to have_http_status(:forbidden)
      expect(UserTimekeepingHandoff.count).to eq(0)
    end

    it "denies portal clients and rejects a client user_id as not found" do
      get "/api/v1/admin/timekeeping_handoffs", headers: auth_headers_for[portal_client]
      expect(response).to have_http_status(:forbidden)

      post "/api/v1/admin/timekeeping_handoffs", params: { user_id: portal_client.id, moved_on: "2026-12-15" },
                                                 headers: auth_headers_for[portal_client]
      expect(response).to have_http_status(:forbidden)

      post "/api/v1/admin/timekeeping_handoffs", params: { user_id: portal_client.id, moved_on: "2026-12-15" },
                                                 headers: auth_headers_for[admin]
      expect(response).to have_http_status(:not_found)
      expect(UserTimekeepingHandoff.count).to eq(0)
    end

    it "answers 404 for update and destroy when no handoff is recorded" do
      put "/api/v1/admin/timekeeping_handoffs/#{worker.id}", params: { moved_on: "2026-12-22" },
                                                              headers: auth_headers_for[admin]
      expect(response).to have_http_status(:not_found)

      delete "/api/v1/admin/timekeeping_handoffs/#{worker.id}", headers: auth_headers_for[admin]
      expect(response).to have_http_status(:not_found)
    end

    it "takes the person's row lock before reading or writing the handoff" do
      move!(worker, on: Date.new(2026, 12, 15))
      order = []
      allow_any_instance_of(User).to receive(:lock!).and_wrap_original do |original, *args|
        order << :lock
        original.call(*args)
      end
      allow(UserTimekeepingHandoff).to receive(:find_by).and_wrap_original do |original, *args|
        order << :find
        original.call(*args)
      end

      put "/api/v1/admin/timekeeping_handoffs/#{worker.id}", params: { moved_on: "2026-12-22" },
                                                              headers: auth_headers_for[admin]
      expect(order.first(2)).to eq(%i[lock find])

      order.clear
      delete "/api/v1/admin/timekeeping_handoffs/#{worker.id}", headers: auth_headers_for[admin]
      expect(order.first(2)).to eq(%i[lock find])
    end

    it "records note edits in the audit changes" do
      post "/api/v1/admin/timekeeping_handoffs", params: { user_id: worker.id, moved_on: "2026-12-15", note: "Pilot" },
                                                 headers: auth_headers_for[admin]
      put "/api/v1/admin/timekeeping_handoffs/#{worker.id}", params: { moved_on: "2026-12-15", note: "Wave two" },
                                                              headers: auth_headers_for[admin]

      logs = AuditLog.where(auditable_type: "UserTimekeepingHandoff").order(:id)
      expect(logs.first.changes_made).to include("note" => include("from" => nil, "to" => "Pilot"))
      expect(logs.last.changes_made).to include("note" => include("from" => "Pilot", "to" => "Wave two"))
    end

    it "leaves the person's time entries untouched when reverted" do
      entry = create(:time_entry, user: worker, work_date: guam_today - 3)
      move!(worker, on: guam_today)

      delete "/api/v1/admin/timekeeping_handoffs/#{worker.id}", headers: auth_headers_for[admin]

      expect(TimeEntry.find(entry.id)).to be_present
    end
  end

  describe "server-side boundary" do
    it "refuses a live clock-in on or after the moved date with a 409" do
      move!(worker, on: guam_today)

      post "/api/v1/time_entries/clock_in", headers: auth_headers_for[worker]

      expect(response).to have_http_status(:conflict)
      expect(json).to include(code: "timekeeping_moved_to_payroll", moved_on: guam_today.iso8601,
                              payroll_clock_url: "https://payroll.example.com/clock")
      expect(TimeEntry.where(user_id: worker.id).count).to eq(0)
    end

    it "refuses an admin clocking a moved worker in on their behalf" do
      move!(worker, on: guam_today)

      post "/api/v1/time_entries/clock_in", params: { user_id: worker.id }, headers: auth_headers_for[admin]

      expect(response).to have_http_status(:conflict)
    end

    it "still lets a worker clock in before their moved date" do
      move!(worker, on: guam_today + 1)

      post "/api/v1/time_entries/clock_in", headers: auth_headers_for[worker]

      expect(response).to have_http_status(:created)
    end

    it "lets an unmoved worker keep clocking in" do
      move!(worker, on: guam_today)

      post "/api/v1/time_entries/clock_in", headers: auth_headers_for[other_worker]

      expect(response).to have_http_status(:created)
    end

    it "closes an open shift that started before the moved date" do
      entry = TimeClockService.clock_in(user: worker)
      entry.update_columns(work_date: guam_today - 1)
      move!(worker, on: guam_today)

      post "/api/v1/time_entries/clock_out", headers: auth_headers_for[worker]

      expect(response).to have_http_status(:ok)
      expect(entry.reload.status).to eq("completed")
    end

    it "lets an open shift take and end a break after the move" do
      entry = TimeClockService.clock_in(user: worker)
      entry.update_columns(work_date: guam_today - 1)
      move!(worker, on: guam_today)

      post "/api/v1/time_entries/start_break", headers: auth_headers_for[worker]
      expect(response).to have_http_status(:ok)
      post "/api/v1/time_entries/end_break", headers: auth_headers_for[worker]
      expect(response).to have_http_status(:ok)
    end

    it "refuses a manual entry on or after the moved date but allows earlier dates" do
      move!(worker, on: guam_today)
      blocked = { time_entry: { work_date: guam_today.iso8601, start_time: "09:00", end_time: "10:00" } }
      earlier = { time_entry: { work_date: (guam_today - 1).iso8601, start_time: "09:00", end_time: "10:00" } }

      post "/api/v1/time_entries", params: blocked, headers: auth_headers_for[worker]
      expect(response).to have_http_status(:conflict)
      expect(json[:code]).to eq("timekeeping_moved_to_payroll")

      post "/api/v1/time_entries", params: earlier, headers: auth_headers_for[worker]
      expect(response).to have_http_status(:created)
    end

    it "lets a worker with a scheduled future moved_on log today but not the moved date" do
      move!(worker, on: guam_today + 1)
      today_entry = { time_entry: { work_date: guam_today.iso8601, start_time: "09:00", end_time: "10:00" } }
      moved_entry = { time_entry: { work_date: (guam_today + 1).iso8601, start_time: "09:00", end_time: "10:00" } }

      post "/api/v1/time_entries", params: today_entry, headers: auth_headers_for[worker]
      expect(response).to have_http_status(:created)

      post "/api/v1/time_entries", params: moved_entry, headers: auth_headers_for[worker]
      expect(response).to have_http_status(:conflict)
      expect(json[:code]).to eq("timekeeping_moved_to_payroll")
    end

    it "refuses an admin entry for a moved worker on a moved date" do
      move!(worker, on: guam_today)

      post "/api/v1/time_entries",
           params: { time_entry: { user_id: worker.id, work_date: guam_today.iso8601, start_time: "09:00", end_time: "10:00" } },
           headers: auth_headers_for[admin]

      expect(response).to have_http_status(:conflict)
    end

    it "keeps historical corrections allowed and refuses moving an entry onto a moved date" do
      old_entry = create(:time_entry, user: worker, work_date: guam_today - 5)
      move!(worker, on: guam_today)

      patch "/api/v1/time_entries/#{old_entry.id}", params: { time_entry: { description: "fixed typo" } },
                                                    headers: auth_headers_for[worker]
      expect(response).to have_http_status(:ok)
      expect(old_entry.reload.description).to eq("fixed typo")

      patch "/api/v1/time_entries/#{old_entry.id}", params: { time_entry: { work_date: guam_today.iso8601 } },
                                                    headers: auth_headers_for[worker]
      expect(response).to have_http_status(:conflict)
      expect(old_entry.reload.work_date).to eq(guam_today - 5)
    end

    it "refuses editing an entry that is already on a moved date" do
      post_entry = create(:time_entry, user: worker, work_date: guam_today + 1)
      move!(worker, on: guam_today)

      patch "/api/v1/time_entries/#{post_entry.id}", params: { time_entry: { description: "late edit" } },
                                                     headers: auth_headers_for[admin]

      expect(response).to have_http_status(:conflict)
      expect(post_entry.reload.description).not_to eq("late edit")
    end

    it "keeps old time readable and its work links intact after the move" do
      client = Client.create!(first_name: "Linked", last_name: "Client", email: "linked-handoff@example.com")
      entry = create(:time_entry, user: worker, work_date: guam_today - 4, client: client, approval_status: "approved",
                                  status: "completed")
      move!(worker, on: guam_today)

      get "/api/v1/time_entries", params: { start_date: (guam_today - 10).iso8601, end_date: guam_today.iso8601 },
                                  headers: auth_headers_for[worker]

      expect(response).to have_http_status(:ok)
      row = json[:time_entries].find { |item| item[:id] == entry.id }
      expect(row).to be_present
      expect(entry.reload.client_id).to eq(client.id)
    end
  end

  describe "historical practice links" do
    it "keeps linked returns, operation tasks and client links on a moved worker's old entries" do
      client = Client.create!(first_name: "Hist", last_name: "Client", email: "hist-handoff@example.com")
      stage = WorkflowStage.create!(name: "Intake Received", slug: "intake_received", position: 1, is_active: true)
      tax_return = TaxReturn.create!(client: client, tax_year: 2026, workflow_stage: stage)
      entry = create(:time_entry, user: worker, work_date: guam_today - 6, client: client, tax_return: tax_return,
                                  status: "completed", approval_status: "approved")
      template = OperationTemplate.create!(name: "Handoff Template #{SecureRandom.hex(3)}", category: "general",
                                           recurrence_type: "monthly", auto_generate: true, created_by: admin)
      template_task = template.operation_template_tasks.create!(title: "Linked Task", position: 1)
      cycle = OperationCycle.create!(client: client, operation_template: template, period_start: Date.current.beginning_of_month,
                                     period_end: Date.current.end_of_month, cycle_label: "Handoff Cycle",
                                     generation_mode: "manual", status: "active", generated_by: admin)
      task = OperationTask.create!(operation_cycle: cycle, operation_template_task: template_task, client: client,
                                   title: "Linked Task", position: 1, status: "not_started", evidence_required: false,
                                   linked_time_entry: entry)
      move!(worker, on: guam_today)

      get "/api/v1/time_entries", params: { start_date: (guam_today - 10).iso8601, end_date: guam_today.iso8601 },
                                  headers: auth_headers_for[admin]

      expect(response).to have_http_status(:ok)
      row = json[:time_entries].find { |item| item[:id] == entry.id }
      expect(row[:tax_return]).to include(id: tax_return.id, tax_year: 2026)
      expect(row[:client]).to include(id: client.id)
      expect(task.reload.linked_time_entry_id).to eq(entry.id)
      expect(entry.reload).to have_attributes(tax_return_id: tax_return.id, client_id: client.id)

      delete "/api/v1/admin/timekeeping_handoffs/#{worker.id}", headers: auth_headers_for[admin]
      expect(task.reload.linked_time_entry_id).to eq(entry.id)
    end
  end

  describe "report coverage metadata" do
    it "adds moved-worker coverage to the Payroll time summary without changing totals" do
      entry = create(:time_entry, user: worker, work_date: Date.new(2026, 6, 17), status: "completed", approval_status: "approved")
      baseline = with_env("PAYROLL_TIME_HANDOFF_ENABLED" => nil) do
        Payroll::TimeSummaryBuilder.new(start_date: "2026-06-16", end_date: "2026-06-30").call
      end
      move!(worker, on: Date.new(2026, 6, 20))

      report = Payroll::TimeSummaryBuilder.new(start_date: "2026-06-16", end_date: "2026-06-30").call

      expect(report[:timekeeping_handoff][:moved_workers]).to contain_exactly(
        include(user_id: worker.id, moved_on: "2026-06-20", covered_until: "2026-06-19")
      )
      expect(report.except(:timekeeping_handoff, :generated_at)).to eq(baseline.except(:generated_at))
      expect(report[:employees].first[:entries_count]).to eq(1)
      expect(entry.reload).to be_present
    end

    it "adds the note to the admin hours report only when a moved date is in range" do
      move!(worker, on: Date.new(2026, 6, 20))

      get "/api/v1/admin/hours_report", params: { start_date: "2026-06-16", end_date: "2026-06-30" },
                                        headers: auth_headers_for[admin]
      expect(json[:timekeeping_handoff][:moved_workers].first).to include(user_id: worker.id)

      get "/api/v1/admin/hours_report", params: { start_date: "2026-05-01", end_date: "2026-05-31" },
                                        headers: auth_headers_for[admin]
      expect(json).not_to have_key(:timekeeping_handoff)
    end

    it "scopes the admin hours report note to the filtered employee" do
      move!(worker, on: Date.new(2026, 6, 20))

      get "/api/v1/admin/hours_report", params: { start_date: "2026-06-16", end_date: "2026-06-30", user_id: other_worker.id },
                                        headers: auth_headers_for[admin]
      expect(response).to have_http_status(:ok)
      expect(json).not_to have_key(:timekeeping_handoff)

      get "/api/v1/admin/hours_report", params: { start_date: "2026-06-16", end_date: "2026-06-30", user_id: worker.id },
                                        headers: auth_headers_for[admin]
      expect(json[:timekeeping_handoff][:moved_workers].map { |row| row[:user_id] }).to eq([ worker.id ])
      expect(json[:timekeeping_handoff][:moved_workers].first).not_to have_key(:range_includes_payroll_time)
    end
  end
end
