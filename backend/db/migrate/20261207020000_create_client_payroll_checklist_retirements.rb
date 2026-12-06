# frozen_string_literal: true

class CreateClientPayrollChecklistRetirements < ActiveRecord::Migration[8.1]
  def change
    create_table :client_payroll_checklist_retirements do |t|
      t.references :client, null: false, foreign_key: true, index: { unique: true }
      t.references :retired_by, null: true, foreign_key: { to_table: :users }
      t.datetime :retired_at, null: false
      t.datetime :c03_verified_at, null: false
      t.string :c03_verified_by, null: false
      t.string :c03_verification_reference, null: false
      t.string :payroll_company_id
      t.string :payroll_run_board_url
      t.jsonb :open_cycles_disposition, null: false, default: []
      t.text :notes
      t.string :idempotency_key
      t.string :request_fingerprint

      t.timestamps
    end

    add_index :client_payroll_checklist_retirements, :retired_at
    add_check_constraint :client_payroll_checklist_retirements,
                         "length(btrim(c03_verified_by)) > 0",
                         name: "check_cpcr_c03_verified_by_present"
    add_check_constraint :client_payroll_checklist_retirements,
                         "length(btrim(c03_verification_reference)) > 0",
                         name: "check_cpcr_c03_verification_reference_present"
    add_check_constraint :client_payroll_checklist_retirements,
                         "(idempotency_key IS NULL) = (request_fingerprint IS NULL)",
                         name: "check_cpcr_idempotency_pair"
  end
end
