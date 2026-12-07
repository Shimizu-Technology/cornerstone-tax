# frozen_string_literal: true

require "digest"

module Payroll
  # The client, category and task choices Cornerstone Payroll offers on its
  # clock (Work Choices v1). Tax stays the one place these lists are edited;
  # Payroll mirrors them. Archived, merged and deactivated choices are listed
  # too, with when they changed, so Payroll can refuse them for new time while
  # old work keeps the attribution it was recorded with. Read-only; carries no
  # contact details, pay data or return information.
  class WorkChoicesBuilder
    SCHEMA_VERSION = "1.0"

    def call
      # One snapshot, so a merge can't appear in the events without its client.
      clients, events, categories, tasks = TimeEntry.consistent_read do
        [ Client.order(:id).to_a, ClientStatusEvent.chronological.to_a,
          ServiceType.order(:position, :name, :id).to_a, ServiceTask.order(:service_type_id, :position, :name, :id).to_a ]
      end

      body = {
        clients: client_rows(clients, events),
        categories: categories.map { |category| category_row(category) },
        tasks: tasks.map { |task| task_row(task) },
        client_events: events.map { |event| event_row(event) }
      }
      { schema_version: SCHEMA_VERSION, source: "cornerstone_tax", generated_at: Time.current.utc.iso8601,
        catalog_revision: Digest::SHA256.hexdigest(JSON.generate(body)) }.merge(body)
    end

    private

    def client_rows(clients, events)
      latest_by_client = events.group_by(&:client_id).transform_values(&:last)
      by_id = clients.index_by(&:id)
      clients.map do |client|
        latest = latest_by_client[client.id]
        status = status_for(client, latest)
        {
          id: client.id,
          name: client.display_name,
          client_type: client.client_type,
          system_kind: client.system_kind,
          status: status,
          status_effective_at: (client.archived_at || latest&.effective_at)&.utc&.iso8601,
          merged_into_client_id: status == "merged" ? latest.merged_into_client_id : nil,
          current_client_id: current_client_id(client, status, latest, by_id, latest_by_client)
        }
      end
    end

    def status_for(client, latest)
      return "active" if client.archived_at.nil?

      latest&.kind == "merged" ? "merged" : "archived"
    end

    def current_client_id(client, status, latest, by_id, latest_by_client)
      case status
      when "active" then client.id
      when "merged" then current_target(latest.merged_into_client_id, by_id, latest_by_client)
      end
    end

    # Follows a merge chain to the client whose work this client's work now
    # belongs to; nil when the chain ends in an archived client or loops. Every
    # step visits a new client, so a finite chain of any length ends.
    def current_target(client_id, by_id, latest_by_client)
      seen = Set.new
      loop do
        return nil if client_id.nil? || !seen.add?(client_id)

        client = by_id[client_id]
        return nil if client.nil?
        return client.id if client.archived_at.nil?

        latest = latest_by_client[client.id]
        return nil unless latest&.kind == "merged"

        client_id = latest.merged_into_client_id
      end
    end

    def category_row(category)
      { id: category.id, name: category.name, internal: category.internal, system_key: category.system_key,
        color: category.color, is_active: category.is_active, position: category.position }
    end

    def task_row(task)
      { id: task.id, category_id: task.service_type_id, name: task.name, is_active: task.is_active, position: task.position }
    end

    def event_row(event)
      { id: event.id, client_id: event.client_id, kind: event.kind, effective_at: event.effective_at.utc.iso8601,
        merged_into_client_id: event.merged_into_client_id }
    end
  end
end
