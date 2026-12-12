# frozen_string_literal: true

class ApplicationController < ActionController::API
  prepend_before_action :enforce_tax_write_fence!

  private

  def enforce_tax_write_fence!
    return unless TaxWriteFence.request_blocked?(
      request: request,
      controller_path: controller_path,
      action_name: action_name
    )

    response.headers["Cache-Control"] = "no-store"
    render json: TaxWriteFence.response_payload, status: :service_unavailable
  end
end
