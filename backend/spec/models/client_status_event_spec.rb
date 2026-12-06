# frozen_string_literal: true

require "rails_helper"

RSpec.describe ClientStatusEvent, type: :model do
  let(:staff) { create(:user, :admin) }
  let(:client) { Client.create!(first_name: "A", last_name: "A", client_type: "business", business_name: "Alpha Co") }
  let(:target) { Client.create!(first_name: "T", last_name: "T", client_type: "business", business_name: "Target Co") }

  it "records archive, unarchive and merge with who and when" do
    client.archive!(actor: staff)
    client.unarchive!(actor: staff)
    client.archive!(merged_into: target, actor: staff)

    events = client.status_events.chronological
    expect(events.map(&:kind)).to eq(%w[archived unarchived merged])
    expect(events.map(&:actor_user_id).uniq).to eq([ staff.id ])
    expect(events.last.merged_into_client).to eq(target)
    expect(client.reload.archived_at).to be_present
  end

  it "records nothing when the client can't be archived" do
    internal = Client.ensure_internal!

    expect { internal.archive! }.to raise_error(ActiveRecord::RecordInvalid)
    expect(internal.status_events).to be_empty
    expect(internal.reload.archived_at).to be_nil
  end

  it "needs a different client as the merge target" do
    expect(described_class.new(client: client, kind: "merged", effective_at: Time.current, merged_into_client: client)).not_to be_valid
    expect(described_class.new(client: client, kind: "merged", effective_at: Time.current)).not_to be_valid
    expect(described_class.new(client: client, kind: "archived", effective_at: Time.current, merged_into_client: target)).not_to be_valid
  end

  it "can't be changed or deleted once written" do
    client.archive!
    event = client.status_events.sole

    expect { event.update!(kind: "unarchived") }.to raise_error(ActiveRecord::ReadOnlyRecord)
    expect(event.destroy).to be(false)
    expect(described_class.where(id: event.id)).to exist
  end

  it "refuses an invalid kind at the database too" do
    expect do
      ActiveRecord::Base.connection.execute("INSERT INTO client_status_events (client_id, kind, effective_at, created_at) VALUES (#{client.id}, 'bogus', NOW(), NOW())")
    end.to raise_error(ActiveRecord::StatementInvalid, /client_status_events_kind_check/)
  end
end
