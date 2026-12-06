# frozen_string_literal: true

# Append-only history of when a client was archived, unarchived or merged into
# another client. Cornerstone Payroll mirrors the current choice list from the
# work choices feed and keeps old work attributed to the choice that was used
# at the time, so it needs the effective dates, not only today's state.
class CreateClientStatusEvents < ActiveRecord::Migration[8.1]
  def up
    create_table :client_status_events do |t|
      # The history index below leads with client_id, so no separate one.
      t.references :client, null: false, index: false, foreign_key: { on_delete: :restrict }
      t.string :kind, null: false
      t.datetime :effective_at, null: false
      t.references :merged_into_client, foreign_key: { to_table: :clients, on_delete: :restrict }
      t.references :actor_user, foreign_key: { to_table: :users, on_delete: :nullify }
      t.datetime :created_at, null: false

      t.index %i[client_id effective_at id], name: "idx_client_status_events_client_history"
      t.check_constraint "kind IN ('archived', 'unarchived', 'merged')", name: "client_status_events_kind_check"
      t.check_constraint "(kind = 'merged') = (merged_into_client_id IS NOT NULL) AND merged_into_client_id IS DISTINCT FROM client_id",
                         name: "client_status_events_merge_target_check"
    end

    # Clients archived before this history existed keep their archive date.
    execute <<~SQL
      INSERT INTO client_status_events (client_id, kind, effective_at, created_at)
      SELECT id, 'archived', archived_at, NOW() FROM clients WHERE archived_at IS NOT NULL
    SQL
  end

  def down
    drop_table :client_status_events
  end
end
