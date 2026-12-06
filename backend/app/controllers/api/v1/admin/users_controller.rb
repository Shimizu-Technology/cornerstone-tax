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

          if User::STAFF_ROLES.include?(role) && !TaxRequestAuthenticator.shared_staff_login_enabled? && requested_identity_mode == "payroll_only"
            return render json: {
              error: "Shared Payroll staff invitations are disabled while shared Payroll staff sign-in is disabled",
              code: "shared_staff_login_disabled"
            }, status: :unprocessable_entity
          end

          use_payroll_only_identity =
            User::STAFF_ROLES.include?(role) &&
            TaxRequestAuthenticator.shared_staff_login_enabled?

          # Client role requires a client_id
          client_id = params[:client_id]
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
          end

          # Lock existing user row inside a transaction before checking activation status so
          # a concurrent first-time Payroll sign-in cannot race with re-invitation.
          created_or_reinvited = nil
          invitation_error = nil

          ActiveRecord::Base.transaction do
            pending_client_user_to_clear = nil
            if role == "client"
              existing_client_user = User.lock("FOR UPDATE").find_by(client_id: client_id)
              if existing_client_user
                if existing_client_user.activated_identity?
                  invitation_error = "This client already has a portal account"
                  next
                else
                  pending_client_user_to_clear = existing_client_user
                end
              end
            end

            existing_user = User.lock("FOR UPDATE").find_by("LOWER(email) = ?", email)
            if existing_user
              if existing_user.terminated?
                invitation_error = "This user is terminated. Reactivate the existing profile instead of inviting a duplicate."
                next
              end

              if existing_user.staff_role? != User::STAFF_ROLES.include?(role)
                existing_kind = existing_user.staff_role? ? "staff" : "client"
                invitation_error = "A #{existing_kind} account with this email already exists. Change roles explicitly instead of inviting across staff and client accounts."
                next
              end

              if existing_user.activated_identity?
                invitation_error = "A user with this email already exists and has an active account"
                next
              end

              if !use_payroll_only_identity && existing_user.payroll_only_clerk_id?
                invitation_error = "This staff account is provisioned for shared Cornerstone Payroll sign-in and cannot be converted to a legacy invitation."
                next
              end

              next_clerk_id =
                if use_payroll_only_identity
                  existing_user.payroll_only_clerk_id? ? existing_user.clerk_id : User.generate_payroll_only_clerk_id
                else
                  User.generate_pending_clerk_id
                end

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
              created_or_reinvited = existing_user
            else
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
              created_or_reinvited = @user
            end
          end

          if invitation_error.present?
            return render json: { error: invitation_error }, status: :unprocessable_entity
          end

          email_sent = send_invitation_email(created_or_reinvited)
          render json: { user: serialize_user(created_or_reinvited), invitation_email_sent: email_sent }, status: :created
        rescue ActiveRecord::RecordInvalid => e
          render json: { error: e.record.errors.full_messages.join(", ") }, status: :unprocessable_entity
        end

        # PATCH /api/v1/admin/users/:id
        def update
          result = ::Admin::UserRoleTransitionService.call(
            user: @user,
            actor: current_user,
            requested_role: params[:role],
            flexible_hours_present: params.key?(:flexible_hours),
            flexible_hours: params.key?(:flexible_hours) ? parse_strict_boolean(params[:flexible_hours]) : nil,
            unlink_payroll_identity: truthy_flag?(params[:unlink_payroll_identity]),
            confirm_payroll_grant_revoked: truthy_flag?(params[:confirm_payroll_grant_revoked]),
            transition_to_shared_staff: truthy_flag?(params[:transition_to_shared_staff])
          )

          if result.success?
            render json: { user: serialize_user(result.user) }
          else
            payload = { error: result.error }
            payload[:code] = result.error_code if result.error_code.present?
            render json: payload, status: :unprocessable_entity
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

          if @user.payroll_only_clerk_id? && !TaxRequestAuthenticator.shared_staff_login_enabled?
            return render json: {
              error: "Shared Payroll staff invitations cannot be resent while shared Payroll staff sign-in is disabled",
              code: "shared_staff_login_disabled"
            }, status: :unprocessable_entity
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
      end
    end
  end
end
