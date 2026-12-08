# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("db/migrate/20261208010000_create_user_timekeeping_handoffs").to_s

# Runs the real migration inside the example's transaction (PostgreSQL DDL is
# transactional): down drops only the handoff table, up recreates it, and the
# time ledger it sits beside is untouched either way.
RSpec.describe CreateUserTimekeepingHandoffs do
  let(:migration) { described_class.new }
  let(:connection) { ActiveRecord::Base.connection }

  after { UserTimekeepingHandoff.reset_column_information }

  it "reverses cleanly and re-applies without touching time entries" do
    user = create(:user, :employee)
    entry = create(:time_entry, user: user, work_date: Date.new(2026, 12, 1))

    ActiveRecord::Migration.suppress_messages { migration.migrate(:down) }
    expect(connection.table_exists?(:user_timekeeping_handoffs)).to be(false)
    expect(TimeEntry.find(entry.id).user_id).to eq(user.id)

    ActiveRecord::Migration.suppress_messages { migration.migrate(:up) }
    UserTimekeepingHandoff.reset_column_information
    expect(connection.table_exists?(:user_timekeeping_handoffs)).to be(true)
    expect(connection.index_exists?(:user_timekeeping_handoffs, :user_id, unique: true)).to be(true)
    expect(UserTimekeepingHandoff.create!(user: user, moved_on: Date.new(2026, 12, 15))).to be_persisted
    expect(TimeEntry.find(entry.id)).to be_present
  end

  it "allows one handoff per person and requires a date" do
    user = create(:user, :employee)
    UserTimekeepingHandoff.create!(user: user, moved_on: Date.new(2026, 12, 15))

    expect(UserTimekeepingHandoff.new(user: user, moved_on: Date.new(2026, 12, 20))).not_to be_valid
    expect { connection.execute("INSERT INTO user_timekeeping_handoffs (user_id, created_at, updated_at) VALUES (#{user.id}, NOW(), NOW())") }
      .to raise_error(ActiveRecord::NotNullViolation)
  end
end
