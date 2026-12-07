# frozen_string_literal: true

require "rails_helper"

RSpec.describe Admin::LinkLegacyStaffPayrollIdentityService do
  let(:tax_issuer) { "https://tax.clerk.accounts.dev" }
  let(:payroll_issuer) { "https://payroll.clerk.accounts.dev" }
  let(:service) { described_class }

  around do |example|
    original = %w[CLERK_ISSUER CLERK_JWKS_URL PAYROLL_CLERK_ISSUER].index_with { |key| ENV[key] }
    ENV["CLERK_ISSUER"] = tax_issuer
    ENV.delete("CLERK_JWKS_URL")
    ENV["PAYROLL_CLERK_ISSUER"] = payroll_issuer
    example.run
  ensure
    original.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
  end

  let!(:legacy_admin) { create(:user, :admin, clerk_id: "user_tax_legacy_admin", email: "legacy.admin@example.com") }
  let!(:legacy_employee) { create(:user, :employee, clerk_id: "user_tax_legacy_employee", email: "legacy.employee@example.com") }
  let(:actor) { create(:user, :admin, clerk_id: "user_tax_actor") }

  def link(user: legacy_admin, **overrides)
    service.call(
      **{
        tax_user_id: user.id,
        payroll_user_id: 501,
        payroll_grant_id: 601,
        payroll_clerk_id: "user_payroll_legacy_admin",
        expected_tax_role: user.role,
        actor: actor
      }.merge(overrides)
    )
  end

  def expect_refusal(error_class, pattern, &block)
    audit_logs_before = AuditLog.count
    expect(&block).to raise_error(error_class, pattern)
    expect(AuditLog.count).to eq(audit_logs_before)
  end

  describe "linking" do
    it "links an existing legacy admin, keeps the legacy clerk_id, and audits the change" do
      result = nil
      expect { result = link }.to change(AuditLog, :count).by(1)

      expect(result.status).to eq(:linked)
      expect(result).to be_changed

      user = legacy_admin.reload
      expect(user.clerk_id).to eq("user_tax_legacy_admin")
      expect(user.payroll_clerk_id).to eq("user_payroll_legacy_admin")
      expect(user.payroll_issuer).to eq(payroll_issuer)
      expect(user.payroll_user_id).to eq(501)
      expect(user.payroll_grant_id).to eq(601)
      expect(user.shared_staff_login_migrated_at).to be_present
      expect(user.identity_mode).to eq("payroll_migrated")

      log = AuditLog.order(:id).last
      expect(log.auditable).to eq(user)
      expect(log.action).to eq("updated")
      expect(log.user).to eq(actor)
      expect(log.metadata).to include("Pre-flip legacy staff shared login link")
      changes = log.changes_made
      expect(changes.dig("payroll_clerk_id", "to")).to eq("user_payroll_legacy_admin")
      expect(changes.dig("payroll_clerk_id", "from")).to be_nil
      expect(changes.dig("payroll_issuer", "to")).to eq(payroll_issuer)
      expect(changes.dig("payroll_user_id", "to")).to eq(501)
      expect(changes.dig("payroll_grant_id", "to")).to eq(601)
      expect(changes).to have_key("shared_staff_login_migrated_at")
      expect(changes["expected_tax_role"]).to eq("admin")
      expect(changes["legacy_clerk_id_preserved"]).to eq(true)
    end

    it "links an existing legacy employee with a custom reason and no actor" do
      result = link(
        user: legacy_employee,
        payroll_user_id: 502,
        payroll_grant_id: 602,
        payroll_clerk_id: "user_payroll_legacy_employee",
        actor: nil,
        reason: "  Approved by Leon  "
      )

      expect(result.status).to eq(:linked)
      user = legacy_employee.reload
      expect(user.clerk_id).to eq("user_tax_legacy_employee")
      expect(user.payroll_clerk_id).to eq("user_payroll_legacy_employee")
      expect(user.identity_mode).to eq("payroll_migrated")

      log = AuditLog.order(:id).last
      expect(log.user).to be_nil
      expect(log.metadata).to include("Reason: Approved by Leon")
    end

    it "uses PAYROLL_CLERK_ISSUER by default and normalizes an explicit issuer" do
      link(payroll_issuer: "HTTPS://Payroll.Clerk.Accounts.dev/")
      expect(legacy_admin.reload.payroll_issuer).to eq(payroll_issuer)
    end

    it "accepts numeric strings for ids and strips the Payroll clerk id" do
      link(tax_user_id: legacy_admin.id.to_s, payroll_user_id: "501", payroll_grant_id: "601", payroll_clerk_id: "  user_payroll_x  ")
      user = legacy_admin.reload
      expect(user.payroll_clerk_id).to eq("user_payroll_x")
      expect(user.payroll_user_id).to eq(501)
    end
  end

  describe "idempotency" do
    it "returns :already_linked for identical values without touching the timestamp or auditing again" do
      link
      original_migrated_at = legacy_admin.reload.shared_staff_login_migrated_at

      result = nil
      expect { result = link }.not_to change(AuditLog, :count)

      expect(result.status).to eq(:already_linked)
      expect(result).not_to be_changed
      expect(legacy_admin.reload.shared_staff_login_migrated_at).to eq(original_migrated_at)
    end
  end

  describe "dry run" do
    it "validates and reports :dry_run_link while persisting nothing" do
      result = nil
      expect { result = link(dry_run: true) }.not_to change(AuditLog, :count)

      expect(result.status).to eq(:dry_run_link)
      expect(result).not_to be_changed
      expect(result).to be_dry_run

      user = User.find(legacy_admin.id)
      expect(user.has_payroll_shared_identity?).to be(false)
      expect(user.identity_mode).to eq("legacy")
      expect(user.clerk_id).to eq("user_tax_legacy_admin")
    end

    it "returns a reloaded user and the normalized identity on the result" do
      result = link(dry_run: true, payroll_issuer: "HTTPS://Payroll.Clerk.Accounts.dev/")

      expect(result.user.payroll_clerk_id).to be_nil
      expect(result.user.payroll_user_id).to be_nil
      expect(result.user.shared_staff_login_migrated_at).to be_nil
      expect(result.user.changed?).to be(false)
      expect(result.payroll_issuer).to eq(payroll_issuer)
      expect(result.payroll_user_id).to eq(501)
      expect(result.payroll_grant_id).to eq(601)
      expect(result.migrated_at).to be_present
    end

    it "still rolls back when the caller already holds an open transaction" do
      result = nil
      User.transaction do
        expect { result = link(dry_run: true) }.not_to change(AuditLog, :count)
      end

      expect(result).to be_dry_run
      expect(User.find(legacy_admin.id).has_payroll_shared_identity?).to be(false)
    end

    it "exposes the normalized identity on a real link too" do
      result = link
      expect(result.payroll_issuer).to eq(payroll_issuer)
      expect(result.payroll_user_id).to eq(501)
      expect(result.payroll_grant_id).to eq(601)
    end

    it "reports :already_linked on an identical existing link and leaves it alone" do
      link
      migrated_at = legacy_admin.reload.shared_staff_login_migrated_at

      result = nil
      expect { result = link(dry_run: true) }.not_to change(AuditLog, :count)
      expect(result.status).to eq(:already_linked)
      expect(legacy_admin.reload.shared_staff_login_migrated_at).to eq(migrated_at)
    end

    it "still surfaces uniqueness collisions and changes nothing" do
      create(:user, :employee, payroll_clerk_id: "user_payroll_legacy_admin", payroll_issuer: payroll_issuer,
                               payroll_user_id: 9, payroll_grant_id: 19, shared_staff_login_migrated_at: 1.day.ago)

      expect_refusal(described_class::ConflictError, /already holds/) { link(dry_run: true) }
      expect(User.find(legacy_admin.id).has_payroll_shared_identity?).to be(false)
    end

    it "still refuses invalid targets" do
      legacy_admin.terminate!(by: actor, reason: "gone")
      expect { link(dry_run: true) }.to raise_error(described_class::ConflictError, /terminated/)
    end
  end

  describe "actor" do
    it "refuses a non-admin actor" do
      employee = create(:user, :employee, clerk_id: "user_tax_plain_employee")
      expect_refusal(described_class::ValidationError, /must be an admin/) { link(actor: employee) }
    end

    it "refuses a terminated actor" do
      actor.terminate!(by: legacy_employee, reason: "gone")
      expect_refusal(described_class::ValidationError, /is terminated/) { link(actor: actor) }
    end

    it "refuses an unsaved or non-User actor" do
      expect_refusal(described_class::ValidationError, /persisted Tax user/) { link(actor: User.new(role: "admin")) }
      expect_refusal(described_class::ValidationError, /persisted Tax user/) { link(actor: "admin") }
    end

    it "allows a nil actor" do
      expect(link(actor: nil).status).to eq(:linked)
    end
  end

  describe "refusals" do
    it "refuses a missing user" do
      expect_refusal(described_class::NotFoundError, /was not found/) { link(tax_user_id: User.maximum(:id) + 100) }
    end

    it "refuses a terminated user" do
      legacy_admin.terminate!(by: actor, reason: "gone")
      expect_refusal(described_class::ConflictError, /terminated/) { link }
      expect(legacy_admin.reload.has_payroll_shared_identity?).to be(false)
    end

    it "refuses a client user" do
      client_record = Client.create!(first_name: "Portal", last_name: "Client", email: "portal@example.com", phone: "671-555-0100")
      client_user = create(:user, role: "client", client: client_record, clerk_id: "user_tax_client")
      expect_refusal(described_class::ConflictError, /only staff accounts/) do
        link(user: client_user, expected_tax_role: "admin")
      end
    end

    it "refuses a pending legacy invite" do
      pending_user = create(:user, :employee, clerk_id: User.generate_pending_clerk_id)
      expect_refusal(described_class::ConflictError, /pending invite/) { link(user: pending_user) }
    end

    it "refuses a payroll-only staff account" do
      payroll_only = create(:user, :employee, clerk_id: User.generate_payroll_only_clerk_id)
      expect_refusal(described_class::ConflictError, /Payroll-only/) { link(user: payroll_only) }
    end

    it "refuses an expected_tax_role mismatch and an invalid role" do
      expect_refusal(described_class::ConflictError, /expected employee, actual admin/) do
        link(expected_tax_role: "employee")
      end
      expect_refusal(described_class::ValidationError, /expected_tax_role must be one of/) do
        link(expected_tax_role: "client")
      end
      expect_refusal(described_class::ValidationError, /expected_tax_role must be one of/) do
        link(expected_tax_role: nil)
      end
    end

    it "refuses a previously unlinked grant" do
      legacy_admin.update!(unlinked_payroll_grant_ids: [ 601 ])
      expect_refusal(described_class::ConflictError, /previously unlinked or revoked/) { link }
    end

    it "refuses the Payroll user that was last unlinked when no grant ids remain" do
      legacy_admin.update!(last_unlinked_payroll_user_id: 501, unlinked_payroll_grant_ids: [])
      expect_refusal(described_class::ConflictError, /Payroll user 501 was previously unlinked/) { link }
      expect(legacy_admin.reload.has_payroll_shared_identity?).to be(false)
    end

    it "allows a different Payroll user after an earlier one was unlinked" do
      legacy_admin.update!(last_unlinked_payroll_user_id: 777, unlinked_payroll_grant_ids: [])
      expect(link.status).to eq(:linked)
    end

    it "refuses a Payroll clerk id equal to the legacy Tax clerk id" do
      expect_refusal(described_class::ConflictError, /distinct from the legacy Tax clerk_id/) do
        link(payroll_clerk_id: "user_tax_legacy_admin")
      end
    end

    %w[pending_abc payroll_only_abc].each do |sentinel|
      it "refuses the #{sentinel.split('_').first} sentinel prefix on the Payroll clerk id" do
        expect_refusal(described_class::ValidationError, /sentinel prefixes/) { link(payroll_clerk_id: sentinel) }
      end
    end

    it "refuses a blank Payroll clerk id" do
      expect_refusal(described_class::ValidationError, /payroll_clerk_id is required/) { link(payroll_clerk_id: "  ") }
    end

    context "when the user already carries a Payroll identity" do
      before { link }

      it "refuses a different payroll_clerk_id" do
        expect_refusal(described_class::ConflictError, /differs on payroll_clerk_id/) do
          link(payroll_clerk_id: "user_payroll_other")
        end
      end

      it "refuses a different payroll_user_id" do
        expect_refusal(described_class::ConflictError, /differs on payroll_user_id/) { link(payroll_user_id: 777) }
      end

      it "refuses a different payroll_grant_id" do
        expect_refusal(described_class::ConflictError, /differs on payroll_grant_id/) { link(payroll_grant_id: 777) }
      end

      it "refuses a different payroll_issuer" do
        ENV.delete("PAYROLL_CLERK_ISSUER")
        expect_refusal(described_class::ConflictError, /differs on payroll_issuer/) do
          link(payroll_issuer: "https://other-payroll.clerk.accounts.dev")
        end
      end

      it "never rewrites the existing link on a conflict" do
        before_attrs = legacy_admin.reload.attributes.slice(
          "payroll_clerk_id", "payroll_issuer", "payroll_user_id", "payroll_grant_id", "shared_staff_login_migrated_at"
        )
        expect { link(payroll_clerk_id: "user_payroll_other") }.to raise_error(described_class::ConflictError)
        expect(legacy_admin.reload.attributes.slice(*before_attrs.keys)).to eq(before_attrs)
      end
    end

    it "refuses a partial, inconsistent existing identity even when the supplied fields match" do
      legacy_admin.update_columns(payroll_user_id: 501)
      expect_refusal(described_class::ConflictError, /differs on payroll_clerk_id, payroll_issuer, and payroll_grant_id/) { link }
    end

    it "refuses an identical identity that is missing its migrated timestamp" do
      link
      legacy_admin.update_columns(shared_staff_login_migrated_at: nil)
      expect_refusal(described_class::ConflictError, /only partially linked/) { link }
    end

    context "when another Tax user already owns part of the identity" do
      let!(:owner) do
        create(:user, :employee,
               clerk_id: "user_tax_owner", payroll_clerk_id: "user_payroll_owner", payroll_issuer: payroll_issuer,
               payroll_user_id: 900, payroll_grant_id: 901, shared_staff_login_migrated_at: 1.day.ago)
      end

      it "refuses a taken payroll_clerk_id and names the holder's Tax user id" do
        expect_refusal(described_class::ConflictError, /Another Tax user \(##{owner.id}\) already holds/) do
          link(payroll_clerk_id: "user_payroll_owner")
        end
      end

      it "refuses a taken payroll_user_id and names the holder's Tax user id" do
        expect_refusal(described_class::ConflictError, /Another Tax user \(##{owner.id}\) already holds/) do
          link(payroll_user_id: 900)
        end
      end

      it "refuses a taken payroll_grant_id and names the holder's Tax user id" do
        expect_refusal(described_class::ConflictError, /Another Tax user \(##{owner.id}\) already holds/) do
          link(payroll_grant_id: 901)
        end
      end

      it "never puts a Clerk id in the conflict message" do
        expect { link(payroll_clerk_id: "user_payroll_owner") }.to raise_error(described_class::ConflictError) do |error|
          expect(error.message).not_to include("user_payroll_owner")
          expect(error.message).not_to include("user_tax_owner")
        end
      end

      it "maps a database-level unique violation to a ConflictError" do
        allow_any_instance_of(User).to receive(:update!).and_raise(ActiveRecord::RecordNotUnique)
        expect_refusal(described_class::ConflictError, /already holds/) { link(payroll_user_id: 900) }
      end

      it "maps an invalid audit row to a ValidationError rather than a uniqueness conflict" do
        allow(AuditLog).to receive(:log).and_raise(ActiveRecord::RecordInvalid.new(AuditLog.new))
        expect(User.where(payroll_user_id: 501)).to be_empty
        expect { link }.to raise_error(described_class::ValidationError, /AuditLog validation/)
        expect(legacy_admin.reload.has_payroll_shared_identity?).to be(false)
      end
    end

    context "with issuer problems" do
      it "refuses a blank issuer when PAYROLL_CLERK_ISSUER is unset" do
        ENV.delete("PAYROLL_CLERK_ISSUER")
        expect_refusal(described_class::ValidationError, /payroll_issuer is required/) { link }
      end

      it "refuses an explicit issuer that differs from a configured PAYROLL_CLERK_ISSUER" do
        expect_refusal(described_class::ValidationError, /must match PAYROLL_CLERK_ISSUER/) do
          link(payroll_issuer: "https://other-payroll.clerk.accounts.dev")
        end
        expect(legacy_admin.reload.has_payroll_shared_identity?).to be(false)
      end

      it "accepts an explicit issuer when PAYROLL_CLERK_ISSUER is unset" do
        ENV.delete("PAYROLL_CLERK_ISSUER")
        link(payroll_issuer: "https://other-payroll.clerk.accounts.dev")
        expect(legacy_admin.reload.payroll_issuer).to eq("https://other-payroll.clerk.accounts.dev")
      end

      it "refuses an invalid issuer" do
        expect_refusal(described_class::ValidationError, /valid http\(s\) URL/) { link(payroll_issuer: "not a url") }
        expect_refusal(described_class::ValidationError, /valid http\(s\) URL/) { link(payroll_issuer: "ftp://payroll.example.com") }
      end

      it "refuses the Tax Clerk issuer, however it is spelled" do
        expect_refusal(described_class::ValidationError, /distinct from the Tax Clerk issuer/) do
          link(payroll_issuer: "#{tax_issuer}/")
        end
        ENV["PAYROLL_CLERK_ISSUER"] = tax_issuer
        expect_refusal(described_class::ValidationError, /distinct from the Tax Clerk issuer/) { link }
      end
    end

    context "with invalid ids" do
      [
        nil, "", "  ", 0, -3, "abc", "1.5", 2.5, "-4", [ 1 ], "12abc", "1e3", "0x10",
        9_223_372_036_854_775_808, "9223372036854775808"
      ].each do |bad|
        %i[tax_user_id payroll_user_id payroll_grant_id].each do |field|
          it "refuses #{field}=#{bad.inspect}" do
            expect_refusal(described_class::ValidationError, /#{field} must be a positive integer/) do
              link(field => bad)
            end
          end
        end
      end
    end
  end
end
