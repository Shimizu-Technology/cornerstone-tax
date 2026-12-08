# frozen_string_literal: true

# Which staff members have moved their live time to Cornerstone Payroll, and
# from which Guam date. Additive and reversible: nothing in time_entries or the
# records linked to it is touched, so old time, practice tasks, returns and
# saved exports stay exactly as they were. Behavior reads this table only while
# PAYROLL_TIME_HANDOFF_ENABLED is true.
class CreateUserTimekeepingHandoffs < ActiveRecord::Migration[8.1]
  def change
    create_table :user_timekeeping_handoffs do |t|
      t.references :user, null: false, foreign_key: { on_delete: :restrict }, index: { unique: true }
      t.date :moved_on, null: false
      t.references :moved_by_user, null: true, foreign_key: { to_table: :users, on_delete: :nullify }
      t.text :note

      t.timestamps
    end

    add_index :user_timekeeping_handoffs, :moved_on
    add_check_constraint :user_timekeeping_handoffs, "length(note) <= 2000", name: "check_user_timekeeping_handoffs_note_length"
  end
end
