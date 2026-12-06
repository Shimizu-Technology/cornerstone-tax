# frozen_string_literal: true

module Api
  module V1
    module Admin
      class UsersController < BaseController
        before_action :authenticate_user!
        before_action :require_admin!
        before_action :set_user, only: [ :show, :update, :destroy, :resend_invite, :terminate, :reactivate ]

        # GET /api/v1/admin/users
        def index
          @users = users_with_history_counts.includes(:client, :terminated_by).order(created_at: :desc)

          # Filter by role
          if params[:role].present?
            @users = @users.where(role: params[:role])
          end

          # Filter by status
          if params[:status] == "active"
            @users = @users.active_employment.activated_identity
          elsif params[:status] == "pending"
            @users = @users.active_employment.pending_identity
          elsif params[:status] == "terminated"
            @users = @users.terminated
          end

          render json: {
            users: @users.map { |user| serialize_user(user) }
          }
        end

        # GET /api/v1/admin/users/:id
        def show
          render json: { user: serialize_user(@user) }
        end

        # POST /api/v1/admin/users
        # Invite a new user by email
        def create
          email = params[:email]&.downcase&.strip
          first_name = params[:first_name]&.strip
          last_name = params[:last_name]&.strip
          role = params[:role] || "employee"

          # Validate first name (required)
          if first_name.blank?
            return render json: { error: "First name is required" }, status: :unprocessable_entity
          end

          # Validate email
          if email.blank?
            return render json: { error: "Email is required" }, status: :unprocessable_entity
          end

          unless email.match?(/\A[^@\s]+@[^@\s]+\.[^@\s]+\z/)
            return render json: { error: "Invalid email format" }, status: :unprocessable_entity
          end

          # Validate role
          unless %w[admin employee client].include?(role)
            return render json: { error: "Role must be admin, employee, or client" }, status: :unprocessable_entity
          end

          requested_identity_mode = params[:identity_mode].to_s.strip.presence
          if requested_identity_mode.present? && !%w[legacy payroll_only].include?(requested_identity_mode)
            return render json: { error: "Identity mode must be legacy or payroll_only" }, status: :unprocessable_entity
          end

          if role == "client" && requested_identity_mode == "payroll_only"
            return render json: { error: "Client accounts must use Cornerstone Tax client sign-in, not Payroll shared staff identity" }, status: :unprocessable_entity
          end

          if User::STAFF_ROLES.include?(role) && TaxRequestAuthenticator.shared_staff_login_enabled? && requested_identity_mode == "legacy"
            return render json: { error: "Legacy Tax staff invitations are disabled while shared Payroll staff sign-in is enabled" }, status: :unprocessable_entity
          end

          use_payroll_only_identity =
            User::STAFF_ROLES.include?(role) &&
            (TaxRequestAuthenticator.shared_staff_login_enabled? || requested_identity_mode == "payroll_only")

          # Client role requires a client_id
          client_id = params[:client_id]
          pending_client_user_to_clear = nil
          if role == "client"
            if client_id.blank?
              return render json: { error: "Client ID is required for client role" }, status: :unprocessable_entity
            end
            begin
              client_id = Integer(client_id.to_s, 10)
            rescue ArgumentError
              return render json: { error: "Client ID is invalid" }, status: :unprocessable_entity
            end
            unless Client.exists?(id: client_id)
              return render json: { error: "Client not found" }, status: :unprocessable_entity
            end
            existing_client_user = User.find_by(client_id: client_id)
            if existing_client_user
              if existing_client_user.activated_identity?
                return render json: { error: "This client already has a portal account" }, status: :unprocessable_entity
              else
                pending_client_user_to_clear = existing_client_user
              end
            end
          end

          # Check if email already exists — re-invite only within the same staff/client boundary if never activated
          existing_user = User.find_by("LOWER(email) = ?", email)
          if existing_user
            if existing_user.terminated?
              return render json: { error: "This user is terminated. Reactivate the existing profile instead of inviting a duplicate." }, status: :unprocessable_entity
            end

            if existing_user.staff_role? != User::STAFF_ROLES.include?(role)
              existing_kind = existing_user.staff_role? ? "staff" : "client"
              return render json: {
                error: "A #{existing_kind} account with this email already exists. Change roles explicitly instead of inviting across staff and client accounts."
              }, status: :unprocessable_entity
            end

            if existing_user.activated_identity?
              return render json: { error: "A user with this email already exists and has an active account" }, status: :unprocessable_entity
            end

            if !use_payroll_only_identity && existing_user.payroll_only_clerk_id?
              return render json: { error: "This staff account is provisioned for shared Cornerstone Payroll sign-in and cannot be converted to a legacy invitation." }, status: :unprocessable_entity
            end

            next_clerk_id =
              if use_payroll_only_identity
                existing_user.payroll_only_clerk_id? ? existing_user.clerk_id : User.generate_payroll_only_clerk_id
              else
                User.generate_pending_clerk_id
              end

            ActiveRecord::Base.transaction do
              if pending_client_user_to_clear && pending_client_user_to_clear.id != existing_user.id
                pending_client_user_to_clear.update_columns(client_id: nil)
              end
              previous_role = existing_user.role
              previous_identity_mode = existing_user.identity_mode
              existing_user.update!(
                first_name: first_name,
                last_name: last_name.presence,
                role: role,
                client_id: role == "client" ? client_id : nil,
                clerk_id: next_clerk_id
              )
              AuditLog.log(
                auditable: existing_user,
                action: "updated",
                user: current_user,
                changes_made: {
                  "role" => { from: previous_role, to: existing_user.role },
                  "identity_mode" => { from: previous_identity_mode, to: existing_user.identity_mode }
                },
                metadata: use_payroll_only_identity ? "Re-invited first-time shared Payroll staff member" : "Re-invited pending #{existing_user.role} user"
              )
            end
            email_sent = send_invitation_email(existing_user)
            return render json: { user: serialize_user(existing_user), invitation_email_sent: email_sent }, status: :created
          end

          # Create a new user
          ActiveRecord::Base.transaction do
            if pending_client_user_to_clear
              pending_client_user_to_clear.update_columns(client_id: nil)
            end
            @user = User.create!(
              email: email,
              first_name: first_name,
              last_name: last_name.presence,
              role: role,
              client_id: role == "client" ? client_id : nil,
              clerk_id: use_payroll_only_identity ? User.generate_payroll_only_clerk_id : User.generate_pending_clerk_id
            )
            AuditLog.log(
              auditable: @user,
              action: "created",
              user: current_user,
              changes_made: {
                "role" => { from: nil, to: @user.role },
                "identity_mode" => { from: nil, to: @user.identity_mode }
              },
              metadata: use_payroll_only_identity ? "Invited first-time shared Payroll staff member" : "Invited #{@user.role} user"
            )
          end
          email_sent = send_invitation_email(@user)
          render json: { user: serialize_user(@user), invitation_email_sent: email_sent }, status: :created
        rescue ActiveRecord::RecordInvalid => e
          render json: { error: e.record.errors.full_messages.join(", ") }, status: :unprocessable_entity
        end

        # PATCH /api/v1/admin/users/:id
        def update
          requested_role = params[:role].to_s.strip.presence
          if requested_role.present? && !%w[admin employee client].include?(requested_role)
            return render json: { error: "Role must be admin, employee, or client" }, status: :unprocessable_entity
          end

          # Prevent changing own role (safety)
          if @user.id == current_user.id && requested_role.present? && requested_role != current_user.role
            return render json: { error: "You cannot change your own role" }, status: :unprocessable_entity
          end

          requested_flexible_hours = nil
          if params.key?(:flexible_hours)
            requested_flexible_hours = parse_strict_boolean(params[:flexible_hours])
            return render json: { error: "Flexible hours must be true or false" }, status: :unprocessable_entity if requested_flexible_hours.nil?
          end

          unlink_payroll_identity = truthy_flag?(params[:unlink_payroll_identity])
          transition_to_shared_staff = truthy_flag?(params[:transition_to_shared_staff])

          # Locked and re-read first, so role/identity rules and audit rows reflect
          # the exact transition even when two admins update the user concurrently.
          error_message = nil
          saved = @user.with_lock(User::ROW_MUTEX) do
            permitted = {}
            unlinked_snapshot = nil
            transitioned_to_shared_staff = false
            previous_identity_mode = @user.identity_mode

            if requested_role.present? && requested_role != @user.role
              if @user.terminated?
                error_message = "Cannot change role for a terminated user"
                next false
              end

              if requested_role == "client"
                if @user.client_id.blank?
                  error_message = "Cannot set role to client without a linked client profile"
                  next false
                end

                if @user.payroll_only_clerk_id?
                  error_message = "Cannot change a Payroll-only staff account to client because it has no Cornerstone Tax client login. Create or invite a separate client portal account instead."
                  next false
                end

                if @user.has_payroll_shared_identity?
                  unless unlink_payroll_identity
                    error_message = "Cannot change a Payroll-linked staff account to client while Payroll shared staff identity is linked. Revoke the Payroll Tax grant and confirm unlinking first."
                    next false
                  end

                  if @user.pending_legacy_invite?
                    error_message = "Cannot unlink Payroll identity without a bound Cornerstone Tax client login"
                    next false
                  end

                  unlinked_snapshot = payroll_identity_snapshot(@user)
                  permitted[:payroll_clerk_id] = nil
                  permitted[:payroll_issuer] = nil
                  permitted[:payroll_user_id] = nil
                  permitted[:shared_staff_login_migrated_at] = nil
                end

                permitted[:flexible_hours] = false if @user.flexible_hours?
                permitted[:role] = "client"
              elsif @user.client? && User::STAFF_ROLES.include?(requested_role)
                if TaxRequestAuthenticator.shared_staff_login_enabled? && !transition_to_shared_staff
                  error_message = "Cannot change a client account to staff while shared Payroll staff sign-in is enabled without transitioning to shared Payroll staff access and issuing a Payroll Tax staff grant."
                  next false
                end

                permitted[:role] = requested_role
                if transition_to_shared_staff
                  permitted[:client_id] = nil
                  permitted[:clerk_id] = User.generate_payroll_only_clerk_id
                  transitioned_to_shared_staff = true
                end
              else
                permitted[:role] = requested_role
              end
            end

            target_role = permitted[:role] || @user.role
            if params.key?(:flexible_hours)
              if target_role == "client"
                error_message = "Flexible hours applies to team members only"
                next false
              end

              permitted[:flexible_hours] = requested_flexible_hours
            end

            tracked_keys = %i[role flexible_hours].select { |key| permitted.key?(key) }
            changes = tracked_keys.to_h { |key| [ key.to_s, [ @user.public_send(key), permitted[key] ] ] }
                                  .reject { |_, (from, to)| from == to }

            next false unless @user.update(permitted)

            if changes.key?("role")
              role_changes = {
                "role" => { from: changes["role"][0], to: changes["role"][1] }
              }
              if unlinked_snapshot.present?
                role_changes["payroll_identity"] = { from: unlinked_snapshot, to: nil }
              end
              if transitioned_to_shared_staff
                role_changes["identity_mode"] = { from: previous_identity_mode, to: @user.identity_mode }
              end
              AuditLog.log(
                auditable: @user,
                action: "updated",
                user: current_user,
                changes_made: role_changes,
                metadata: role_change_audit_metadata(
                  from_role: changes["role"][0],
                  to_role: changes["role"][1],
                  unlinked_payroll_identity: unlinked_snapshot.present?,
                  transitioned_to_shared_staff: transitioned_to_shared_staff
                )
              )
            end

            if changes.key?("flexible_hours")
              AuditLog.log(auditable: @user, action: "updated", user: current_user,
                           # { from:, to: }, the shape the Activity page reads.
                           changes_made: { "flexible_hours" => { from: changes["flexible_hours"][0], to: changes["flexible_hours"][1] } },
                           metadata: "Flexible hours turned #{@user.flexible_hours? ? 'on' : 'off'}")
            end
            true
          end

          if saved
            render json: { user: serialize_user(@user) }
          else
            render json: { error: error_message || @user.errors.full_messages.join(", ") }, status: :unprocessable_entity
          end
        end

        # DELETE /api/v1/admin/users/:id
        # Legacy compatibility: preserve the record and history instead of deleting it.
        def destroy
          terminate_user(effective_on: Date.current, reason: "Deactivated through the legacy remove action")
        end

        # POST /api/v1/admin/users/:id/terminate
        def terminate
          permitted = termination_params
          effective_on = parse_optional_date(permitted[:termination_effective_on])
          return if performed?

          terminate_user(effective_on: effective_on, reason: permitted[:termination_reason])
        end

        # POST /api/v1/admin/users/:id/reactivate
        def reactivate
          if @user.employment_active?
            return render json: { error: "This user is already active" }, status: :unprocessable_entity
          end

          User.transaction do
            @user.lock!(User::ROW_MUTEX)
            before = lifecycle_snapshot(@user)
            @user.reactivate!
            AuditLog.log(
              auditable: @user,
              action: "updated",
              user: current_user,
              changes_made: { employment_lifecycle: [ before, lifecycle_snapshot(@user) ] },
              metadata: "Employment reactivated"
            )
          end

          render json: { user: serialize_user(@user.reload) }
        rescue ActiveRecord::RecordInvalid => e
          render json: { error: e.record.errors.full_messages.join(", ") }, status: :unprocessable_entity
        end

        # POST /api/v1/admin/users/:id/resend_invite
        def resend_invite
          if @user.terminated?
            return render json: { error: "Cannot resend an invitation for a terminated user" }, status: :unprocessable_entity
          end

          unless @user.pending_invite?
            return render json: { error: "This user has already activated their account" }, status: :unprocessable_entity
          end

          cache_key = "resend_invite_cooldown:#{@user.id}"
          unless Rails.cache.write(cache_key, true, expires_in: 1.minute, unless_exist: true)
            return render json: { error: "Invitation was already sent recently. Please wait a minute before resending." }, status: :too_many_requests
          end

          email_sent = send_invitation_email(@user)

          unless email_sent
            Rails.cache.delete(cache_key)
            return render json: { error: "Failed to send invitation email. Please check email configuration." }, status: :unprocessable_entity
          end

          render json: { message: "Invitation email resent to #{@user.email}" }
        end

        private

        def set_user
          @user = users_with_history_counts.includes(:client, :terminated_by).find(params[:id])
        rescue ActiveRecord::RecordNotFound
          render json: { error: "User not found" }, status: :not_found
        end

        def users_with_history_counts
          User.select(
            "users.*",
            "(SELECT COUNT(*) FROM time_entries WHERE time_entries.user_id = users.id) AS retained_time_entries_count",
            "(SELECT COUNT(*) FROM schedules WHERE schedules.user_id = users.id) AS retained_schedules_count"
          )
        end

        def serialize_user(user)
          {
            id: user.id,
            email: user.email,
            first_name: user.first_name,
            last_name: user.last_name,
            display_name: user.display_name,
            full_name: user.full_name,
            role: user.role,
            flexible_hours: user.flexible_hours?,
            client_id: user.client_id,
            client_name: user.client&.full_name,
            is_active: user.employment_active? && user.activated_identity?,
            is_pending: user.employment_active? && user.pending_invite?,
            identity_mode: user.identity_mode,
            payroll_identity_linked: user.payroll_identity_linked?,
            awaiting_payroll_link: user.awaiting_payroll_link?,
            shared_staff_migrated: user.shared_staff_migrated?,
            employment_status: user.employment_status,
            termination_effective_on: user.termination_effective_on&.iso8601,
            terminated_at: user.terminated_at&.iso8601,
            termination_reason: user.termination_reason,
            terminated_by: user.terminated_by ? {
              id: user.terminated_by.id,
              full_name: user.terminated_by.full_name
            } : nil,
            time_entries_count: history_count(user, :retained_time_entries_count, :time_entries),
            schedules_count: history_count(user, :retained_schedules_count, :schedules),
            created_at: user.created_at.iso8601,
            updated_at: user.updated_at.iso8601
          }
        end

        def send_invitation_email(user)
          sent = EmailService.send_invitation_email(user: user, invited_by: current_user)
          if sent
            Rails.logger.info "Invitation email sent to #{user.email}"
          else
            Rails.logger.warn "Invitation email could not be sent to #{user.email}"
          end
          sent
        end

        def terminate_user(effective_on:, reason:)
          if @user.id == current_user.id
            return render json: { error: "You cannot terminate your own account" }, status: :unprocessable_entity
          end

          if @user.terminated?
            return render json: { error: "This user is already terminated" }, status: :unprocessable_entity
          end

          User.transaction do
            @user.lock!(User::ROW_MUTEX)
            before = lifecycle_snapshot(@user)
            @user.terminate!(by: current_user, effective_on: effective_on, reason: reason)
            AuditLog.log(
              auditable: @user,
              action: "updated",
              user: current_user,
              changes_made: { employment_lifecycle: [ before, lifecycle_snapshot(@user) ] },
              metadata: "Employment terminated; historical records retained"
            )
          end

          render json: { user: serialize_user(@user.reload) }
        rescue ActiveRecord::RecordInvalid => e
          render json: { error: e.record.errors.full_messages.join(", ") }, status: :unprocessable_entity
        end

        def history_count(user, count_attribute, association)
          return user[count_attribute].to_i if user.has_attribute?(count_attribute)

          user.public_send(association).count
        end

        def termination_params
          params.permit(:termination_effective_on, :termination_reason)
        end

        def lifecycle_snapshot(user)
          {
            employment_status: user.employment_status,
            termination_effective_on: user.termination_effective_on&.iso8601,
            terminated_at: user.terminated_at&.iso8601,
            termination_reason: user.termination_reason,
            terminated_by_id: user.terminated_by_id
          }
        end

        def parse_optional_date(value)
          return nil if value.blank?

          Date.iso8601(value.to_s)
        rescue Date::Error
          render json: { error: "Termination date must be a valid date" }, status: :unprocessable_entity
          nil
        end

        def parse_strict_boolean(value)
          { "true" => true, "false" => false }[value.to_s]
        end

        def truthy_flag?(value)
          value == true || value.to_s == "true"
        end

        def payroll_identity_snapshot(user)
          {
            payroll_clerk_id: user.payroll_clerk_id,
            payroll_issuer: user.payroll_issuer,
            payroll_user_id: user.payroll_user_id,
            shared_staff_login_migrated_at: user.shared_staff_login_migrated_at&.iso8601
          }
        end

        def role_change_audit_metadata(from_role:, to_role:, unlinked_payroll_identity:, transitioned_to_shared_staff:)
          details = [ "Role changed from #{from_role} to #{to_role}" ]
          details << "unlinked Payroll shared staff identity" if unlinked_payroll_identity
          details << "transitioned to shared Payroll staff identity (requires Payroll grant and MFA)" if transitioned_to_shared_staff
          details.join("; ")
        end
      end
    end
  end
end
