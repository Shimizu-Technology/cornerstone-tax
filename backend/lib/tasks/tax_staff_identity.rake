# frozen_string_literal: true

namespace :tax_staff do
  desc "Link a pre-existing legacy Tax staff account to its Payroll shared-login identity (run BEFORE enabling shared staff login). " \
       "Env: TAX_USER_ID PAYROLL_USER_ID PAYROLL_GRANT_ID PAYROLL_CLERK_ID EXPECTED_TAX_ROLE=admin|employee " \
       "[PAYROLL_ISSUER] [ACTOR_USER_ID (required in production)] [REASON] [DRY_RUN=true|false]"
  task link_legacy_identity: :environment do
    required = %w[TAX_USER_ID PAYROLL_USER_ID PAYROLL_GRANT_ID PAYROLL_CLERK_ID EXPECTED_TAX_ROLE]
    missing = required.select { |name| ENV[name].blank? }
    abort "Missing required environment variables: #{missing.join(', ')}" if missing.any?

    # Fail safe: only an explicit boolean is accepted, so a typo such as
    # DRY_RUN=ture can never fall through to a real write.
    dry_run =
      case ENV["DRY_RUN"].to_s.strip.downcase
      when "true", "1", "yes" then true
      when "", "false", "0", "no" then false
      else abort "DRY_RUN must be one of true, 1, yes, false, 0, no (got #{ENV['DRY_RUN'].inspect}); nothing was changed"
      end

    if ENV["ACTOR_USER_ID"].blank? && Rails.env.production?
      abort "ACTOR_USER_ID is required in production so the audit row names the operator"
    end

    actor = nil
    if ENV["ACTOR_USER_ID"].present?
      actor_id = ENV["ACTOR_USER_ID"].strip
      abort "ACTOR_USER_ID must be a positive integer (got #{actor_id.inspect})" unless actor_id.match?(/\A[1-9]\d*\z/)

      actor = User.find_by(id: actor_id.to_i)
      abort "ACTOR_USER_ID #{actor_id} does not match any Tax user" if actor.nil?
      abort "ACTOR_USER_ID #{actor_id} must be an admin" unless actor.role == "admin"
      abort "ACTOR_USER_ID #{actor_id} is terminated" if actor.terminated?
    end

    begin
      result = Admin::LinkLegacyStaffPayrollIdentityService.call(
        tax_user_id: ENV["TAX_USER_ID"],
        payroll_user_id: ENV["PAYROLL_USER_ID"],
        payroll_grant_id: ENV["PAYROLL_GRANT_ID"],
        payroll_clerk_id: ENV["PAYROLL_CLERK_ID"],
        expected_tax_role: ENV["EXPECTED_TAX_ROLE"],
        payroll_issuer: ENV["PAYROLL_ISSUER"],
        actor: actor,
        reason: ENV["REASON"],
        dry_run: dry_run
      )
    rescue Admin::LinkLegacyStaffPayrollIdentityService::Error => e
      warn "ERROR (#{e.class.name.demodulize}): #{e.message}"
      exit 1
    end

    user = result.user
    status =
      case result.status
      when :linked then "LINKED"
      when :already_linked then "ALREADY_LINKED"
      else "DRY_RUN"
      end

    puts "tax_staff:link_legacy_identity #{status}"
    puts "  tax_user_id:                #{user.id}"
    puts "  email:                      #{user.email}"
    puts "  role:                       #{user.role}"
    puts "  legacy_clerk_id preserved:  yes"
    puts "  payroll_user_id:            #{result.payroll_user_id}"
    puts "  payroll_grant_id:           #{result.payroll_grant_id}"
    puts "  payroll_issuer:             #{result.payroll_issuer}"
    puts "  migrated_at:                #{result.migrated_at&.iso8601}"
    puts "  DRY RUN: validated and rolled back; no changes were made." if result.dry_run?
    puts "  No changes made (identical link already present)." if result.already_linked?
  end
end
