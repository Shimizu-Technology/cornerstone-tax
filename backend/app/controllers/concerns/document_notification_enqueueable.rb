# frozen_string_literal: true

module DocumentNotificationEnqueueable
  extend ActiveSupport::Concern

  private

  def enqueue_document_upload_notification(document, tax_return)
    if TaxWriteFence.jobs_blocked?
      Rails.logger.info("[TaxWriteFence] tax_write_fence_job_skipped job=DocumentUploadNotificationJob stage=#{TaxWriteFence.stage}")
      return
    end

    DocumentUploadNotificationJob.perform_later(document.id, tax_return.id)
  rescue *document_notification_enqueue_errors => e
    Rails.logger.error(
      "Failed to enqueue document upload notification for document #{document.id}, " \
      "tax return #{tax_return.id}: #{e.class} - #{e.message}"
    )
  end

  def document_notification_enqueue_errors
    [
      ActiveJob::EnqueueError,
      ActiveRecord::StatementInvalid,
      ("SolidQueue::Job::EnqueueError".safe_constantize)
    ].compact
  end
end
