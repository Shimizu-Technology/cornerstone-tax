# frozen_string_literal: true

require "rails_helper"
require_relative "../support/env_helpers"

RSpec.describe "Staff vs client URLs in outbound email" do
  include EnvHelpers

  let(:client_url) { "https://client.example.com" }
  let(:staff_url) { "https://staff.example.com" }
  let(:admin) { create(:user, :admin) }
  let(:base_env) do
    {
      "RESEND_API_KEY" => "re_test_key",
      "FRONTEND_URL" => client_url,
      "PAYROLL_STAFF_ALLOWED_ORIGINS" => staff_url
    }
  end

  describe EmailService do
    let(:sent) { [] }

    before { allow(Resend::Emails).to receive(:send) { |payload| sent << payload; { "id" => "msg_1" } } }

    def invite(user)
      described_class.send_invitation_email(user: user, invited_by: admin)
      sent.last[:html]
    end

    context "with shared staff login enabled" do
      around { |example| with_env(base_env.merge("PAYROLL_SHARED_STAFF_LOGIN_ENABLED" => "true")) { example.run } }

      it "points shared staff invitations at the staff origin" do
        staff = create(:user, :employee, clerk_id: User.generate_payroll_only_clerk_id, email: "shared.staff@example.com")
        html = invite(staff)

        expect(html).to include("#{staff_url}/staff/sign-in")
        expect(html).not_to include(client_url)
      end

      it "keeps client portal invitations on FRONTEND_URL" do
        client = create(:user, role: "client", clerk_id: "pending_client_origin", email: "client.invite@example.com")
        html = invite(client)

        expect(html).to include("#{client_url}/portal")
        expect(html).not_to include(staff_url)
      end

      it "keeps legacy staff invitations on FRONTEND_URL" do
        legacy = create(:user, :employee, clerk_id: "pending_legacy_origin", email: "legacy.staff@example.com")
        html = invite(legacy)

        expect(html).to include(client_url)
        expect(html).not_to include(staff_url)
      end
    end

    context "with shared staff login disabled" do
      around { |example| with_env(base_env.merge("PAYROLL_SHARED_STAFF_LOGIN_ENABLED" => "false")) { example.run } }

      it "falls back to FRONTEND_URL for shared staff invitations" do
        staff = create(:user, :employee, clerk_id: User.generate_payroll_only_clerk_id, email: "fallback.staff@example.com")
        html = invite(staff)

        expect(html).to include("#{client_url}/staff/sign-in")
        expect(html).not_to include(staff_url)
      end
    end
  end

  describe NotificationService do
    let(:notification) { double("Notification", mark_sent!: true, mark_failed!: true) }
    let(:client) { double("Client", email: "c@example.com", full_name: "Casey Client") }
    let(:tax_return) { double("TaxReturn", id: 42) }
    let(:captured) { {} }

    before do
      allow(Resend::Emails).to receive(:send).and_return({ "id" => "msg_1" })
      allow(described_class).to receive(:document_upload_html) { |**kwargs| captured[:admin_url] = kwargs[:admin_url]; "<html></html>" }
      allow(described_class).to receive(:status_change_html) { |**kwargs| captured[:portal_url] = kwargs[:portal_url]; "<html></html>" }
      allow(described_class).to receive(:status_change_subject).and_return("Subject")
    end

    def send_document_upload
      described_class.send(
        :send_document_upload_email,
        notification: notification, client: client, tax_return: tax_return,
        document: double("Document"), admin_email: "admin@example.com"
      )
    end

    def send_status_change
      described_class.send(
        :send_status_change_email,
        notification: notification, client: client, tax_return: tax_return, new_stage: double("Stage")
      )
    end

    context "with shared staff login enabled" do
      around { |example| with_env(base_env.merge("PAYROLL_SHARED_STAFF_LOGIN_ENABLED" => "true")) { example.run } }

      it "links admin document-upload emails to the staff origin" do
        send_document_upload
        expect(captured[:admin_url]).to eq("#{staff_url}/admin/returns/42")
      end

      it "keeps client status-change portal links on FRONTEND_URL" do
        send_status_change
        expect(captured[:portal_url]).to eq("#{client_url}/portal/returns/42")
      end
    end

    context "with shared staff login disabled" do
      around { |example| with_env(base_env.merge("PAYROLL_SHARED_STAFF_LOGIN_ENABLED" => "false")) { example.run } }

      it "falls back to FRONTEND_URL for admin links" do
        send_document_upload
        expect(captured[:admin_url]).to eq("#{client_url}/admin/returns/42")
      end
    end
  end
end
