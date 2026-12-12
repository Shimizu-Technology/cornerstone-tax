# frozen_string_literal: true

# Two-step legacy write-fence for Cornerstone Tax cutover (p4.06 / #998).
#
# Controlled by ENV["TAX_WRITE_FENCE_STAGE"]:
# - "off" (or blank/unset): normal operation.
# - "drain" (Step A, 65-minute S3 presigned-upload drain window > 3,600s TTL):
#   blocks all new mutating requests (staff, admin, portal, public intake,
#   contact, upload presigns) and skips recurring/notification jobs, while
#   allowing ONLY the three in-flight upload confirmation POST endpoints to
#   complete safely.
# - "locked" (Step B): blocks ALL mutating requests including upload
#   confirmations, leaving the app strictly read-only for final delta snapshot
#   and forward-fix burn-in.
# - Any unrecognized non-blank value fails closed as "locked".
module TaxWriteFence
  class BlockedError < StandardError; end

  ENV_KEY = "TAX_WRITE_FENCE_STAGE"
  MESSAGE = "Cornerstone Tax is in read-only migration mode and is temporarily not accepting changes."

  # In-flight S3 upload confirmation endpoints allowed to finish during Step A ("drain").
  UPLOAD_CONFIRMATION_ROUTES = [
    [ "api/v1/intake_documents", "create" ],
    [ "api/v1/documents", "create" ],
    [ "api/v1/portal/documents", "create" ]
  ].freeze

  # GET/HEAD endpoints that persist ReportExport snapshot rows and must be fenced.
  MUTATING_READ_ROUTES = [
    [ "api/v1/payroll/time_summaries", "show" ],
    [ "api/v1/admin/hours_reports", "pdf" ],
    [ "api/v1/admin/hours_reports", "timesheet_pdf" ],
    [ "api/v1/admin/hours_reports", "detailed_csv" ],
    [ "api/v1/admin/hours_reports", "summary_csv" ]
  ].freeze

  module_function

  def stage
    raw = ENV[ENV_KEY].to_s.strip.downcase
    return :off if raw.empty? || raw == "off"
    return :drain if raw == "drain"
    return :locked if raw == "locked"

    Rails.logger.warn("[TaxWriteFence] Unrecognized #{ENV_KEY} value; failing closed to locked")
    :locked
  end

  def active?
    stage != :off
  end

  def drain?
    stage == :drain
  end

  def locked?
    stage == :locked
  end

  def jobs_blocked?
    active?
  end

  def request_blocked?(request:, controller_path:, action_name:)
    current_stage = stage
    return false if current_stage == :off
    return false if request.options?

    route = [ controller_path.to_s, action_name.to_s ]
    if request.get? || request.head?
      return MUTATING_READ_ROUTES.include?(route)
    end

    return false if current_stage == :drain && request.post? && UPLOAD_CONFIRMATION_ROUTES.include?(route)

    true
  end

  def response_payload
    {
      error: "tax_write_fence_active",
      stage: stage.to_s,
      message: MESSAGE
    }
  end
end
