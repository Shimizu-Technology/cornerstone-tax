# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("spec/support/concurrency_helpers").to_s

RSpec.describe "Shared staff binding and re-invitation races", type: :request do
  self.use_transactional_tests = false
  include ConcurrencyHelpers

  let(:tax_issuer) { "https://tax.clerk.accounts.dev" }
  let(:payroll_issuer) { "https://payroll.clerk.accounts.dev" }
  let(:allowed_origin) { "https://tax.cornerstone.example.com" }

  around do |example|
    env_keys = %w[
      CLERK_ISSUER
      PAYROLL_CLERK_ISSUER
      PAYROLL_SHARED_STAFF_LOGIN_ENABLED
      PAYROLL_STAFF_ALLOWED_ORIGINS
      PAYROLL_API_BASE_URL
      TAX_STAFF_AUTH_SHARED_SECRET
    ]
    original = env_keys.index_with { |k| ENV[k] }

    ENV["CLERK_ISSUER"] = tax_issuer
    ENV["PAYROLL_CLERK_ISSUER"] = payroll_issuer
    ENV["PAYROLL_SHARED_STAFF_LOGIN_ENABLED"] = "true"
    ENV["PAYROLL_STAFF_ALLOWED_ORIGINS"] = allowed_origin
    ENV["PAYROLL_API_BASE_URL"] = "https://payroll-api.example.com"
    ENV["TAX_STAFF_AUTH_SHARED_SECRET"] = "s" * 40

    example.run
  ensure
    original.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
  end

  let!(:admin) do
    User.create!(
      email: "race-shared-admin-#{SecureRandom.hex(4)}@example.test",
      clerk_id: "race_admin_#{SecureRandom.hex(4)}",
      first_name: "Race",
      last_name: "Admin",
      role: "admin"
    )
  end

  let!(:invited_staff) do
    User.create!(
      email: "race-first-signin-#{SecureRandom.hex(4)}@example.test",
      clerk_id: User.generate_payroll_only_clerk_id,
      first_name: "Nadia",
      last_name: "Race",
      role: "employee"
    )
  end

  after do
    AuditLog.where(auditable_type: "User", auditable_id: [ invited_staff.id, admin.id ]).delete_all
    User.where(id: [ invited_staff.id, admin.id ]).delete_all
  end

  def jwt_with_issuer(issuer, sub:)
    JWT.encode({ iss: issuer, sub: sub, exp: 10.minutes.from_now.to_i }, nil, "none")
  end

  def call_rack(method, path, body: nil, headers: {})
    env = Rack::MockRequest.env_for(
      path,
      {
        method: method,
        input: body&.to_json,
        "CONTENT_TYPE" => "application/json",
        "HTTP_HOST" => "www.example.com"
      }.merge(headers)
    )
    status, _headers, response = Rails.application.call(env)
    text = +""
    response.each { |part| text << part }
    response.close if response.respond_to?(:close)
    [ status, text.present? ? JSON.parse(text) : {} ]
  end

  before do
    # Warm lazy route loading before spawning threads
    call_rack(
      "GET",
      "/api/v1/admin/users",
      headers: { "HTTP_AUTHORIZATION" => "Bearer test_token_#{admin.id}" }
    )
  end

  it "handles two simultaneous first sign-ins for the same payroll_only_ user cleanly without error or double-audit" do
    staff_token = jwt_with_issuer(payroll_issuer, sub: "user_payroll_race_nadia")
    verification = PayrollStaffAuthClient::Result.new(
      authorized: true,
      status: :ok,
      issuer: payroll_issuer,
      clerk_id: "user_payroll_race_nadia",
      payroll_user_id: 9401,
      grant_id: 94_001,
      tax_role: "employee",
      tax_user_id: invited_staff.id,
      mfa_verified: true
    )

    arrived = 0
    mutex = Mutex.new
    cv = ConditionVariable.new

    allow(PayrollStaffAuthClient).to receive(:verify) do
      # Synchronize both threads right before resolve_payroll_user so both miss find_by and race into bind_first_time_payroll_staff
      mutex.synchronize do
        arrived += 1
        if arrived >= 2
          cv.broadcast
        else
          cv.wait(mutex, 5)
        end
      end
      verification
    end

    threads = Array.new(2) do
      Thread.new do
        call_rack(
          "POST",
          "/api/v1/auth/me",
          headers: {
            "HTTP_AUTHORIZATION" => "Bearer #{staff_token}",
            "HTTP_ORIGIN" => allowed_origin
          }
        )
      end
    end

    results = threads.map { |t| t.join(10)&.value }
    expect(results.map(&:first)).to eq([ 200, 200 ])
    expect(results.map { |_, body| body.dig("user", "id") }).to eq([ invited_staff.id, invited_staff.id ])

    invited_staff.reload
    expect(invited_staff.payroll_clerk_id).to eq("user_payroll_race_nadia")
    expect(invited_staff.payroll_issuer).to eq(payroll_issuer)
    expect(invited_staff.payroll_user_id).to eq(9401)
    expect(invited_staff.payroll_grant_id).to eq(94_001)

    audit_logs = AuditLog.where(auditable_type: "User", auditable_id: invited_staff.id, action: "updated")
    expect(audit_logs.count).to eq(1)
    expect(audit_logs.first.metadata).to include("Bound first-time shared Payroll staff identity")
  end

  it "locks the user row during re-invitation so a concurrent first-time Payroll sign-in cannot have its role overwritten" do
    reinvite = nil

    # Simulate first-time Payroll sign-in holding the row lock and binding the user before committing.
    while_holding(lambda {
      locked = User.lock(User::ROW_MUTEX).find(invited_staff.id)
      locked.update!(
        payroll_clerk_id: "user_payroll_race_bound",
        payroll_issuer: payroll_issuer,
        payroll_user_id: 9402,
        payroll_grant_id: 94_002,
        shared_staff_login_migrated_at: Time.current
      )
    }) do
      reinvite = Thread.new do
        call_rack(
          "POST",
          "/api/v1/admin/users",
          body: {
            email: invited_staff.email,
            first_name: "Nadia",
            last_name: "Escalated",
            role: "admin"
          },
          headers: {
            "HTTP_AUTHORIZATION" => "Bearer test_token_#{admin.id}"
          }
        )
      end
      expect(wait_for_lock_waiters).to be(true)
    end

    status, body = reinvite.join(10)&.value
    expect(status).to eq(422)
    expect(body["error"]).to include("already exists and has an active account")

    invited_staff.reload
    expect(invited_staff.role).to eq("employee")
    expect(invited_staff.payroll_clerk_id).to eq("user_payroll_race_bound")
    expect(invited_staff.payroll_grant_id).to eq(94_002)
  end
end
