# frozen_string_literal: true

# Concern for Clerk JWT and Payroll shared staff request authentication.
# Delegates all issuer dispatch and verification to TaxRequestAuthenticator.
module ClerkAuthenticatable
  extend ActiveSupport::Concern

  private

  def authenticate_user!
    result = TaxRequestAuthenticator.authenticate(request: request)
    @current_auth_result = result

    unless result.authenticated?
      render_auth_failure(result)
      return
    end

    @current_user = result.user
  end

  def authenticate_user_optional
    return unless request.headers["Authorization"].present?

    result = TaxRequestAuthenticator.authenticate(
      request: request,
      allow_email_binding: false,
      allow_auto_create: false,
      allow_profile_sync: false
    )

    return unless result.authenticated?

    @current_auth_result = result
    @current_user = result.user
  end

  def current_user
    @current_user
  end

  def current_auth_result
    @current_auth_result
  end

  def require_admin!
    authenticate_user! unless @current_auth_result&.authenticated?
    return if performed?

    unless @current_auth_result&.admin?
      render_forbidden("Admin access required", code: "admin_required")
    end
  end

  def require_staff!
    authenticate_user! unless @current_auth_result&.authenticated?
    return if performed?

    unless @current_auth_result&.staff?
      render_forbidden("Staff access required", code: "staff_required")
    end
  end

  def require_client!
    authenticate_user! unless @current_auth_result&.authenticated?
    return if performed?

    if @current_auth_result&.payroll?
      render_forbidden("Client portal requires a Cornerstone Tax client account", code: "client_issuer_required")
      return
    end

    unless @current_auth_result&.client?
      render_forbidden("Client access required", code: "client_required")
      return
    end

    unless @current_user&.client_id.present?
      render_forbidden("No client profile linked to this account", code: "client_profile_missing")
      return
    end
  end

  def render_auth_failure(result)
    payload = { error: result.error }
    payload[:code] = result.code if result.code.present?
    render json: payload, status: result.status
  end

  def render_unauthorized(message = "Unauthorized", code: nil)
    payload = { error: message }
    payload[:code] = code if code.present?
    render json: payload, status: :unauthorized
  end

  def render_forbidden(message = "Forbidden", code: nil)
    payload = { error: message }
    payload[:code] = code if code.present?
    render json: payload, status: :forbidden
  end
end
