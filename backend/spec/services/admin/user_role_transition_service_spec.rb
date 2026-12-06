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

  it "supports staff -> staff Payroll unlink with revocation confirmation, tombstoning, clerk_id rotation for payroll_only staff, and scalar audit logs" do
    original_clerk_id = User.generate_payroll_only_clerk_id
    payroll_only_staff = create(
      :user,
      :employee,
      clerk_id: original_clerk_id,
      email: "rebind.staff@example.com",
      payroll_clerk_id: "user_payroll_rebind_svc",
      payroll_issuer: payroll_issuer,
      payroll_user_id: 961,
      payroll_grant_id: 7601,
      shared_staff_login_migrated_at: 1.day.ago
    )

    missing_confirm = described_class.call(
      user: payroll_only_staff,
      actor: admin,
      unlink_payroll_identity: true
    )
    expect(missing_confirm).not_to be_success
    expect(missing_confirm.error_code).to eq("payroll_grant_revocation_confirmation_required")
    expect(payroll_only_staff.reload.payroll_grant_id).to eq(7601)

    result = described_class.call(
      user: payroll_only_staff,
      actor: admin,
      unlink_payroll_identity: true,
      confirm_payroll_grant_revoked: true
    )
    expect(result).to be_success

    payroll_only_staff.reload
    expect(payroll_only_staff.role).to eq("employee")
    expect(payroll_only_staff.payroll_clerk_id).to be_nil
    expect(payroll_only_staff.payroll_issuer).to be_nil
    expect(payroll_only_staff.payroll_user_id).to be_nil
    expect(payroll_only_staff.payroll_grant_id).to be_nil
    expect(payroll_only_staff.shared_staff_login_migrated_at).to be_nil
    expect(payroll_only_staff.unlinked_payroll_grant_ids).to eq([ 7601 ])
    expect(payroll_only_staff.last_unlinked_payroll_user_id).to eq(961)
    expect(payroll_only_staff.clerk_id).to start_with(User::PAYROLL_ONLY_CLERK_ID_PREFIX)
    expect(payroll_only_staff.clerk_id).not_to eq(original_clerk_id)
    expect(payroll_only_staff.awaiting_payroll_link?).to eq(true)

    unlink_log = AuditLog.where(auditable: payroll_only_staff, action: "updated").last
    expect(unlink_log.metadata).to eq("Unlinked Payroll shared staff identity")
    expect(unlink_log.changes_made["payroll_clerk_id"]).to eq("from" => "user_payroll_rebind_svc", "to" => nil)
    expect(unlink_log.changes_made["payroll_grant_id"]).to eq("from" => 7601, "to" => nil)
    expect(unlink_log.changes_made["payroll_user_id"]).to eq("from" => 961, "to" => nil)
    unlink_log.changes_made.each_value do |change|
      expect(change["from"]).not_to be_a(Hash)
      expect(change["to"]).not_to be_a(Hash)
    end
  end

  it "keeps legacy clerk_id when unlinking a migrated legacy staff account on staff -> staff update and blocks self-unlink" do
    migrated_staff = create(
      :user,
      :employee,
      clerk_id: "user_tax_legacy_keep",
      email: "legacy.keep@example.com",
      payroll_clerk_id: "user_payroll_legacy_keep",
      payroll_issuer: payroll_issuer,
      payroll_user_id: 962,
      payroll_grant_id: 7602,
      shared_staff_login_migrated_at: 1.day.ago
    )

    result = described_class.call(
      user: migrated_staff,
      actor: admin,
      requested_role: "admin",
      unlink_payroll_identity: true,
      confirm_payroll_grant_revoked: true
    )
    expect(result).to be_success

    migrated_staff.reload
    expect(migrated_staff.role).to eq("admin")
    expect(migrated_staff.clerk_id).to eq("user_tax_legacy_keep")
    expect(migrated_staff.payroll_clerk_id).to be_nil
    expect(migrated_staff.unlinked_payroll_grant_ids).to eq([ 7602 ])
    expect(migrated_staff.last_unlinked_payroll_user_id).to eq(962)

    role_log = AuditLog.where(auditable: migrated_staff, action: "updated").last
    expect(role_log.changes_made["role"]).to eq("from" => "employee", "to" => "admin")
    expect(role_log.changes_made["payroll_grant_id"]).to eq("from" => 7602, "to" => nil)
    expect(role_log.changes_made["identity_mode"]).to eq("from" => "payroll_migrated", "to" => "legacy")

    self_unlink = described_class.call(
      user: admin,
      actor: admin,
      unlink_payroll_identity: true,
      confirm_payroll_grant_revoked: true
    )
    expect(self_unlink).not_to be_success
    expect(self_unlink.error).to eq("You cannot unlink your own Payroll identity")
  end

  it "rejects explicit transition_to_shared_staff when shared login is off, preserves legacy promotion, and audits replaced clerk_id and client_id when enabled" do
    client_one = Client.create!(first_name: "Flag", last_name: "Off", email: "flag.off.promo@example.com", phone: "671-555-0142")
    client_user = create(:user, role: "client", client: client_one, clerk_id: "user_tax_client_flag_off", email: "flag.off.promo@example.com")

    ENV["PAYROLL_SHARED_STAFF_LOGIN_ENABLED"] = "false"
    blocked = described_class.call(
      user: client_user,
      actor: admin,
      requested_role: "employee",
      transition_to_shared_staff: true
    )
    expect(blocked).not_to be_success
    expect(blocked.error_code).to eq("shared_staff_login_disabled")
    expect(client_user.reload.role).to eq("client")
    expect(client_user.clerk_id).to eq("user_tax_client_flag_off")
    expect(client_user.client_id).to eq(client_one.id)

    legacy_promo = described_class.call(
      user: client_user,
      actor: admin,
      requested_role: "employee"
    )
    expect(legacy_promo).to be_success
    expect(client_user.reload.role).to eq("employee")
    expect(client_user.clerk_id).to eq("user_tax_client_flag_off")

    ENV["PAYROLL_SHARED_STAFF_LOGIN_ENABLED"] = "true"
    client_two = Client.create!(first_name: "Flag", last_name: "On", email: "flag.on.promo@example.com", phone: "671-555-0143")
    promoted_client = create(:user, role: "client", client: client_two, clerk_id: "user_tax_client_flag_on", email: "flag.on.promo@example.com")

    shared_promo = described_class.call(
      user: promoted_client,
      actor: admin,
      requested_role: "employee",
      transition_to_shared_staff: true
    )
    expect(shared_promo).to be_success
    promoted_client.reload
    expect(promoted_client.role).to eq("employee")
    expect(promoted_client.client_id).to be_nil
    expect(promoted_client.clerk_id).to start_with(User::PAYROLL_ONLY_CLERK_ID_PREFIX)

    promo_log = AuditLog.where(auditable: promoted_client, action: "updated").last
    expect(promo_log.changes_made["role"]).to eq("from" => "client", "to" => "employee")
    expect(promo_log.changes_made["clerk_id"]).to eq("from" => "user_tax_client_flag_on", "to" => promoted_client.clerk_id)
    expect(promo_log.changes_made["client_id"]).to eq("from" => client_two.id, "to" => nil)
    expect(promo_log.changes_made["identity_mode"]).to eq("from" => "legacy", "to" => "payroll_only")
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
