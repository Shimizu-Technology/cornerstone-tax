# frozen_string_literal: true

require "rails_helper"
require "rake"

RSpec.describe "tax_staff:link_legacy_identity" do
  let(:task) { Rake::Task["tax_staff:link_legacy_identity"] }
  let(:tax_issuer) { "https://tax.clerk.accounts.dev" }
  let(:payroll_issuer) { "https://payroll.clerk.accounts.dev" }
  let(:env_keys) do
    %w[
      TAX_USER_ID PAYROLL_USER_ID PAYROLL_GRANT_ID PAYROLL_CLERK_ID EXPECTED_TAX_ROLE
      PAYROLL_ISSUER ACTOR_USER_ID REASON DRY_RUN CLERK_ISSUER CLERK_JWKS_URL PAYROLL_CLERK_ISSUER
    ]
  end

  before(:all) do
    Rails.application.load_tasks unless Rake::Task.task_defined?("tax_staff:link_legacy_identity")
  end

  around do |example|
    original = env_keys.index_with { |key| ENV[key] }
    env_keys.each { |key| ENV.delete(key) }
    ENV["CLERK_ISSUER"] = tax_issuer
    ENV["PAYROLL_CLERK_ISSUER"] = payroll_issuer
    example.run
  ensure
    original.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    task.reenable
  end

  let!(:legacy_admin) { create(:user, :admin, clerk_id: "user_tax_legacy_admin", email: "legacy.admin@example.com") }
  let!(:actor) { create(:user, :admin, clerk_id: "user_tax_actor") }

  def set_env(overrides = {})
    ENV.update(
      {
        "TAX_USER_ID" => legacy_admin.id.to_s,
        "PAYROLL_USER_ID" => "501",
        "PAYROLL_GRANT_ID" => "601",
        "PAYROLL_CLERK_ID" => "user_payroll_legacy_admin",
        "EXPECTED_TAX_ROLE" => "admin"
      }.merge(overrides)
    )
  end

  def capture_stdout
    original = $stdout
    $stdout = StringIO.new
    yield
    $stdout.string
  ensure
    $stdout = original
  end

  def run_task
    task.reenable
    task.invoke
  end

  it "links the legacy account, prints a summary without the Payroll clerk id, and audits the actor" do
    set_env("ACTOR_USER_ID" => actor.id.to_s, "REASON" => "Approved for Tax cutover")

    printed = capture_stdout { run_task }
    expect(printed).not_to include("user_payroll_legacy_admin")
    expect(printed).to match(
      /LINKED.*tax_user_id:\s+#{legacy_admin.id}.*legacy.admin@example.com.*role:\s+admin.*legacy_clerk_id preserved:\s+yes.*payroll_user_id:\s+501.*payroll_grant_id:\s+601.*#{Regexp.escape(payroll_issuer)}.*migrated_at:/m
    )

    user = legacy_admin.reload
    expect(user.clerk_id).to eq("user_tax_legacy_admin")
    expect(user.payroll_clerk_id).to eq("user_payroll_legacy_admin")
    expect(user.identity_mode).to eq("payroll_migrated")

    log = AuditLog.where(auditable: user).order(:id).last
    expect(log.user).to eq(actor)
    expect(log.metadata).to include("Approved for Tax cutover")
  end

  it "validates and rolls back under DRY_RUN=true" do
    set_env("DRY_RUN" => "true")

    expect { run_task }.to output(/DRY_RUN.*rolled back/m).to_stdout
    expect(User.find(legacy_admin.id).has_payroll_shared_identity?).to be(false)
    expect(AuditLog.where(auditable_type: "User", auditable_id: legacy_admin.id)).to be_empty
  end

  %w[1 yes YES true].each do |truthy|
    it "treats DRY_RUN=#{truthy} as a dry run" do
      set_env("DRY_RUN" => " #{truthy} ")

      expect { run_task }.to output(/DRY_RUN.*rolled back/m).to_stdout
      expect(User.find(legacy_admin.id).has_payroll_shared_identity?).to be(false)
    end
  end

  [ "false", "0", "no", "" ].each do |falsy|
    it "treats DRY_RUN=#{falsy.inspect} as a real run" do
      set_env("DRY_RUN" => falsy)

      expect { run_task }.to output(/tax_staff:link_legacy_identity LINKED/).to_stdout
      expect(legacy_admin.reload.has_payroll_shared_identity?).to be(true)
    end
  end

  %w[ture yess maybe 2].each do |typo|
    it "aborts on an invalid DRY_RUN=#{typo} instead of writing" do
      set_env("DRY_RUN" => typo)

      expect { run_task }
        .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
        .and output(/DRY_RUN must be one of.*nothing was changed/).to_stderr
      expect(legacy_admin.reload.has_payroll_shared_identity?).to be(false)
      expect(AuditLog.where(auditable: legacy_admin)).to be_empty
    end
  end

  it "reports ALREADY_LINKED on an identical re-run without a second audit row" do
    set_env
    expect { run_task }.to output(/LINKED/).to_stdout
    migrated_at = legacy_admin.reload.shared_staff_login_migrated_at

    expect { run_task }.to output(/ALREADY_LINKED/).to_stdout
    expect(legacy_admin.reload.shared_staff_login_migrated_at).to eq(migrated_at)
    expect(AuditLog.where(auditable: legacy_admin).count).to eq(1)
  end

  it "fails non-zero on a conflicting existing link and leaves it untouched" do
    set_env
    expect { run_task }.to output(/LINKED/).to_stdout

    set_env("PAYROLL_CLERK_ID" => "user_payroll_somebody_else")
    expect { run_task }
      .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
      .and output(/ERROR \(ConflictError\).*differs on payroll_clerk_id/).to_stderr

    expect(legacy_admin.reload.payroll_clerk_id).to eq("user_payroll_legacy_admin")
  end

  it "fails non-zero on a role mismatch" do
    set_env("EXPECTED_TAX_ROLE" => "employee")

    expect { run_task }
      .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
      .and output(/expected employee, actual admin/).to_stderr
    expect(legacy_admin.reload.has_payroll_shared_identity?).to be(false)
  end

  it "fails non-zero when a required variable is missing" do
    set_env
    ENV.delete("PAYROLL_GRANT_ID")

    expect { run_task }
      .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
      .and output(/Missing required environment variables: PAYROLL_GRANT_ID/).to_stderr
  end

  describe "ACTOR_USER_ID" do
    it "is optional outside production" do
      set_env
      expect { run_task }.to output(/LINKED/).to_stdout
    end

    it "is required in production" do
      allow(Rails.env).to receive(:production?).and_return(true)
      set_env

      expect { run_task }
        .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
        .and output(/ACTOR_USER_ID is required in production/).to_stderr
      expect(legacy_admin.reload.has_payroll_shared_identity?).to be(false)
    end

    it "is accepted in production when provided" do
      allow(Rails.env).to receive(:production?).and_return(true)
      set_env("ACTOR_USER_ID" => actor.id.to_s)

      expect { run_task }.to output(/LINKED/).to_stdout
    end

    it "refuses an unknown actor" do
      set_env("ACTOR_USER_ID" => (User.maximum(:id) + 100).to_s)
      expect { run_task }
        .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
        .and output(/does not match any Tax user/).to_stderr
      expect(legacy_admin.reload.has_payroll_shared_identity?).to be(false)
    end

    it "refuses a non-integer actor" do
      set_env("ACTOR_USER_ID" => "abc")
      expect { run_task }
        .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
        .and output(/must be a positive integer/).to_stderr
    end

    it "refuses a non-admin actor" do
      employee = create(:user, :employee, clerk_id: "user_tax_plain_employee")
      set_env("ACTOR_USER_ID" => employee.id.to_s)
      expect { run_task }
        .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
        .and output(/must be an admin/).to_stderr
      expect(legacy_admin.reload.has_payroll_shared_identity?).to be(false)
    end

    it "refuses a terminated actor" do
      actor.terminate!(by: legacy_admin, reason: "gone")
      set_env("ACTOR_USER_ID" => actor.id.to_s)
      expect { run_task }
        .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
        .and output(/is terminated/).to_stderr
      expect(legacy_admin.reload.has_payroll_shared_identity?).to be(false)
    end
  end
end
