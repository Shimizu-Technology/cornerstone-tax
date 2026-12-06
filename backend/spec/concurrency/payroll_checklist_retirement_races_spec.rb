# frozen_string_literal: true

require "rails_helper"
require Rails.root.join("spec/support/concurrency_helpers").to_s

RSpec.describe "Payroll checklist retirement concurrency", type: :service do
  self.use_transactional_tests = false
  include ConcurrencyHelpers

  let!(:admin) do
    User.create!(
      clerk_id: "spec-admin-retire-race-#{SecureRandom.hex(4)}",
      email: "admin-retire-race-#{SecureRandom.hex(4)}@example.com",
      role: "admin",
      first_name: "Race",
      last_name: "Admin"
    )
  end

  let!(:client) do
    Client.create!(
      first_name: "Race",
      last_name: "Client",
      business_name: "Race Client LLC",
      client_type: "business",
      email: "race-client-#{SecureRandom.hex(4)}@example.com"
    )
  end

  let!(:payroll_template) do
    OperationTemplate.create!(
      name: "Race Payroll Template #{SecureRandom.hex(4)}",
      category: "payroll",
      recurrence_type: "biweekly",
      auto_generate: true,
      is_active: true,
      created_by: admin
    ).tap do |tpl|
      tpl.operation_template_tasks.create!(title: "Get hours from client", position: 1)
    end
  end

  let!(:assignment) do
    ClientOperationAssignment.create!(
      client: client,
      operation_template: payroll_template,
      auto_generate: true,
      assignment_status: "active",
      created_by: admin
    )
  end

  after do
    AuditLog.where(auditable_type: "Client", auditable_id: client.id).delete_all
    OperationTask.where(client_id: client.id).delete_all
    OperationCycle.where(client_id: client.id).delete_all
    ClientPayrollChecklistRetirement.where(client_id: client.id).delete_all
    ClientOperationAssignment.where(client_id: client.id).delete_all
    OperationTemplateTask.where(operation_template_id: payroll_template.id).delete_all
    OperationTemplate.where(id: payroll_template.id).delete_all
    Client.where(id: client.id).delete_all
    User.where(id: admin.id).delete_all
  end

  def run_two_threads(proc_a, proc_b)
    gate = Queue.new
    threads = [ proc_a, proc_b ].map do |fn|
      Thread.new do
        gate.pop
        ActiveRecord::Base.connection_pool.with_connection { fn.call }
      end
    end
    2.times { gate << true }
    threads.map(&:value)
  end

  it "serializes concurrent retirement attempts into one recorded outcome" do
    verified_at = Time.current.change(usec: 0)
    results = run_two_threads(
      -> {
        PayrollChecklistRetirementService.new(
          client: Client.find(client.id),
          retired_by: admin,
          c03_verified_at: verified_at,
          c03_verified_by: "Dafne Admin",
          c03_verification_reference: "C03-RACE-1",
          idempotency_key: "same-key-1"
        ).call
      },
      -> {
        PayrollChecklistRetirementService.new(
          client: Client.find(client.id),
          retired_by: admin,
          c03_verified_at: verified_at,
          c03_verified_by: "Dafne Admin",
          c03_verification_reference: "C03-RACE-1",
          idempotency_key: "same-key-1"
        ).call
      }
    )

    expect(ClientPayrollChecklistRetirement.where(client_id: client.id).count).to eq(1)
    expect(AuditLog.where(auditable_type: "Client", auditable_id: client.id).count).to eq(1)
    expect(results.all?(&:success?)).to be(true)
    expect(results.map(&:http_status).sort).to eq([ :created, :ok ])
    expect(results.map { |r| r.retirement.id }.uniq.size).to eq(1)
  end

  it "prevents a concurrent cycle generation from leaving an active payroll cycle after retirement" do
    verified_at = Time.current.change(usec: 0)
    period_start = Date.current.beginning_of_month
    period_end = period_start + 13.days

    retire_result = nil
    gen_result = nil

    # Hold the Client row lock so both threads queue on Client.lock! simultaneously
    while_holding(-> { Client.lock.find(client.id) }) do
      t1 = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          retire_result = PayrollChecklistRetirementService.new(
            client: Client.find(client.id),
            retired_by: admin,
            c03_verified_at: verified_at,
            c03_verified_by: "Dafne Admin",
            c03_verification_reference: "C03-RACE-GEN"
          ).call
        end
      end

      t2 = Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          gen_result = GenerateOperationCycleService.new(
            client: Client.find(client.id),
            operation_template: OperationTemplate.find(payroll_template.id),
            assignment: ClientOperationAssignment.find(assignment.id),
            period_start: period_start,
            period_end: period_end,
            generation_mode: "manual",
            generated_by: admin
          ).call
        end
      end

      expect(wait_for_lock_waiters(2, timeout: 10)).to be(true)
      @threads = [ t1, t2 ]
    end

    @threads.each(&:join)

    # Whichever transaction won the Client lock first:
    # - Retirement won first -> gen_result rejected as retired, 0 cycles exist.
    # - Generation won first -> retirement refuses with open_payroll_steps_unaccounted (422).
    if retire_result.success?
      expect(gen_result.success?).to be(false)
      expect(gen_result.retired?).to be(true)
      expect(OperationCycle.where(client_id: client.id, status: "active").count).to eq(0)
    else
      expect(gen_result.success?).to be(true)
      expect(retire_result.code).to eq("open_payroll_steps_unaccounted")
      expect(ClientPayrollChecklistRetirement.exists?(client_id: client.id)).to be(false)
    end
  end
end
