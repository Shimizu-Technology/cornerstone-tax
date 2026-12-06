# frozen_string_literal: true

# One archive, unarchive or merge of a client. Append-only: the effective
# status on any date is read from these rows, never rewritten.
class ClientStatusEvent < ApplicationRecord
  KINDS = %w[archived unarchived merged].freeze

  belongs_to :client
  belongs_to :merged_into_client, class_name: "Client", optional: true
  belongs_to :actor_user, class_name: "User", optional: true

  validates :kind, inclusion: { in: KINDS }
  validates :effective_at, presence: true
  validate :merge_target_matches_kind

  before_update { throw(:abort) }
  before_destroy { throw(:abort) }

  scope :chronological, -> { order(:effective_at, :id) }

  def readonly?
    persisted? || super
  end

  private

  def merge_target_matches_kind
    if kind == "merged"
      errors.add(:merged_into_client, "must be chosen") if merged_into_client_id.blank?
      errors.add(:merged_into_client, "can't be the client itself") if merged_into_client_id == client_id
    elsif merged_into_client_id.present?
      errors.add(:merged_into_client, "must be empty unless the client was merged")
    end
  end
end
