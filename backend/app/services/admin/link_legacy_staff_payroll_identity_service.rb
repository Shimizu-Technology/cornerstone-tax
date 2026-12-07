# frozen_string_literal: true

module Admin
  # Links a pre-existing, activated legacy Tax staff account to its Cornerstone
  # Payroll shared-login identity BEFORE PAYROLL_SHARED_STAFF_LOGIN_ENABLED is
  # turned on. Without it a legacy account (real Tax clerk_id, no Payroll
  # identity) is refused by TaxRequestAuthenticator#bind_first_time_payroll_staff,
  # which only binds payroll_only_* accounts.
  #
  # The legacy clerk_id is never touched, so turning the flag back off keeps
  # legacy Tax sign-in working. Re-running with identical values is a no-op;
  # any differing existing link is a conflict and is never overwritten.
  class LinkLegacyStaffPayrollIdentityService
    DEFAULT_REASON = "Pre-flip legacy staff shared login link"
    # PostgreSQL signed bigint maximum; anything larger raises ActiveModel::RangeError.
    MAX_ID = 9_223_372_036_854_775_807

    class Error < StandardError; end
    class ValidationError < Error; end
    class NotFoundError < Error; end
    class ConflictError < Error; end

    Result = Struct.new(
      :status, :changed, :user, :migrated_at,
      :payroll_issuer, :payroll_user_id, :payroll_grant_id,
      keyword_init: true
    ) do
      def changed?
        changed == true
      end

      def linked?
        status == :linked
      end

      def already_linked?
        status == :already_linked
      end

      def dry_run?
        status == :dry_run_link
      end
    end

    def self.call(**kwargs)
      new(**kwargs).call
    end

    def initialize(
      tax_user_id:,
      payroll_user_id:,
      payroll_grant_id:,
      payroll_clerk_id:,
      expected_tax_role:,
      payroll_issuer: nil,
      actor: nil,
      reason: nil,
      dry_run: false
    )
      @tax_user_id = positive_integer!(:tax_user_id, tax_user_id)
      @payroll_user_id = positive_integer!(:payroll_user_id, payroll_user_id)
      @payroll_grant_id = positive_integer!(:payroll_grant_id, payroll_grant_id)
      @payroll_clerk_id = normalize_payroll_clerk_id!(payroll_clerk_id)
      @expected_tax_role = normalize_expected_role!(expected_tax_role)
      @payroll_issuer = normalize_issuer!(payroll_issuer)
      @actor = validate_actor!(actor)
      @reason = reason.to_s.strip.presence || DEFAULT_REASON
      @dry_run = dry_run == true
    end

    def call
      result = nil

      user = nil

      # requires_new makes the dry run's Rollback real even when a caller
      # already holds a joinable outer transaction (a bare nested transaction
      # would swallow the Rollback and commit the writes).
      User.transaction(requires_new: true) do
        user = User.lock(User::ROW_MUTEX).find_by(id: @tax_user_id)
        raise NotFoundError, "Tax user ##{@tax_user_id} was not found" if user.nil?

        assert_linkable!(user)

        result =
          if user.has_payroll_shared_identity?
            existing_link_result!(user)
          else
            link!(user)
          end

        # Rolling back after the real writes still exercises the unique
        # indexes and validations, but persists nothing (not even the audit row).
        raise ActiveRecord::Rollback if @dry_run
      end

      # The rollback leaves the in-memory record holding the unpersisted
      # payroll attributes; reload so the caller sees what is really stored.
      user.reload if @dry_run

      result
    rescue ActiveRecord::RecordNotUnique
      raise ConflictError,
            "Another Tax user#{holder_label} already holds this Payroll clerk id, Payroll user id, or " \
            "Payroll grant id. Nothing was changed."
    rescue ActiveRecord::RecordInvalid => e
      messages = e.record.errors.full_messages.to_sentence

      unless e.record.is_a?(User)
        raise ValidationError, "Link rejected by #{e.record.class.name} validation: #{messages}"
      end

      if e.record.errors.details.values.flatten.any? { |detail| detail[:error] == :taken }
        raise ConflictError,
              "Another Tax user#{holder_label} already holds this Payroll identity (#{messages}). " \
              "Nothing was changed."
      end

      raise ValidationError, "Link rejected by Tax user validation: #{messages}"
    end

    private

    # Tax user ids (never Clerk ids) of any other account holding part of this
    # identity, so an operator can find the duplicate row immediately.
    def holder_label
      ids = User.where.not(id: @tax_user_id)
                .where(
                  "payroll_clerk_id = :clerk_id OR payroll_user_id = :user_id OR payroll_grant_id = :grant_id",
                  clerk_id: @payroll_clerk_id, user_id: @payroll_user_id, grant_id: @payroll_grant_id
                )
                .order(:id).pluck(:id)
      ids.any? ? " (##{ids.join(', #')})" : ""
    end

    def assert_linkable!(user)
      if user.terminated?
        raise ConflictError, "Tax user ##{user.id} is terminated; terminated accounts cannot be linked"
      end

      unless user.staff_role?
        raise ConflictError, "Tax user ##{user.id} is a #{user.role}; only staff accounts can be linked"
      end

      if user.pending_legacy_invite?
        raise ConflictError,
              "Tax user ##{user.id} has no activated legacy Tax clerk_id (pending invite); " \
              "the person must sign in to Tax once before linking"
      end

      if user.payroll_only_clerk_id?
        raise ConflictError,
              "Tax user ##{user.id} is a Payroll-only staff account; those bind automatically on first " \
              "shared sign-in. This tool is for pre-existing legacy staff"
      end

      if user.role != @expected_tax_role
        raise ConflictError,
              "Tax role mismatch for user ##{user.id}: expected #{@expected_tax_role}, actual #{user.role}"
      end

      if user.payroll_grant_unlinked?(@payroll_grant_id)
        raise ConflictError,
              "Payroll grant #{@payroll_grant_id} was previously unlinked or revoked for Tax user ##{user.id}"
      end

      # Mirrors TaxRequestAuthenticator#bind_first_time_payroll_staff: that
      # path refuses this Payroll user after an unlink, so linking it here
      # would hand out an identity the login would then reject.
      if user.last_unlinked_payroll_user_id.present? &&
         user.last_unlinked_payroll_user_id.to_i == @payroll_user_id &&
         user.unlinked_payroll_grant_ids.empty?
        raise ConflictError,
              "Payroll user #{@payroll_user_id} was previously unlinked from Tax user ##{user.id}"
      end

      if user.clerk_id == @payroll_clerk_id
        raise ConflictError,
              "Payroll clerk id must be distinct from the legacy Tax clerk_id of user ##{user.id}"
      end
    end

    def existing_link_result!(user)
      mismatches = identity_mismatches(user)

      if mismatches.empty? && user.shared_staff_login_migrated_at.present?
        return build_result(:already_linked, false, user, user.shared_staff_login_migrated_at)
      end

      detail =
        if mismatches.any?
          "differs on #{mismatches.to_sentence}"
        else
          "is only partially linked (shared_staff_login_migrated_at is missing)"
        end
      raise ConflictError,
            "Tax user ##{user.id} already has a Payroll shared identity that #{detail}. " \
            "Refusing to overwrite an existing link; unlink it first if it is wrong"
    end

    def identity_mismatches(user)
      mismatches = []
      mismatches << "payroll_clerk_id" unless user.payroll_clerk_id == @payroll_clerk_id
      mismatches << "payroll_issuer" unless user.payroll_issuer == @payroll_issuer
      mismatches << "payroll_user_id" unless user.payroll_user_id.to_i == @payroll_user_id
      mismatches << "payroll_grant_id" unless user.payroll_grant_id.to_i == @payroll_grant_id
      mismatches
    end

    def link!(user)
      migrated_at = Time.current

      # clerk_id is deliberately absent: the legacy Tax login must survive so
      # turning the shared-login flag off needs no data change.
      user.update!(
        payroll_clerk_id: @payroll_clerk_id,
        payroll_issuer: @payroll_issuer,
        payroll_user_id: @payroll_user_id,
        payroll_grant_id: @payroll_grant_id,
        shared_staff_login_migrated_at: migrated_at
      )

      AuditLog.log(
        auditable: user,
        action: "updated",
        user: @actor,
        changes_made: {
          "payroll_clerk_id" => { from: nil, to: @payroll_clerk_id },
          "payroll_issuer" => { from: nil, to: @payroll_issuer },
          "payroll_user_id" => { from: nil, to: @payroll_user_id },
          "payroll_grant_id" => { from: nil, to: @payroll_grant_id },
          "shared_staff_login_migrated_at" => { from: nil, to: migrated_at.iso8601 },
          "expected_tax_role" => @expected_tax_role,
          "legacy_clerk_id_preserved" => true
        },
        metadata: "Linked legacy Tax staff account to Payroll shared staff identity (operator tool). Reason: #{@reason}"
      )

      build_result(@dry_run ? :dry_run_link : :linked, !@dry_run, user, migrated_at)
    end

    def build_result(status, changed, user, migrated_at)
      Result.new(
        status: status,
        changed: changed,
        user: user,
        migrated_at: migrated_at,
        payroll_issuer: @payroll_issuer,
        payroll_user_id: @payroll_user_id,
        payroll_grant_id: @payroll_grant_id
      )
    end

    def validate_actor!(actor)
      return nil if actor.nil?

      unless actor.is_a?(User) && actor.persisted?
        raise ValidationError, "actor must be a persisted Tax user"
      end
      raise ValidationError, "actor Tax user ##{actor.id} is terminated" if actor.terminated?
      raise ValidationError, "actor Tax user ##{actor.id} must be an admin" unless actor.role == "admin"

      actor
    end

    def positive_integer!(name, value)
      integer =
        case value
        when Integer then value
        when String then value.strip.match?(/\A\d+\z/) ? value.strip.to_i : nil
        end

      if integer.nil? || integer <= 0 || integer > MAX_ID
        raise ValidationError, "#{name} must be a positive integer no larger than #{MAX_ID} (got #{value.inspect})"
      end

      integer
    end

    def normalize_payroll_clerk_id!(value)
      clerk_id = value.to_s.strip
      raise ValidationError, "payroll_clerk_id is required" if clerk_id.blank?

      if clerk_id.start_with?(User::PENDING_CLERK_ID_PREFIX, User::PAYROLL_ONLY_CLERK_ID_PREFIX)
        raise ValidationError,
              "payroll_clerk_id cannot use the #{User::PENDING_CLERK_ID_PREFIX} or " \
              "#{User::PAYROLL_ONLY_CLERK_ID_PREFIX} sentinel prefixes"
      end

      clerk_id
    end

    def normalize_expected_role!(value)
      role = value.to_s.strip
      return role if User::STAFF_ROLES.include?(role)

      raise ValidationError, "expected_tax_role must be one of #{User::STAFF_ROLES.join(', ')} (got #{value.inspect})"
    end

    def normalize_issuer!(override)
      configured = IssuerUrl.normalize_issuer(ENV["PAYROLL_CLERK_ISSUER"])
      value = override.presence || ENV["PAYROLL_CLERK_ISSUER"]
      raise ValidationError, "payroll_issuer is required (pass it or set PAYROLL_CLERK_ISSUER)" if value.to_s.strip.blank?

      issuer = IssuerUrl.normalize_issuer(value)
      raise ValidationError, "payroll_issuer must be a valid http(s) URL" if issuer.nil?

      tax_issuer = ClerkAuth.configured_issuer
      if tax_issuer.present? && issuer == tax_issuer
        raise ValidationError, "payroll_issuer must be distinct from the Tax Clerk issuer"
      end

      # PayrollStaffAuthClient only accepts tokens from PAYROLL_CLERK_ISSUER,
      # so a link under any other issuer could never sign in.
      if configured.present? && issuer != configured
        raise ValidationError,
              "payroll_issuer must match PAYROLL_CLERK_ISSUER (#{configured}); " \
              "Tax would refuse shared sign-in for any other issuer"
      end

      issuer
    end
  end
end
