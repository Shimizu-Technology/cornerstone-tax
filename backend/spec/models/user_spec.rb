# frozen_string_literal: true

require "rails_helper"

RSpec.describe User, type: :model do
  describe "employment lifecycle" do
    let(:admin) { create(:user, :admin) }
    let(:employee) { create(:user, :employee) }

    it "terminates and reactivates without changing identity" do
      original_clerk_id = employee.clerk_id

      employee.terminate!(by: admin, effective_on: Date.current, reason: "Season ended")

      expect(employee).to be_terminated
      expect(employee.termination_effective_on).to eq(Date.current)
      expect(employee.terminated_by).to eq(admin)
      expect(employee.clerk_id).to eq(original_clerk_id)

      employee.reactivate!

      expect(employee).to be_employment_active
      expect(employee.terminated_at).to be_nil
      expect(employee.termination_effective_on).to be_nil
      expect(employee.terminated_by).to be_nil
    end

    it "excludes terminated people only from the active staff scope" do
      employee.terminate!(by: admin)

      expect(User.staff).to include(employee)
      expect(User.active_staff).not_to include(employee)
    end

    it "rejects duplicate lifecycle transitions without overwriting termination metadata" do
      employee.terminate!(by: admin, reason: "Original reason")
      terminated_at = employee.terminated_at

      expect { employee.terminate!(by: create(:user, :admin), reason: "Replacement reason") }
        .to raise_error(ActiveRecord::RecordInvalid)

      employee.reload
      expect(employee.termination_reason).to eq("Original reason")
      expect(employee.terminated_at).to eq(terminated_at)
    end

    it "blocks hard deletion" do
      expect(employee.destroy).to eq(false)
      expect(employee.errors.full_messages).to include("Users cannot be permanently deleted; terminate or deactivate the account instead")
      expect(User.exists?(employee.id)).to eq(true)
    end
  end

  describe "payroll shared staff identity" do
    let(:payroll_issuer) { "https://payroll.clerk.accounts.dev" }

    it "links payroll identity on staff while preserving legacy clerk_id" do
      staff = create(:user, :employee, clerk_id: "user_legacy_tax_1")

      staff.update!(
        payroll_clerk_id: "user_payroll_1",
        payroll_issuer: "#{payroll_issuer}/",
        payroll_user_id: 42,
        shared_staff_login_migrated_at: Time.current
      )

      expect(staff.reload.clerk_id).to eq("user_legacy_tax_1")
      expect(staff.payroll_clerk_id).to eq("user_payroll_1")
      expect(staff.payroll_user_id).to eq(42)
      expect(staff.payroll_issuer).to eq(payroll_issuer)
      expect(staff).to be_payroll_identity_linked
      expect(staff).to be_shared_staff_migrated
    end

    it "rejects invalid nonblank payroll_issuer values" do
      staff = build(:user, :employee, payroll_clerk_id: "user_payroll_invalid_iss", payroll_issuer: "not-a-url")
      expect(staff).not_to be_valid
      expect(staff.errors[:payroll_issuer]).to include("must be a valid http(s) URL")

      ftp_staff = build(:user, :employee, payroll_clerk_id: "user_payroll_ftp", payroll_issuer: "ftp://payroll.example.com")
      expect(ftp_staff).not_to be_valid
      expect(ftp_staff.errors[:payroll_issuer]).to include("must be a valid http(s) URL")
    end

    it "rejects payroll identity fields or migration marker when clerk_id is blank or pending_" do
      pending_linked = build(
        :user,
        :employee,
        clerk_id: "pending_staff_1",
        payroll_clerk_id: "user_payroll_pending",
        payroll_issuer: payroll_issuer
      )
      expect(pending_linked).not_to be_valid
      expect(pending_linked.errors[:base]).to include("Payroll shared staff identity requires a bound Tax clerk_id")

      pending_migrated = build(
        :user,
        :employee,
        clerk_id: "pending_staff_2",
        shared_staff_login_migrated_at: Time.current
      )
      expect(pending_migrated).not_to be_valid
      expect(pending_migrated.errors[:base]).to include("Payroll shared staff identity requires a bound Tax clerk_id")

      blank_clerk_migrated = build(
        :user,
        :employee,
        clerk_id: "",
        payroll_user_id: 55
      )
      expect(blank_clerk_migrated).not_to be_valid
      expect(blank_clerk_migrated.errors[:base]).to include("Payroll shared staff identity requires a bound Tax clerk_id")
    end

    it "rejects payroll identity fields on client accounts at model and DB level" do
      client_user = create(:user, role: "client")

      client_user.payroll_clerk_id = "user_payroll_client"
      client_user.payroll_issuer = payroll_issuer
      expect(client_user).not_to be_valid

      expect {
        client_user.update_columns(
          payroll_clerk_id: "user_payroll_client",
          payroll_issuer: payroll_issuer
        )
      }.to raise_error(ActiveRecord::StatementInvalid)
    end

    it "requires payroll_clerk_id and payroll_issuer as a pair at model and DB level" do
      staff = create(:user, :employee)

      staff.payroll_clerk_id = "user_payroll_only"
      expect(staff).not_to be_valid

      expect {
        staff.update_columns(payroll_clerk_id: "user_payroll_only", payroll_issuer: nil)
      }.to raise_error(ActiveRecord::StatementInvalid)

      staff.payroll_clerk_id = nil
      staff.payroll_issuer = payroll_issuer
      expect(staff).not_to be_valid
    end

    it "rejects pending placeholders for payroll_clerk_id" do
      staff = build(:user, :employee, payroll_clerk_id: "pending_123", payroll_issuer: payroll_issuer)
      expect(staff).not_to be_valid
      expect(staff.errors[:payroll_clerk_id]).to include("cannot be a pending placeholder")
    end

    it "enforces uniqueness for non-null payroll_clerk_id and payroll_user_id" do
      create(:user, :employee, payroll_clerk_id: "user_payroll_dup", payroll_issuer: payroll_issuer, payroll_user_id: 99)

      dup_clerk = build(:user, :admin, payroll_clerk_id: "user_payroll_dup", payroll_issuer: payroll_issuer, payroll_user_id: 100)
      expect(dup_clerk).not_to be_valid

      dup_user = build(:user, :admin, payroll_clerk_id: "user_payroll_other", payroll_issuer: payroll_issuer, payroll_user_id: 99)
      expect(dup_user).not_to be_valid

      # Multiple users with nil payroll fields remain valid
      expect(create(:user, :employee)).to be_persisted
      expect(create(:user, :employee)).to be_persisted
    end

    it "supports first-time payroll_only_ staff accounts before and after Payroll linking" do
      first_time_staff = create(
        :user,
        :employee,
        clerk_id: User.generate_payroll_only_clerk_id
      )

      expect(first_time_staff).to be_payroll_only_staff
      expect(first_time_staff).to be_awaiting_payroll_link
      expect(first_time_staff).to be_pending_invite
      expect(first_time_staff).not_to be_activated_identity
      expect(first_time_staff.identity_mode).to eq("payroll_only")
      expect(User.pending_identity).to include(first_time_staff)
      expect(User.activated_identity).not_to include(first_time_staff)

      first_time_staff.update!(
        payroll_clerk_id: "user_payroll_first_time_1",
        payroll_issuer: payroll_issuer,
        payroll_user_id: 777,
        shared_staff_login_migrated_at: Time.current
      )

      expect(first_time_staff).to be_payroll_identity_linked
      expect(first_time_staff).not_to be_awaiting_payroll_link
      expect(first_time_staff).not_to be_pending_invite
      expect(first_time_staff).to be_activated_identity
      expect(User.activated_identity).to include(first_time_staff)
      expect(User.pending_identity).not_to include(first_time_staff)
    end

    it "rejects payroll_only_ sentinel clerk_id on client accounts at model and DB level" do
      client_with_sentinel = build(
        :user,
        role: "client",
        clerk_id: User.generate_payroll_only_clerk_id
      )
      expect(client_with_sentinel).not_to be_valid
      expect(client_with_sentinel.errors[:base]).to include("Payroll-only staff accounts cannot be assigned the client role")

      staff = create(:user, :employee, clerk_id: User.generate_payroll_only_clerk_id)
      expect {
        staff.update_columns(role: "client")
      }.to raise_error(ActiveRecord::StatementInvalid)
    end

    it "rejects payroll_only_ sentinel prefix for payroll_clerk_id" do
      staff = build(
        :user,
        :employee,
        payroll_clerk_id: "payroll_only_forged",
        payroll_issuer: payroll_issuer
      )
      expect(staff).not_to be_valid
      expect(staff.errors[:payroll_clerk_id]).to include("cannot use the payroll_only_ sentinel prefix")
    end

    it "validates payroll_grant_id uniqueness, positivity, staff-only constraint, and tracks unlinked grants" do
      staff_a = create(:user, :employee, payroll_grant_id: 4001)
      expect(staff_a).to be_persisted
      expect(staff_a).to be_has_payroll_shared_identity

      dup_grant = build(:user, :admin, payroll_grant_id: 4001)
      expect(dup_grant).not_to be_valid

      non_positive = build(:user, :employee, payroll_grant_id: 0)
      expect(non_positive).not_to be_valid

      staff_a.update!(unlinked_payroll_grant_ids: [ 3999, 4000 ])
      expect(staff_a.payroll_grant_unlinked?(3999)).to eq(true)
      expect(staff_a.payroll_grant_unlinked?("4000")).to eq(true)
      expect(staff_a.payroll_grant_unlinked?(4001)).to eq(false)
      expect(staff_a.payroll_grant_unlinked?(nil)).to eq(false)

      client_user = create(:user, role: "client")
      client_user.payroll_grant_id = 4002
      expect(client_user).not_to be_valid
      expect {
        client_user.update_columns(payroll_grant_id: 4002)
      }.to raise_error(ActiveRecord::StatementInvalid)
    end
  end
end
