# frozen_string_literal: true

class AddPayrollOnlyStaffClerkIdConstraintToUsers < ActiveRecord::Migration[8.1]
  def change
    add_check_constraint :users,
                         "(clerk_id NOT LIKE 'payroll_only_%') OR (role IS NOT NULL AND role IN ('admin', 'employee'))",
                         name: "check_users_payroll_only_clerk_id_staff_only"
  end
end
