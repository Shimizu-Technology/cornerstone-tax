# frozen_string_literal: true

module Admin
  class UserRoleTransitionService
    Result = Struct.new(:success, :user, :error, :error_code, keyword_init: true) do
      def success?
        success == true
      end
    end

    def self.call(**kwargs)
      new(**kwargs).call
    end

    def initialize(
      user:,
      actor:,
      requested_role: nil,
      flexible_hours_present: false,
      flexible_hours: nil,
      unlink_payroll_identity: false,
      confirm_payroll_grant_revoked: false,
      transition_to_shared_staff: false
    )
      @user = user
      @actor = actor
      @requested_role = requested_role.to_s.strip.presence
      @flexible_hours_present = flexible_hours_present == true
      @flexible_hours = flexible_hours
      @unlink_payroll_identity = unlink_payroll_identity == true
      @confirm_payroll_grant_revoked = confirm_payroll_grant_revoked == true
      @transition_to_shared_staff = transition_to_shared_staff == true
    end

    def call
      validation_failure = validate_inputs
      return validation_failure if validation_failure

      failure_result = nil

      # Locked and re-read first, so role/identity rules and audit rows reflect
      # the exact transition even when two admins update the user concurrently.
      saved = @user.with_lock(User::ROW_MUTEX) do
        permitted = {}
        unlinked_snapshot = nil
        transitioned_to_shared_staff = false
        previous_identity_mode = @user.identity_mode
        previous_clerk_id = @user.clerk_id
        previous_client_id = @user.client_id

        if @requested_role.present? && @requested_role != @user.role
          role_outcome = build_role_transition(permitted)
          if role_outcome.is_a?(Result)
            failure_result = role_outcome
            next false
          end

          unlinked_snapshot = role_outcome[:unlinked_snapshot]
          transitioned_to_shared_staff = role_outcome[:transitioned_to_shared_staff]
        elsif @unlink_payroll_identity
          unlink_outcome = build_staff_payroll_unlink(permitted)
          if unlink_outcome.is_a?(Result)
            failure_result = unlink_outcome
            next false
          end

          unlinked_snapshot = unlink_outcome[:unlinked_snapshot]
        end

        target_role = permitted[:role] || @user.role
        if @flexible_hours_present
          if target_role == "client"
            failure_result = fail_result("Flexible hours applies to team members only")
            next false
          end

          permitted[:flexible_hours] = @flexible_hours
        end

        tracked_keys = %i[role flexible_hours].select { |key| permitted.key?(key) }
        changes = tracked_keys.to_h { |key| [ key.to_s, [ @user.public_send(key), permitted[key] ] ] }
                              .reject { |_, (from, to)| from == to }

        next false unless @user.update(permitted)

        write_audit_logs(
          changes: changes,
          unlinked_snapshot: unlinked_snapshot,
          transitioned_to_shared_staff: transitioned_to_shared_staff,
          previous_identity_mode: previous_identity_mode,
          previous_clerk_id: previous_clerk_id,
          previous_client_id: previous_client_id
        )
        true
      end

      return Result.new(success: true, user: @user) if saved

      failure_result || fail_result(@user.errors.full_messages.join(", "))
    end

    private

    def validate_inputs
      if @requested_role.present? && !%w[admin employee client].include?(@requested_role)
        return fail_result("Role must be admin, employee, or client")
      end

      if @user.id == @actor.id && @requested_role.present? && @requested_role != @actor.role
        return fail_result("You cannot change your own role")
      end

      if @user.id == @actor.id && @unlink_payroll_identity
        return fail_result("You cannot unlink your own Payroll identity")
      end

      if @flexible_hours_present && @flexible_hours.nil?
        return fail_result("Flexible hours must be true or false")
      end

      nil
    end

    def build_role_transition(permitted)
      if @user.terminated?
        return fail_result("Cannot change role for a terminated user")
      end

      if @requested_role == "client"
        build_staff_to_client_transition(permitted)
      elsif @user.client? && User::STAFF_ROLES.include?(@requested_role)
        build_client_to_staff_transition(permitted)
      else
        permitted[:role] = @requested_role
        if @unlink_payroll_identity
          unlink_outcome = build_staff_payroll_unlink(permitted)
          return unlink_outcome if unlink_outcome.is_a?(Result)

          return { unlinked_snapshot: unlink_outcome[:unlinked_snapshot], transitioned_to_shared_staff: false }
        end

        { unlinked_snapshot: nil, transitioned_to_shared_staff: false }
      end
    end

    def build_staff_to_client_transition(permitted)
      if @user.client_id.blank?
        return fail_result("Cannot set role to client without a linked client profile")
      end

      if @user.payroll_only_clerk_id?
        return fail_result("Cannot change a Payroll-only staff account to client because it has no Cornerstone Tax client login. Create or invite a separate client portal account instead.")
      end

      unlinked_snapshot = nil
      if @user.has_payroll_shared_identity?
        unless @unlink_payroll_identity
          return fail_result(
            "Cannot change a Payroll-linked staff account to client while Payroll shared staff identity is linked. Revoke the Payroll Tax grant and confirm unlinking first.",
            error_code: "payroll_identity_unlink_required"
          )
        end

        unless @confirm_payroll_grant_revoked
          return fail_result(
            "Confirm that the Payroll Tax staff grant has been revoked in Cornerstone Payroll before unlinking this staff account.",
            error_code: "payroll_grant_revocation_confirmation_required"
          )
        end

        if @user.pending_legacy_invite?
          return fail_result("Cannot unlink Payroll identity without a bound Cornerstone Tax client login")
        end

        unlinked_snapshot = apply_payroll_identity_unlink!(permitted)
      end

      permitted[:flexible_hours] = false if @user.flexible_hours?
      permitted[:role] = "client"

      { unlinked_snapshot: unlinked_snapshot, transitioned_to_shared_staff: false }
    end

    def build_staff_payroll_unlink(permitted)
      if @user.terminated?
        return fail_result("Cannot unlink Payroll identity for a terminated user")
      end

      unless @user.staff_role?
        return fail_result("Only staff accounts can unlink a Payroll shared staff identity")
      end

      unless @user.has_payroll_shared_identity?
        return fail_result(
          "This account does not have a linked Payroll shared staff identity",
          error_code: "payroll_identity_not_linked"
        )
      end

      unless @confirm_payroll_grant_revoked
        return fail_result(
          "Confirm that the Payroll Tax staff grant has been revoked in Cornerstone Payroll before unlinking this staff account.",
          error_code: "payroll_grant_revocation_confirmation_required"
        )
      end

      unlinked_snapshot = apply_payroll_identity_unlink!(permitted)
      if @user.payroll_only_clerk_id?
        permitted[:clerk_id] = User.generate_payroll_only_clerk_id
      end

      { unlinked_snapshot: unlinked_snapshot }
    end

    def apply_payroll_identity_unlink!(permitted)
      unlinked_snapshot = payroll_identity_snapshot(@user)
      unlinked_grants = Array(@user.unlinked_payroll_grant_ids).map(&:to_i)
      unlinked_grants << @user.payroll_grant_id.to_i if @user.payroll_grant_id.present?
      unlinked_grants.uniq!

      permitted[:payroll_clerk_id] = nil
      permitted[:payroll_issuer] = nil
      permitted[:payroll_user_id] = nil
      permitted[:payroll_grant_id] = nil
      permitted[:shared_staff_login_migrated_at] = nil
      permitted[:unlinked_payroll_grant_ids] = unlinked_grants
      permitted[:last_unlinked_payroll_user_id] = @user.payroll_user_id if @user.payroll_user_id.present?

      unlinked_snapshot
    end

    def build_client_to_staff_transition(permitted)
      if @transition_to_shared_staff && !TaxRequestAuthenticator.shared_staff_login_enabled?
        return fail_result(
          "Cannot transition a client account to shared Payroll staff access while shared Payroll staff sign-in is disabled",
          error_code: "shared_staff_login_disabled"
        )
      end

      if TaxRequestAuthenticator.shared_staff_login_enabled? && !@transition_to_shared_staff
        return fail_result("Cannot change a client account to staff while shared Payroll staff sign-in is enabled without transitioning to shared Payroll staff access and issuing a Payroll Tax staff grant.")
      end

      permitted[:role] = @requested_role
      transitioned_to_shared_staff = false
      if @transition_to_shared_staff
        permitted[:client_id] = nil
        permitted[:clerk_id] = User.generate_payroll_only_clerk_id
        transitioned_to_shared_staff = true
      end

      { unlinked_snapshot: nil, transitioned_to_shared_staff: transitioned_to_shared_staff }
    end

    def write_audit_logs(
      changes:,
      unlinked_snapshot:,
      transitioned_to_shared_staff:,
      previous_identity_mode:,
      previous_clerk_id:,
      previous_client_id:
    )
      if changes.key?("role")
        role_changes = {
          "role" => { from: changes["role"][0], to: changes["role"][1] }
        }
        if unlinked_snapshot.present?
          unlinked_snapshot.each do |field, previous_value|
            role_changes[field] = { from: previous_value, to: nil } if previous_value.present?
          end
        end
        if transitioned_to_shared_staff
          role_changes["clerk_id"] = { from: previous_clerk_id, to: @user.clerk_id } if previous_clerk_id != @user.clerk_id
          role_changes["client_id"] = { from: previous_client_id, to: @user.client_id } if previous_client_id != @user.client_id
        end
        if transitioned_to_shared_staff || previous_identity_mode != @user.identity_mode
          role_changes["identity_mode"] = { from: previous_identity_mode, to: @user.identity_mode }
        end

        AuditLog.log(
          auditable: @user,
          action: "updated",
          user: @actor,
          changes_made: role_changes,
          metadata: role_change_audit_metadata(
            from_role: changes["role"][0],
            to_role: changes["role"][1],
            unlinked_payroll_identity: unlinked_snapshot.present?,
            transitioned_to_shared_staff: transitioned_to_shared_staff
          )
        )
      elsif unlinked_snapshot.present?
        unlink_changes = {}
        unlinked_snapshot.each do |field, previous_value|
          unlink_changes[field] = { from: previous_value, to: nil } if previous_value.present?
        end
        if previous_identity_mode != @user.identity_mode
          unlink_changes["identity_mode"] = { from: previous_identity_mode, to: @user.identity_mode }
        end

        AuditLog.log(
          auditable: @user,
          action: "updated",
          user: @actor,
          changes_made: unlink_changes,
          metadata: "Unlinked Payroll shared staff identity"
        )
      end

      if changes.key?("flexible_hours")
        AuditLog.log(
          auditable: @user,
          action: "updated",
          user: @actor,
          # { from:, to: }, the shape the Activity page reads.
          changes_made: { "flexible_hours" => { from: changes["flexible_hours"][0], to: changes["flexible_hours"][1] } },
          metadata: "Flexible hours turned #{@user.flexible_hours? ? 'on' : 'off'}"
        )
      end
    end

    def payroll_identity_snapshot(user)
      {
        "payroll_clerk_id" => user.payroll_clerk_id,
        "payroll_issuer" => user.payroll_issuer,
        "payroll_user_id" => user.payroll_user_id,
        "payroll_grant_id" => user.payroll_grant_id,
        "shared_staff_login_migrated_at" => user.shared_staff_login_migrated_at&.iso8601
      }
    end

    def role_change_audit_metadata(from_role:, to_role:, unlinked_payroll_identity:, transitioned_to_shared_staff:)
      details = [ "Role changed from #{from_role} to #{to_role}" ]
      details << "unlinked Payroll shared staff identity" if unlinked_payroll_identity
      details << "transitioned to shared Payroll staff identity (requires Payroll grant and MFA)" if transitioned_to_shared_staff
      details.join("; ")
    end

    def fail_result(message, error_code: nil)
      Result.new(success: false, user: @user, error: message, error_code: error_code)
    end
  end
end
