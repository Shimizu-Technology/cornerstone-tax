# frozen_string_literal: true

require "rails_helper"

RSpec.describe Admin::UserRoleTransitionService do
  let(:admin) { create(:user, :admin, first_name: "Dafne") }
  let(:payroll_issuer) { "https://payroll.clerk.accounts.dev" }

  around do |example|
    original = ENV["PAYROLL_SHARED_STAFF_LOGIN_ENABLED"]
    ENV["PAYROLL_SHARED_STAFF_LOGIN_ENABLED"] = "true"
    example.run
  ensure
    original.nil? ? ENV.delete("PAYROLL_SHARED_STAFF_LOGIN_ENABLED") : ENV["PAYROLL_SHARED_STAFF_LOGIN_ENABLED"] = original
  end

  it "audits employee <-> admin transitions and rejects self-role changes or invalid roles" do
    employee = create(:user, :employee)

    result = described_class.call(user: employee, actor: admin, requested_role: "admin")
    expect(result).to be_success
    expect(employee.reload.role).to eq("admin")
    log = AuditLog.where(auditable: employee, action: "updated").last
    expect(log.changes_made).to eq("role" => { "from" => "employee", "to" => "admin" })

    self_result = described_class.call(user: admin, actor: admin, requested_role: "employee")
    expect(self_result).not_to be_success
    expect(self_result.error).to eq("You cannot change your own role")

    invalid_result = described_class.call(user: employee, actor: admin, requested_role: "owner")
    expect(invalid_result).not_to be_success
    expect(invalid_result.error).to eq("Role must be admin, employee, or client")
  end

  it "requires both unlink_payroll_identity and confirm_payroll_grant_revoked on staff -> client, tombstones the grant, and writes scalar audit changes" do
    client = Client.create!(first_name: "Unlink", last_name: "Test", email: "unlink.service@example.com", phone: "671-555-0141")
    migrated = create(
      :user,
      :employee,
      client: client,
      clerk_id: "user_tax_unlink_svc",
      email: "unlink.service@example.com",
      flexible_hours: true,
      payroll_clerk_id: "user_payroll_unlink_svc",
      payroll_issuer: payroll_issuer,
      payroll_user_id: 951,
      payroll_grant_id: 7501,
      shared_staff_login_migrated_at: 1.day.ago
    )

    missing_unlink = described_class.call(user: migrated, actor: admin, requested_role: "client")
    expect(missing_unlink).not_to be_success
    expect(missing_unlink.error_code).to eq("payroll_identity_unlink_required")

    missing_confirm = described_class.call(
      user: migrated,
      actor: admin,
      requested_role: "client",
      unlink_payroll_identity: true
    )
    expect(missing_confirm).not_to be_success
    expect(missing_confirm.error_code).to eq("payroll_grant_revocation_confirmation_required")
    expect(migrated.reload.role).to eq("employee")
    expect(migrated.payroll_grant_id).to eq(7501)

    result = described_class.call(
      user: migrated,
      actor: admin,
      requested_role: "client",
      unlink_payroll_identity: true,
      confirm_payroll_grant_revoked: true
    )
    expect(result).to be_success

    migrated.reload
    expect(migrated.role).to eq("client")
    expect(migrated.flexible_hours).to eq(false)
    expect(migrated.payroll_clerk_id).to be_nil
    expect(migrated.payroll_issuer).to be_nil
    expect(migrated.payroll_user_id).to be_nil
    expect(migrated.payroll_grant_id).to be_nil
    expect(migrated.shared_staff_login_migrated_at).to be_nil
    expect(migrated.unlinked_payroll_grant_ids).to eq([ 7501 ])
    expect(migrated.last_unlinked_payroll_user_id).to eq(951)

    role_log = AuditLog.where(auditable: migrated, action: "updated").find { |l| l.changes_made&.key?("role") }
    expect(role_log.changes_made["role"]).to eq("from" => "employee", "to" => "client")
    expect(role_log.changes_made["payroll_clerk_id"]).to eq("from" => "user_payroll_unlink_svc", "to" => nil)
    expect(role_log.changes_made["payroll_issuer"]).to eq("from" => payroll_issuer, "to" => nil)
    expect(role_log.changes_made["payroll_user_id"]).to eq("from" => 951, "to" => nil)
    expect(role_log.changes_made["payroll_grant_id"]).to eq("from" => 7501, "to" => nil)
    expect(role_log.changes_made["shared_staff_login_migrated_at"]["to"]).to be_nil
    expect(role_log.changes_made).not_to have_key("payroll_identity")
    role_log.changes_made.each_value do |change|
      expect(change["from"]).not_to be_a(Hash)
      expect(change["from"]).not_to be_a(Array)
      expect(change["to"]).not_to be_a(Hash)
      expect(change["to"]).not_to be_a(Array)
    end
  end

  it "rolls back the user mutation atomically if AuditLog writing fails" do
    employee = create(:user, :employee)
    allow(AuditLog).to receive(:log).and_raise("audit failure")

    expect {
      described_class.call(user: employee, actor: admin, requested_role: "admin")
    }.to raise_error("audit failure")

    expect(employee.reload.role).to eq("employee")
  end
end
