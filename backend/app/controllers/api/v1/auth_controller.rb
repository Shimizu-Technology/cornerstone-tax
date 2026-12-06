# frozen_string_literal: true

module Api
  module V1
    class AuthController < BaseController
      # GET/POST /api/v1/auth/me
      # Returns the current authenticated user using the shared TaxRequestAuthenticator.
      skip_before_action :authenticate_user!, only: [ :me ], raise: false

      def me
        response.headers["Cache-Control"] = "no-store"

        result = TaxRequestAuthenticator.authenticate(
          request: request,
          allow_clerk_email_fallback: true,
          sync_email: true,
          not_found_status: :forbidden,
          not_found_message: "Access denied. You haven't been invited to this system. Please contact an administrator."
        )

        unless result.authenticated?
          return render_auth_failure(result)
        end

        user = result.user

        render json: {
          user: {
            id: user.id,
            email: user.email,
            first_name: user.first_name,
            last_name: user.last_name,
            full_name: user.full_name,
            role: result.effective_role,
            is_admin: result.admin?,
            is_staff: result.staff?,
            is_client: result.client?,
            employment_status: user.employment_status,
            client_id: user.client_id,
            created_at: user.created_at,
            auth_issuer: result.issuer_kind.to_s
          }
        }
      end
    end
  end
end
