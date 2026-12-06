# frozen_string_literal: true

class AddPayrollSharedStaffIdentityToUsers < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :payroll_clerk_id, :string
    add_column :users, :payroll_issuer, :string
    add_column :users, :payroll_user_id, :bigint
    add_column :users, :shared_staff_login_migrated_at, :datetime

    add_index :users, :payroll_clerk_id,
              unique: true,
              where: "payroll_clerk_id IS NOT NULL",
              name: "index_users_on_payroll_clerk_id_unique"
    add_index :users, :payroll_user_id,
              unique: true,
              where: "payroll_user_id IS NOT NULL",
              name: "index_users_on_payroll_user_id_unique"

    add_check_constraint :users,
                         "(payroll_clerk_id IS NULL AND payroll_issuer IS NULL AND payroll_user_id IS NULL AND shared_staff_login_migrated_at IS NULL) OR (role IS NOT NULL AND role IN ('admin', 'employee'))",
                         name: "check_users_payroll_identity_staff_only"
    add_check_constraint :users,
                         "(payroll_clerk_id IS NULL) = (payroll_issuer IS NULL)",
                         name: "check_users_payroll_identity_pair"
  end
end
