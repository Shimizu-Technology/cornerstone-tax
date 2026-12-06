# frozen_string_literal: true

class AddPayrollOnlyStaffClerkIdConstraintToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :payroll_grant_id, :bigint
    add_column :users, :unlinked_payroll_grant_ids, :bigint, array: true, default: [], null: false
    add_column :users, :last_unlinked_payroll_user_id, :bigint

    add_index :users, :payroll_grant_id,
              unique: true,
              where: "payroll_grant_id IS NOT NULL",
              name: "index_users_on_payroll_grant_id_unique"

    add_check_constraint :users,
                         "(clerk_id NOT LIKE 'payroll_only_%') OR (role IS NOT NULL AND role IN ('admin', 'employee'))",
                         name: "check_users_payroll_only_clerk_id_staff_only"
    add_check_constraint :users,
                         "(payroll_grant_id IS NULL) OR (role IS NOT NULL AND role IN ('admin', 'employee'))",
                         name: "check_users_payroll_grant_id_staff_only"
    add_check_constraint :users,
                         "payroll_grant_id IS NULL OR payroll_grant_id > 0",
                         name: "check_users_payroll_grant_id_positive"
  end
end
