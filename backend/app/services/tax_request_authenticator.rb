# frozen_string_literal: true

# Shared request authenticator for both ClerkAuthenticatable (all protected Tax
# API endpoints) and Api::V1::AuthController#me.
#
# Explicitly dispatches by unverified JWT issuer into either:
#   - Payroll staff issuer branch (authoritative server-to-server verification on every request)
#   - Legacy Tax issuer branch (existing Tax Clerk JWT verification + migrated-staff fence + strict email-binding limits)
#
# Never falls through between branches and fails closed on unknown/missing issuers.
class TaxRequestAuthenticator
  AuthResult = Struct.new(
    :authenticated,
    :status,
    :code,
    :error,
    :user,
    :issuer_kind,
    :effective_role,
    keyword_init: true
  ) do
    def authenticated?
      authenticated == true && user.present?
    end

    def payroll?
      issuer_kind == :payroll
    end

    def legacy?
      issuer_kind == :legacy
    end

    def admin?
      authenticated? && effective_role == "admin"
    end

    def employee?
      authenticated? && effective_role == "employee"
    end

    def staff?
      authenticated? && %w[admin employee].include?(effective_role)
    end

    def client?
      authenticated? && legacy? && effective_role == "client"
    end
  end

  class << self
    def authenticate(
      request:,
      allow_clerk_email_fallback: false,
      allow_email_binding: true,
      allow_auto_create: true,
      allow_profile_sync: true,
      sync_email: false,
      not_found_status: :unauthorized,
      not_found_message: "Unable to authenticate user"
    )
      requested_email_binding = allow_email_binding
      if TaxWriteFence.active?
        allow_email_binding = false
        allow_auto_create = false
        allow_profile_sync = false
        sync_email = false
      end

      token = extract_bearer_token(request.headers["Authorization"])
      if token.blank?
        return failure(:unauthorized, "missing_authorization", "Missing authorization header")
      end

      branch_result = dispatch_branch(token)
      return branch_result if branch_result.is_a?(AuthResult)

      case branch_result
      when :payroll
        authenticate_payroll_staff(token: token, origin: request.headers["Origin"])
      when :legacy
        authenticate_legacy_tax(
          token: token,
          allow_clerk_email_fallback: allow_clerk_email_fallback,
          allow_email_binding: allow_email_binding,
          requested_email_binding: requested_email_binding,
          allow_auto_create: allow_auto_create,
          allow_profile_sync: allow_profile_sync,
          sync_email: sync_email,
          not_found_status: not_found_status,
          not_found_message: not_found_message
        )
      else
        failure(:unauthorized, "invalid_issuer", "Unrecognized token issuer")
      end
    end

    # Delegated so the CORS allow-list and this authenticator normalize
    # PAYROLL_STAFF_ALLOWED_ORIGINS identically.
    def shared_staff_login_enabled?
      TaxStaffOrigin.shared_staff_login_enabled?
    end

    def allowed_payroll_origins
      TaxStaffOrigin.staff_allowed_origins
    end

    private

    def extract_bearer_token(header)
      return nil if header.blank?

      match = header.to_s.strip.match(/\ABearer\s+(\S+)\z/i)
      match ? match[1] : nil
    end

    def dispatch_branch(token)
      legacy_issuer = ClerkAuth.configured_issuer
      payroll_issuer = IssuerUrl.normalize_issuer(ENV["PAYROLL_CLERK_ISSUER"])

      if shared_staff_login_enabled?
        if legacy_issuer.blank?
          return failure(:service_unavailable, "invalid_issuer_configuration", "Tax Clerk issuer must be configured")
        end

        if payroll_issuer.present? && payroll_issuer == legacy_issuer
          return failure(:service_unavailable, "invalid_issuer_configuration", "Tax and Payroll issuers must be distinct")
        end
      end

      if Rails.env.test? && token.start_with?("test_token_")
        return :legacy
      end

      unverified_payload = decode_unverified_payload(token)
      if unverified_payload.is_a?(Hash)
        token_issuer = IssuerUrl.normalize_issuer(unverified_payload["iss"])

        if shared_staff_login_enabled?
          return failure(:unauthorized, "invalid_issuer", "Missing or invalid token issuer") if token_issuer.blank?
          return :payroll if payroll_issuer.present? && token_issuer == payroll_issuer
          return :legacy if legacy_issuer.present? && token_issuer == legacy_issuer

          return failure(:unauthorized, "invalid_issuer", "Unrecognized token issuer")
        end

        # Flag OFF (rollback safety):
        # 1. Still reject tokens from a distinct disabled Payroll issuer via :payroll.
        if payroll_issuer.present? && token_issuer == payroll_issuer && legacy_issuer != payroll_issuer
          return :payroll
        end

        # 2. If legacy_issuer is configured, require a matching issuer.
        if legacy_issuer.present?
          return :legacy if token_issuer == legacy_issuer

          message = token_issuer.blank? ? "Missing or invalid token issuer" : "Unrecognized token issuer"
          return failure(:unauthorized, "invalid_issuer", message)
        end

        # 3. If legacy_issuer is blank (e.g., CLERK_ISSUER unset and non-derivable CLERK_JWKS_URL),
        # preserve pre-PR behavior and delegate directly to ClerkAuth.verify so rollback never locks out Tax users.
        return :legacy
      end

      # Flag OFF rollback safety when legacy_issuer is blank: delegate directly to ClerkAuth.verify.
      return :legacy if !shared_staff_login_enabled? && legacy_issuer.blank?

      # Support existing test specs that stub ClerkAuth.verify with non-JWT tokens
      # when neither CLERK_ISSUER nor PAYROLL_CLERK_ISSUER is configured.
      if Rails.env.test? && legacy_issuer.blank? && payroll_issuer.blank?
        return :legacy
      end

      failure(:unauthorized, "invalid_issuer", "Missing or invalid token issuer")
    end

    def decode_unverified_payload(token)
      return nil unless token.count(".") == 2

      decoded = JWT.decode(token, nil, false)
      decoded.first if decoded.is_a?(Array) && decoded.first.is_a?(Hash)
    rescue JWT::DecodeError
      nil
    end

    def authenticate_payroll_staff(token:, origin:)
      unless shared_staff_login_enabled?
        return failure(:forbidden, "shared_staff_login_disabled", "Shared staff sign-in is currently disabled.")
      end

      normalized_origin = IssuerUrl.normalize_origin(origin)
      allowed = allowed_payroll_origins
      if normalized_origin.blank? || allowed.empty? || !allowed.include?(normalized_origin)
        return failure(:forbidden, "origin_not_allowed", "Request origin is not allowed for shared staff access.")
      end

      verification = PayrollStaffAuthClient.verify(token: token, origin: normalized_origin)
      unless verification.authorized?
        return failure(verification.status, verification.code, verification.error)
      end

      resolved = resolve_payroll_user(verification)
      return resolved if resolved.is_a?(AuthResult)

      user = resolved
      # resolve_payroll_user already enforces user.role == verification.tax_role.

      AuthResult.new(
        authenticated: true,
        status: :ok,
        user: user,
        issuer_kind: :payroll,
        effective_role: verification.tax_role
      )
    end

    def resolve_payroll_user(verification)
      user = User.find_by(
        payroll_clerk_id: verification.clerk_id,
        payroll_issuer: verification.issuer
      )

      if user.nil?
        return bind_first_time_payroll_staff(verification)
      end

      if verification.tax_user_id.present? && user.id != verification.tax_user_id
        return failure(:forbidden, "tax_staff_link_mismatch", "Payroll staff identity does not match the linked Cornerstone Tax account.")
      end

      if user.payroll_user_id.present? &&
         (verification.payroll_user_id.blank? || user.payroll_user_id.to_i != verification.payroll_user_id.to_i)
        return failure(:forbidden, "tax_staff_link_mismatch", "Payroll staff identity does not match the linked Cornerstone Tax account.")
      end

      if user.payroll_grant_unlinked?(verification.grant_id)
        return failure(:forbidden, "tax_grant_revoked", PayrollStaffAuthClient::DENIAL_MESSAGES.fetch("tax_grant_revoked"))
      end

      if user.terminated?
        return failure(:forbidden, "account_terminated", "This account has been terminated. Contact an administrator if you believe this is a mistake.")
      end

      unless user.staff_role?
        return failure(:forbidden, "tax_staff_role_required", "Shared staff access is only permitted for staff accounts.")
      end

      unless user.role == verification.tax_role
        return failure(
          :forbidden,
          "tax_role_mismatch",
          "Your Cornerstone Payroll staff grant role does not match your Cornerstone Tax role. Contact an administrator."
        )
      end

      sync_verified_payroll_grant_id(user, verification)
    end

    def sync_verified_payroll_grant_id(user, verification)
      return user if TaxWriteFence.active?
      return user if verification.grant_id.blank? || user.payroll_grant_id == verification.grant_id

      user.with_lock("FOR UPDATE") do
        if user.terminated?
          return failure(:forbidden, "account_terminated", "This account has been terminated. Contact an administrator if you believe this is a mistake.")
        end

        unless user.staff_role?
          return failure(:forbidden, "tax_staff_role_required", "Shared staff access is only permitted for staff accounts.")
        end

        unless user.role == verification.tax_role
          return failure(
            :forbidden,
            "tax_role_mismatch",
            "Your Cornerstone Payroll staff grant role does not match your Cornerstone Tax role. Contact an administrator."
          )
        end

        if user.payroll_grant_unlinked?(verification.grant_id)
          return failure(:forbidden, "tax_grant_revoked", PayrollStaffAuthClient::DENIAL_MESSAGES.fetch("tax_grant_revoked"))
        end

        identity_matches =
          user.payroll_clerk_id == verification.clerk_id &&
          user.payroll_issuer == verification.issuer &&
          (user.payroll_user_id.nil? ||
            user.payroll_user_id.to_i == verification.payroll_user_id.to_i)

        unless identity_matches
          return failure(:forbidden, "tax_staff_link_mismatch", "Payroll staff identity does not match the linked Cornerstone Tax account.")
        end

        user.update!(payroll_grant_id: verification.grant_id) if user.payroll_grant_id != verification.grant_id
        user
      end
    rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
      failure(:forbidden, "tax_staff_link_mismatch", "Payroll staff identity does not match the linked Cornerstone Tax account.")
    end

    def bind_first_time_payroll_staff(verification)
      if TaxWriteFence.active?
        return failure(:service_unavailable, "tax_write_fence_active", TaxWriteFence::MESSAGE)
      end

      if verification.tax_user_id.blank? || verification.payroll_user_id.blank?
        return failure(:forbidden, "tax_staff_link_missing", "Your Payroll account is not linked to a Cornerstone Tax staff account.")
      end

      candidate = nil
      User.transaction do
        candidate = User.lock("FOR UPDATE").find_by(id: verification.tax_user_id)

        if candidate.nil?
          return failure(:forbidden, "tax_staff_link_missing", "Your Payroll account is not linked to a Cornerstone Tax staff account.")
        end

        if candidate.terminated?
          return failure(:forbidden, "account_terminated", "This account has been terminated. Contact an administrator if you believe this is a mistake.")
        end

        unless candidate.staff_role?
          return failure(:forbidden, "tax_staff_role_required", "Shared staff access is only permitted for staff accounts.")
        end

        unless candidate.payroll_only_clerk_id?
          return failure(:forbidden, "tax_staff_link_missing", "Your Payroll account is not linked to a Cornerstone Tax staff account.")
        end

        if candidate.payroll_grant_unlinked?(verification.grant_id)
          return failure(:forbidden, "tax_grant_revoked", PayrollStaffAuthClient::DENIAL_MESSAGES.fetch("tax_grant_revoked"))
        end

        if candidate.last_unlinked_payroll_user_id.present? &&
           candidate.last_unlinked_payroll_user_id.to_i == verification.payroll_user_id.to_i &&
           candidate.unlinked_payroll_grant_ids.empty?
          return failure(:forbidden, "tax_grant_revoked", PayrollStaffAuthClient::DENIAL_MESSAGES.fetch("tax_grant_revoked"))
        end

        if verification.grant_id.blank?
          if candidate.last_unlinked_payroll_user_id.present? || candidate.unlinked_payroll_grant_ids.any?
            return failure(:forbidden, "tax_grant_revoked", PayrollStaffAuthClient::DENIAL_MESSAGES.fetch("tax_grant_revoked"))
          end

          return failure(:forbidden, "tax_grant_missing", PayrollStaffAuthClient::DENIAL_MESSAGES.fetch("tax_grant_missing"))
        end

        if candidate.has_payroll_shared_identity?
          identity_matches =
            candidate.payroll_clerk_id == verification.clerk_id &&
            candidate.payroll_issuer == verification.issuer &&
            (candidate.payroll_user_id.nil? ||
              candidate.payroll_user_id.to_i == verification.payroll_user_id.to_i)

          unless identity_matches
            return failure(:forbidden, "tax_staff_link_mismatch", "Payroll staff identity does not match the linked Cornerstone Tax account.")
          end

          unless candidate.role == verification.tax_role
            return failure(
              :forbidden,
              "tax_role_mismatch",
              "Your Cornerstone Payroll staff grant role does not match your Cornerstone Tax role. Contact an administrator."
            )
          end

          candidate.update!(payroll_grant_id: verification.grant_id) if candidate.payroll_grant_id != verification.grant_id
          return candidate
        end

        unless candidate.role == verification.tax_role
          return failure(
            :forbidden,
            "tax_role_mismatch",
            "Your Cornerstone Payroll staff grant role does not match your Cornerstone Tax role. Contact an administrator."
          )
        end

        candidate.update!(
          payroll_clerk_id: verification.clerk_id,
          payroll_issuer: verification.issuer,
          payroll_user_id: verification.payroll_user_id,
          payroll_grant_id: verification.grant_id,
          shared_staff_login_migrated_at: Time.current
        )

        AuditLog.log(
          auditable: candidate,
          action: "updated",
          user: candidate,
          changes_made: {
            "payroll_clerk_id" => { from: nil, to: verification.clerk_id },
            "payroll_issuer" => { from: nil, to: verification.issuer },
            "payroll_user_id" => { from: nil, to: verification.payroll_user_id },
            "payroll_grant_id" => { from: nil, to: verification.grant_id },
            "tax_role" => { from: nil, to: verification.tax_role }
          },
          metadata: "Bound first-time shared Payroll staff identity via verified grant"
        )

        candidate
      end
    rescue ActiveRecord::RecordNotUnique
      failure(:forbidden, "tax_staff_link_mismatch", "Payroll staff identity is already linked to another Cornerstone Tax account.")
    rescue ActiveRecord::RecordInvalid => e
      raise unless candidate && e.record == candidate

      failure(:forbidden, "tax_staff_link_mismatch", "Payroll staff identity could not be linked to this Cornerstone Tax account.")
    end

    def authenticate_legacy_tax(
      token:,
      allow_clerk_email_fallback:,
      allow_email_binding:,
      requested_email_binding:,
      allow_auto_create:,
      allow_profile_sync:,
      sync_email:,
      not_found_status:,
      not_found_message:
    )
      decoded = ClerkAuth.verify(token)
      unless decoded
        return failure(:unauthorized, "invalid_token", "Invalid or expired token")
      end

      clerk_id = decoded["sub"].to_s.strip
      if clerk_id.blank? ||
         clerk_id.start_with?(User::PENDING_CLERK_ID_PREFIX) ||
         clerk_id.start_with?(User::PAYROLL_ONLY_CLERK_ID_PREFIX)
        return failure(:unauthorized, "invalid_token", "Invalid or expired token")
      end

      email = decoded["email"] || decoded["primary_email_address"]
      first_name = decoded["first_name"]
      last_name = decoded["last_name"]

      if email.blank? && allow_clerk_email_fallback
        Rails.logger.info "JWT for clerk_id=#{clerk_id} has no email claim. Attempting Clerk API fallback."
        email = ClerkAuth.fetch_user_email(clerk_id)
      end

      user = User.find_by(clerk_id: clerk_id)

      if user
        denial = fence_or_termination_failure(user)
        return denial if denial

        if allow_profile_sync
          sync_legacy_profile(user, email: email, first_name: first_name, last_name: last_name, sync_email: sync_email)
        end

        return legacy_success(user)
      end

      if allow_email_binding && email.present?
        candidate = User.find_by("LOWER(email) = ?", email.downcase)
        if candidate
          bound_result = bind_legacy_email_candidate(
            candidate: candidate,
            clerk_id: clerk_id,
            email: email,
            first_name: first_name,
            last_name: last_name,
            allow_profile_sync: allow_profile_sync,
            sync_email: sync_email
          )
          return bound_result if bound_result
        end
      elsif allow_email_binding && email.blank?
        Rails.logger.warn "No email in JWT for clerk_id=#{clerk_id}. Cannot link invited user. Verify Clerk JWT template includes email claim."
      end

      if allow_auto_create && User.count.zero?
        new_user = User.create(
          clerk_id: clerk_id,
          email: email.presence || "#{clerk_id}@placeholder.local",
          first_name: first_name,
          last_name: last_name,
          role: "admin"
        )
        return legacy_success(new_user) if new_user.persisted?
      end

      if TaxWriteFence.active? && requested_email_binding && email.present?
        pending_candidate = User.find_by("LOWER(email) = ?", email.downcase)
        if pending_candidate
          denial = fence_or_termination_failure(pending_candidate)
          return denial if denial

          if eligible_for_legacy_email_binding?(pending_candidate)
            return failure(:service_unavailable, "tax_write_fence_active", TaxWriteFence::MESSAGE)
          end
        end
      end

      failure(not_found_status, "user_not_invited", not_found_message)
    end

    def bind_legacy_email_candidate(candidate:, clerk_id:, email:, first_name:, last_name:, allow_profile_sync:, sync_email:)
      candidate.with_lock(User::ROW_MUTEX) do
        denial = fence_or_termination_failure(candidate)
        return denial if denial

        if candidate.clerk_id == clerk_id
          if allow_profile_sync
            sync_legacy_profile(candidate, email: email, first_name: first_name, last_name: last_name, sync_email: sync_email)
          end
          return legacy_success(candidate)
        end

        if eligible_for_legacy_email_binding?(candidate)
          candidate.update!(clerk_id: clerk_id)
          if allow_profile_sync
            sync_legacy_profile(candidate, email: email, first_name: first_name, last_name: last_name, sync_email: sync_email)
          end
          return legacy_success(candidate)
        end

        failure(
          :forbidden,
          "email_binding_denied",
          "This account cannot be linked by email. Please sign in with your existing account or contact an administrator."
        )
      end
    rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid
      failure(
        :forbidden,
        "email_binding_denied",
        "This account cannot be linked by email. Please sign in with your existing account or contact an administrator."
      )
    end

    def fence_or_termination_failure(user)
      if (user.shared_staff_migrated? || user.payroll_only_clerk_id?) && shared_staff_login_enabled?
        message =
          if user.shared_staff_migrated?
            "Your staff account has migrated to shared Cornerstone Payroll sign-in. Please sign in at /staff."
          else
            "Your staff account uses shared Cornerstone Payroll sign-in. Please sign in at /staff."
          end
        return failure(
          :forbidden,
          "legacy_staff_auth_fenced",
          message
        )
      end

      if user.terminated?
        return failure(
          :forbidden,
          "account_terminated",
          "This account has been terminated. Contact an administrator if you believe this is a mistake."
        )
      end

      nil
    end

    def eligible_for_legacy_email_binding?(candidate)
      return false unless candidate.clerk_id.to_s.start_with?(User::PENDING_CLERK_ID_PREFIX)
      return true if candidate.role == "client"
      return false if shared_staff_login_enabled?

      candidate.staff_role? &&
        !candidate.payroll_identity_linked? &&
        !candidate.shared_staff_migrated?
    end

    def sync_legacy_profile(user, email:, first_name:, last_name:, sync_email:)
      updates = {}
      if email.present? && email.downcase != user.email.to_s.downcase
        if sync_email
          updates[:email] = email.downcase
        elsif user.email.to_s.include?("@placeholder.local")
          updates[:email] = email
        end
      end
      updates[:first_name] = first_name if first_name.present? && first_name != user.first_name
      updates[:last_name] = last_name if last_name.present? && last_name != user.last_name

      user.update(updates) if updates.any?
    end

    def legacy_success(user)
      AuthResult.new(
        authenticated: true,
        status: :ok,
        user: user,
        issuer_kind: :legacy,
        effective_role: user.role
      )
    end

    def failure(status, code, error)
      AuthResult.new(
        authenticated: false,
        status: status,
        code: code,
        error: error
      )
    end
  end
end
