# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_08_010000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "audit_logs", force: :cascade do |t|
    t.string "action", null: false
    t.bigint "auditable_id", null: false
    t.string "auditable_type", null: false
    t.json "changes_made"
    t.datetime "created_at", null: false
    t.string "metadata"
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.index ["action"], name: "index_audit_logs_on_action"
    t.index ["auditable_type", "auditable_id"], name: "index_audit_logs_on_auditable_type_and_auditable_id"
    t.index ["created_at"], name: "index_audit_logs_on_created_at"
    t.index ["user_id"], name: "index_audit_logs_on_user_id"
  end

  create_table "client_contacts", force: :cascade do |t|
    t.bigint "client_id", null: false
    t.datetime "created_at", null: false
    t.string "email"
    t.string "first_name", null: false
    t.boolean "is_primary", default: false, null: false
    t.string "last_name", null: false
    t.string "phone"
    t.string "role"
    t.datetime "updated_at", null: false
    t.index ["client_id", "is_primary"], name: "index_client_contacts_primary_unique", unique: true, where: "is_primary"
    t.index ["client_id"], name: "index_client_contacts_on_client_id"
  end

  create_table "client_operation_assignments", force: :cascade do |t|
    t.string "assignment_status", default: "active", null: false
    t.boolean "auto_generate", default: true, null: false
    t.date "cadence_anchor"
    t.integer "cadence_interval"
    t.string "cadence_type", default: "monthly", null: false
    t.bigint "client_id", null: false
    t.datetime "created_at", null: false
    t.bigint "created_by_id"
    t.date "ends_on"
    t.integer "excluded_template_task_ids", default: [], null: false, array: true
    t.bigint "operation_template_id", null: false
    t.date "starts_on"
    t.datetime "updated_at", null: false
    t.index ["assignment_status", "auto_generate", "starts_on", "ends_on"], name: "index_client_operation_assignments_auto_window"
    t.index ["assignment_status"], name: "index_client_operation_assignments_on_assignment_status"
    t.index ["client_id", "operation_template_id"], name: "index_client_operation_assignments_unique", unique: true
    t.index ["client_id"], name: "index_client_operation_assignments_on_client_id"
    t.index ["created_by_id"], name: "index_client_operation_assignments_on_created_by_id"
    t.index ["operation_template_id"], name: "index_client_operation_assignments_on_operation_template_id"
  end

  create_table "client_payroll_checklist_retirements", force: :cascade do |t|
    t.bigint "client_id", null: false
    t.bigint "retired_by_id"
    t.datetime "retired_at", null: false
    t.datetime "c03_verified_at", null: false
    t.string "c03_verified_by", null: false
    t.string "c03_verification_reference", null: false
    t.string "payroll_company_id"
    t.string "payroll_run_board_url"
    t.jsonb "open_cycles_disposition", default: [], null: false
    t.text "notes"
    t.string "idempotency_key"
    t.string "request_fingerprint"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["client_id"], name: "index_client_payroll_checklist_retirements_on_client_id", unique: true
    t.index ["retired_at"], name: "index_client_payroll_checklist_retirements_on_retired_at"
    t.index ["retired_by_id"], name: "index_client_payroll_checklist_retirements_on_retired_by_id"
    t.check_constraint "(idempotency_key IS NULL) = (request_fingerprint IS NULL)", name: "check_cpcr_idempotency_pair"
    t.check_constraint "length(btrim(c03_verification_reference::text)) > 0", name: "check_cpcr_c03_verification_reference_present"
    t.check_constraint "length(btrim(c03_verified_by::text)) > 0", name: "check_cpcr_c03_verified_by_present"
  end

  create_table "client_service_types", force: :cascade do |t|
    t.bigint "client_id", null: false
    t.datetime "created_at", null: false
    t.bigint "service_type_id", null: false
    t.datetime "updated_at", null: false
    t.index ["client_id", "service_type_id"], name: "index_client_service_types_on_client_id_and_service_type_id", unique: true
    t.index ["client_id"], name: "index_client_service_types_on_client_id"
    t.index ["service_type_id"], name: "index_client_service_types_on_service_type_id"
  end

  create_table "client_status_events", force: :cascade do |t|
    t.bigint "client_id", null: false
    t.string "kind", null: false
    t.datetime "effective_at", null: false
    t.bigint "merged_into_client_id"
    t.bigint "actor_user_id"
    t.datetime "created_at", null: false
    t.index ["actor_user_id"], name: "index_client_status_events_on_actor_user_id"
    t.index ["client_id", "effective_at", "id"], name: "idx_client_status_events_client_history"
    t.index ["merged_into_client_id"], name: "index_client_status_events_on_merged_into_client_id"
    t.check_constraint "(kind::text = 'merged'::text) = (merged_into_client_id IS NOT NULL) AND merged_into_client_id IS DISTINCT FROM client_id", name: "client_status_events_merge_target_check"
    t.check_constraint "kind::text = ANY (ARRAY['archived'::character varying, 'unarchived'::character varying, 'merged'::character varying]::text[])", name: "client_status_events_kind_check"
  end

  create_table "clients", force: :cascade do |t|
    t.datetime "archived_at"
    t.string "bank_account_number_encrypted"
    t.string "bank_account_type"
    t.string "bank_routing_number_encrypted"
    t.string "business_name"
    t.text "changes_from_prior_year"
    t.string "client_type", default: "individual"
    t.text "comments"
    t.datetime "created_at", null: false
    t.date "date_of_birth"
    t.boolean "denied_eic_actc", default: false
    t.integer "denied_eic_actc_year"
    t.string "email"
    t.string "filing_status"
    t.string "first_name", null: false
    t.boolean "has_crypto_transactions", default: false
    t.boolean "has_prior_year_return", default: false
    t.boolean "has_tax_returns", default: true, null: false
    t.boolean "is_new_client", default: true
    t.string "last_name", null: false
    t.text "mailing_address"
    t.string "notification_preference", default: "email", null: false
    t.text "other_income"
    t.string "phone"
    t.date "spouse_dob"
    t.string "spouse_name"
    t.string "system_kind"
    t.datetime "updated_at", null: false
    t.boolean "wants_direct_deposit", default: false
    t.index ["archived_at"], name: "index_clients_on_archived_at"
    t.index ["client_type"], name: "index_clients_on_client_type"
    t.index ["email"], name: "index_clients_on_email"
    t.index ["has_tax_returns"], name: "index_clients_on_has_tax_returns"
    t.index ["last_name", "first_name"], name: "index_clients_on_last_name_and_first_name"
    t.index ["system_kind"], name: "index_clients_on_system_kind", unique: true, where: "(system_kind IS NOT NULL)"
    t.check_constraint "system_kind IS NULL OR system_kind::text = 'internal'::text", name: "check_clients_system_kind"
  end

  create_table "daily_tasks", force: :cascade do |t|
    t.bigint "assigned_to_id"
    t.bigint "client_id"
    t.text "comments"
    t.datetime "completed_at"
    t.bigint "completed_by_id"
    t.datetime "created_at", null: false
    t.bigint "created_by_id"
    t.date "due_date"
    t.string "form_service"
    t.integer "position", default: 0, null: false
    t.string "priority", default: "normal", null: false
    t.bigint "reviewed_by_id"
    t.bigint "service_type_id"
    t.string "status", default: "not_started", null: false
    t.datetime "status_changed_at"
    t.bigint "status_changed_by_id"
    t.date "task_date", null: false
    t.bigint "tax_return_id"
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.index ["assigned_to_id"], name: "index_daily_tasks_on_assigned_to_id"
    t.index ["client_id"], name: "index_daily_tasks_on_client_id"
    t.index ["due_date"], name: "index_daily_tasks_pending_by_due_date", where: "((status)::text <> 'done'::text)"
    t.index ["service_type_id"], name: "index_daily_tasks_on_service_type_id"
    t.index ["status"], name: "index_daily_tasks_on_status"
    t.index ["task_date", "position"], name: "index_daily_tasks_on_task_date_and_position"
    t.index ["task_date", "status"], name: "index_daily_tasks_on_task_date_and_status"
    t.index ["tax_return_id"], name: "index_daily_tasks_on_tax_return_id"
  end

  create_table "dependents", force: :cascade do |t|
    t.boolean "can_be_claimed_by_other"
    t.bigint "client_id", null: false
    t.datetime "created_at", null: false
    t.date "date_of_birth"
    t.boolean "is_disabled"
    t.boolean "is_student"
    t.integer "months_lived_with_client"
    t.string "name"
    t.string "relationship"
    t.datetime "updated_at", null: false
    t.index ["client_id"], name: "index_dependents_on_client_id"
  end

  create_table "documents", force: :cascade do |t|
    t.string "content_type"
    t.datetime "created_at", null: false
    t.string "document_type"
    t.integer "file_size"
    t.string "filename", null: false
    t.string "s3_key", null: false
    t.bigint "tax_return_id", null: false
    t.datetime "updated_at", null: false
    t.string "upload_source"
    t.bigint "uploaded_by_id"
    t.index ["tax_return_id"], name: "index_documents_on_tax_return_id"
    t.index ["upload_source"], name: "index_documents_on_upload_source"
    t.index ["uploaded_by_id"], name: "index_documents_on_uploaded_by_id"
  end

  create_table "income_sources", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.text "notes"
    t.string "payer_name"
    t.string "source_type"
    t.bigint "tax_return_id", null: false
    t.datetime "updated_at", null: false
    t.index ["tax_return_id"], name: "index_income_sources_on_tax_return_id"
  end

  create_table "intake_submissions", force: :cascade do |t|
    t.bigint "client_id", null: false
    t.datetime "created_at", null: false
    t.bigint "matched_client_id"
    t.jsonb "payload", default: {}, null: false
    t.datetime "reviewed_at"
    t.bigint "reviewed_by_id"
    t.string "source", default: "public_intake", null: false
    t.string "status", default: "received", null: false
    t.datetime "submitted_at", null: false
    t.bigint "tax_return_id", null: false
    t.datetime "updated_at", null: false
    t.index ["client_id"], name: "index_intake_submissions_on_client_id"
    t.index ["matched_client_id"], name: "index_intake_submissions_on_matched_client_id"
    t.index ["reviewed_by_id"], name: "index_intake_submissions_on_reviewed_by_id"
    t.index ["source"], name: "index_intake_submissions_on_source"
    t.index ["status"], name: "index_intake_submissions_on_status"
    t.index ["submitted_at"], name: "index_intake_submissions_on_submitted_at"
    t.index ["tax_return_id"], name: "index_intake_submissions_on_tax_return_id"
  end

  create_table "notifications", force: :cascade do |t|
    t.bigint "client_id", null: false
    t.text "content"
    t.datetime "created_at", null: false
    t.text "error_message"
    t.string "notification_type"
    t.string "recipient"
    t.datetime "sent_at"
    t.string "status", default: "pending"
    t.bigint "tax_return_id"
    t.string "template"
    t.datetime "updated_at", null: false
    t.index ["client_id"], name: "index_notifications_on_client_id"
    t.index ["status"], name: "index_notifications_on_status"
    t.index ["tax_return_id"], name: "index_notifications_on_tax_return_id"
  end

  create_table "operation_cycles", force: :cascade do |t|
    t.bigint "client_id", null: false
    t.bigint "client_operation_assignment_id"
    t.datetime "created_at", null: false
    t.string "cycle_label", null: false
    t.datetime "generated_at"
    t.bigint "generated_by_id"
    t.string "generation_mode", default: "manual", null: false
    t.bigint "operation_template_id", null: false
    t.date "pay_date"
    t.date "period_end", null: false
    t.date "period_start", null: false
    t.string "status", default: "active", null: false
    t.datetime "updated_at", null: false
    t.index ["client_id", "operation_template_id", "period_start", "period_end"], name: "index_operation_cycles_unique_period", unique: true
    t.index ["client_id", "period_start", "created_at"], name: "index_operation_cycles_client_recent", order: { period_start: :desc, created_at: :desc }
    t.index ["client_id", "status"], name: "index_operation_cycles_on_client_id_and_status"
    t.index ["client_id"], name: "index_operation_cycles_on_client_id"
    t.index ["client_operation_assignment_id"], name: "index_operation_cycles_on_client_operation_assignment_id"
    t.index ["generated_by_id"], name: "index_operation_cycles_on_generated_by_id"
    t.index ["operation_template_id"], name: "index_operation_cycles_on_operation_template_id"
    t.index ["pay_date"], name: "index_operation_cycles_on_pay_date"
    t.index ["status"], name: "index_operation_cycles_on_status"
  end

  create_table "operation_tasks", force: :cascade do |t|
    t.bigint "assigned_to_id"
    t.bigint "client_id", null: false
    t.datetime "completed_at"
    t.bigint "completed_by_id"
    t.datetime "created_at", null: false
    t.text "description"
    t.datetime "due_at"
    t.text "evidence_note"
    t.boolean "evidence_required", default: false, null: false
    t.bigint "linked_time_entry_id"
    t.text "notes"
    t.bigint "operation_cycle_id", null: false
    t.bigint "operation_template_task_id", null: false
    t.integer "position", default: 0, null: false
    t.string "proof_url"
    t.datetime "started_at"
    t.string "status", default: "not_started", null: false
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.index ["assigned_to_id", "status"], name: "index_operation_tasks_on_assigned_to_id_and_status"
    t.index ["assigned_to_id"], name: "index_operation_tasks_on_assigned_to_id"
    t.index ["client_id", "status"], name: "index_operation_tasks_on_client_id_and_status"
    t.index ["client_id"], name: "index_operation_tasks_on_client_id"
    t.index ["completed_by_id"], name: "index_operation_tasks_on_completed_by_id"
    t.index ["due_at"], name: "index_operation_tasks_on_due_at"
    t.index ["linked_time_entry_id"], name: "index_operation_tasks_on_linked_time_entry_id"
    t.index ["linked_time_entry_id"], name: "index_operation_tasks_on_linked_time_entry_unique", unique: true, where: "(linked_time_entry_id IS NOT NULL)"
    t.index ["operation_cycle_id", "position"], name: "index_operation_tasks_order"
    t.index ["operation_cycle_id"], name: "index_operation_tasks_on_operation_cycle_id"
    t.index ["operation_template_task_id"], name: "index_operation_tasks_on_operation_template_task_id"
    t.index ["status", "due_at"], name: "index_operation_tasks_active_status_due", where: "((status)::text <> 'done'::text)"
    t.index ["status"], name: "index_operation_tasks_on_status"
  end

  create_table "operation_template_tasks", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "default_assignee_id"
    t.integer "dependency_template_task_ids", default: [], null: false, array: true
    t.text "description"
    t.string "due_offset_from"
    t.string "due_offset_unit"
    t.integer "due_offset_value"
    t.boolean "evidence_required", default: false, null: false
    t.boolean "is_active", default: true, null: false
    t.bigint "operation_template_id", null: false
    t.integer "position", default: 0, null: false
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.index ["default_assignee_id"], name: "index_operation_template_tasks_on_default_assignee_id"
    t.index ["is_active"], name: "index_operation_template_tasks_on_is_active"
    t.index ["operation_template_id", "position"], name: "index_operation_template_tasks_order"
    t.index ["operation_template_id", "title"], name: "index_operation_template_tasks_unique_title", unique: true
    t.index ["operation_template_id"], name: "index_operation_template_tasks_on_operation_template_id"
  end

  create_table "operation_templates", force: :cascade do |t|
    t.boolean "auto_generate", default: true, null: false
    t.string "category", default: "general", null: false
    t.datetime "created_at", null: false
    t.bigint "created_by_id"
    t.text "description"
    t.boolean "is_active", default: true, null: false
    t.string "name", null: false
    t.date "recurrence_anchor"
    t.integer "recurrence_interval"
    t.string "recurrence_type", default: "monthly", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_id"], name: "index_operation_templates_on_created_by_id"
    t.index ["is_active"], name: "index_operation_templates_on_is_active"
    t.index ["name"], name: "index_operation_templates_on_name", unique: true
    t.index ["recurrence_type"], name: "index_operation_templates_on_recurrence_type"
  end

  create_table "report_exports", force: :cascade do |t|
    t.string "checksum", null: false
    t.datetime "created_at", null: false
    t.integer "download_count", default: 1, null: false
    t.jsonb "employee_ids", default: [], null: false
    t.date "end_date", null: false
    t.jsonb "entry_ids", default: [], null: false
    t.jsonb "entry_snapshot", default: [], null: false
    t.string "export_type", null: false
    t.jsonb "filters", default: {}, null: false
    t.datetime "generated_at", null: false
    t.bigint "generated_by_id"
    t.jsonb "issues", default: {}, null: false
    t.datetime "last_downloaded_at", null: false
    t.boolean "protects_entries", default: false, null: false
    t.string "public_id", null: false
    t.string "readiness_status", null: false
    t.jsonb "report_context", default: {}, null: false
    t.datetime "stale_at"
    t.text "stale_reason"
    t.date "start_date", null: false
    t.string "state", default: "active", null: false
    t.jsonb "summary", default: {}, null: false
    t.datetime "updated_at", null: false
    t.index ["checksum"], name: "index_report_exports_on_checksum"
    t.index ["employee_ids"], name: "index_report_exports_on_employee_ids", using: :gin
    t.index ["entry_ids"], name: "index_report_exports_on_entry_ids", using: :gin
    t.index ["export_type", "start_date", "end_date"], name: "idx_on_export_type_start_date_end_date_1234e92c05"
    t.index ["generated_by_id"], name: "index_report_exports_on_generated_by_id"
    t.index ["protects_entries", "state"], name: "index_report_exports_on_protects_entries_and_state"
    t.index ["public_id"], name: "index_report_exports_on_public_id", unique: true
  end

  create_table "schedule_time_presets", force: :cascade do |t|
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.time "end_time", null: false
    t.string "label", null: false
    t.integer "position", default: 0, null: false
    t.time "start_time", null: false
    t.datetime "updated_at", null: false
    t.index ["active"], name: "index_schedule_time_presets_on_active"
    t.index ["position"], name: "index_schedule_time_presets_on_position"
  end

  create_table "schedules", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "created_by_id"
    t.time "end_time", null: false
    t.text "notes"
    t.time "start_time", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.date "work_date", null: false
    t.index ["created_by_id"], name: "index_schedules_on_created_by_id"
    t.index ["user_id", "work_date"], name: "index_schedules_on_user_id_and_work_date"
    t.index ["user_id"], name: "index_schedules_on_user_id"
    t.index ["work_date"], name: "index_schedules_on_work_date"
  end

  create_table "service_tasks", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.text "description"
    t.boolean "is_active", default: true, null: false
    t.string "name", null: false
    t.integer "position", default: 0, null: false
    t.bigint "service_type_id", null: false
    t.datetime "updated_at", null: false
    t.index ["is_active"], name: "index_service_tasks_on_is_active"
    t.index ["service_type_id", "name"], name: "index_service_tasks_on_type_and_name_unique", unique: true
    t.index ["service_type_id", "position"], name: "index_service_tasks_on_service_type_id_and_position"
    t.index ["service_type_id"], name: "index_service_tasks_on_service_type_id"
  end

  create_table "service_types", force: :cascade do |t|
    t.string "color"
    t.datetime "created_at", null: false
    t.text "description"
    t.boolean "internal", default: false, null: false
    t.boolean "is_active", default: true, null: false
    t.string "name", null: false
    t.integer "position", default: 0, null: false
    t.string "system_key"
    t.datetime "updated_at", null: false
    t.index ["internal"], name: "index_service_types_on_internal"
    t.index ["is_active"], name: "index_service_types_on_is_active"
    t.index ["name"], name: "index_service_types_on_name_unique", unique: true
    t.index ["position"], name: "index_service_types_on_position"
    t.index ["system_key"], name: "index_service_types_on_system_key", unique: true, where: "(system_key IS NOT NULL)"
  end

  create_table "settings", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "description"
    t.string "key"
    t.datetime "updated_at", null: false
    t.text "value"
    t.index ["key"], name: "index_settings_on_key"
  end

  create_table "tax_returns", force: :cascade do |t|
    t.integer "amount_paid_cents", default: 0, null: false
    t.bigint "assigned_to_id"
    t.integer "base_fee_cents", default: 0, null: false
    t.bigint "client_id", null: false
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.integer "discount_amount_cents", default: 0, null: false
    t.text "discount_reason"
    t.boolean "documents_enabled", default: true, null: false
    t.string "drt_confirmation"
    t.date "due_on"
    t.jsonb "fee_line_items", default: [], null: false
    t.datetime "filed_at"
    t.string "filing_status", default: "not_filed", null: false
    t.string "form_type", default: "general", null: false
    t.string "irs_confirmation"
    t.string "jurisdiction", default: "both", null: false
    t.text "notes"
    t.datetime "paid_at"
    t.text "payment_notes"
    t.string "payment_status", default: "unpaid", null: false
    t.boolean "portal_visible", default: false, null: false
    t.string "priority", default: "normal", null: false
    t.datetime "received_at"
    t.string "return_type", default: "individual", null: false
    t.bigint "reviewed_by_id"
    t.datetime "signature_requested_at"
    t.string "signature_status", default: "not_needed", null: false
    t.datetime "signed_at"
    t.string "source", default: "admin_created", null: false
    t.integer "tax_outcome_amount_cents", default: 0, null: false
    t.text "tax_outcome_notes"
    t.string "tax_outcome_status", default: "unknown", null: false
    t.integer "tax_year", null: false
    t.datetime "updated_at", null: false
    t.bigint "workflow_stage_id"
    t.index ["assigned_to_id"], name: "index_tax_returns_on_assigned_to_id"
    t.index ["client_id", "tax_year", "return_type", "form_type"], name: "index_tax_returns_unique_work_item", unique: true
    t.index ["client_id"], name: "index_tax_returns_on_client_id"
    t.index ["due_on"], name: "index_tax_returns_on_due_on"
    t.index ["filing_status"], name: "index_tax_returns_on_filing_status"
    t.index ["payment_status"], name: "index_tax_returns_on_payment_status"
    t.index ["portal_visible"], name: "index_tax_returns_on_portal_visible"
    t.index ["priority"], name: "index_tax_returns_on_priority"
    t.index ["return_type"], name: "index_tax_returns_on_return_type"
    t.index ["reviewed_by_id"], name: "index_tax_returns_on_reviewed_by_id"
    t.index ["tax_outcome_status"], name: "index_tax_returns_on_tax_outcome_status"
    t.index ["workflow_stage_id"], name: "index_tax_returns_on_workflow_stage_id"
  end

  create_table "time_categories", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.text "description"
    t.boolean "is_active", default: true
    t.string "name", null: false
    t.datetime "updated_at", null: false
  end

  create_table "time_entries", force: :cascade do |t|
    t.boolean "admin_override", default: false, null: false
    t.text "approval_note"
    t.string "approval_status"
    t.datetime "approved_at"
    t.bigint "approved_by_id"
    t.string "attendance_status"
    t.integer "break_minutes"
    t.bigint "client_id"
    t.datetime "clock_in_at"
    t.datetime "clock_out_at"
    t.datetime "created_at", null: false
    t.text "description"
    t.time "end_time"
    t.string "entry_method", default: "manual", null: false
    t.decimal "hours", precision: 4, scale: 2, null: false
    t.datetime "locked_at"
    t.datetime "overtime_approved_at"
    t.bigint "overtime_approved_by_id"
    t.text "overtime_note"
    t.string "overtime_status"
    t.date "period_start"
    t.string "period_type"
    t.bigint "schedule_id"
    t.bigint "service_task_id"
    t.bigint "service_type_id"
    t.time "start_time"
    t.string "status", default: "completed", null: false
    t.bigint "tax_return_id"
    t.bigint "time_category_id"
    t.boolean "unscheduled_clock_in", default: false, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.date "work_date", null: false
    t.integer "work_version", default: 0, null: false
    t.index ["approval_status"], name: "index_time_entries_on_approval_status"
    t.index ["approved_by_id"], name: "index_time_entries_on_approved_by_id"
    t.index ["client_id"], name: "index_time_entries_on_client_id"
    t.index ["entry_method"], name: "index_time_entries_on_entry_method"
    t.index ["overtime_approved_by_id"], name: "index_time_entries_on_overtime_approved_by_id"
    t.index ["overtime_status"], name: "index_time_entries_on_overtime_status"
    t.index ["period_start", "period_type"], name: "index_time_entries_on_work_period"
    t.index ["schedule_id"], name: "index_time_entries_on_schedule_id"
    t.index ["service_task_id"], name: "index_time_entries_on_service_task_id"
    t.index ["service_type_id"], name: "index_time_entries_on_service_type_id"
    t.index ["status"], name: "index_time_entries_on_status"
    t.index ["tax_return_id"], name: "index_time_entries_on_tax_return_id"
    t.index ["time_category_id"], name: "index_time_entries_on_time_category_id"
    t.index ["user_id"], name: "index_time_entries_on_user_id"
    t.index ["user_id"], name: "index_time_entries_one_active_per_user", unique: true, where: "((status)::text = ANY (ARRAY[('clocked_in'::character varying)::text, ('on_break'::character varying)::text]))"
    t.index ["work_date"], name: "index_time_entries_on_work_date"
    t.check_constraint "(period_type IS NULL) = (period_start IS NULL)", name: "check_time_entries_period_pair"
    t.check_constraint "period_start IS NULL OR EXTRACT(day FROM period_start) = 1::numeric AND (period_type::text = 'month'::text OR period_type::text = 'quarter'::text AND (EXTRACT(month FROM period_start) = ANY (ARRAY[1::numeric, 4::numeric, 7::numeric, 10::numeric])) OR period_type::text = 'year'::text AND EXTRACT(month FROM period_start) = 1::numeric)", name: "check_time_entries_period_alignment"
    t.check_constraint "period_type IS NULL OR (period_type::text = ANY (ARRAY['month'::character varying, 'quarter'::character varying, 'year'::character varying]::text[]))", name: "check_time_entries_period_type"
  end

  create_table "time_entry_allocations", force: :cascade do |t|
    t.bigint "client_id"
    t.datetime "created_at", null: false
    t.text "description"
    t.decimal "hours", precision: 5, scale: 2, null: false
    t.date "period_start"
    t.string "period_type"
    t.integer "position", default: 0, null: false
    t.bigint "service_task_id"
    t.bigint "service_type_id"
    t.bigint "time_entry_id", null: false
    t.datetime "updated_at", null: false
    t.index ["client_id"], name: "index_time_entry_allocations_on_client_id"
    t.index ["service_task_id"], name: "index_time_entry_allocations_on_service_task_id"
    t.index ["service_type_id"], name: "index_time_entry_allocations_on_service_type_id"
    t.index ["time_entry_id", "position"], name: "index_time_entry_allocations_on_time_entry_id_and_position"
    t.index ["time_entry_id"], name: "index_time_entry_allocations_on_time_entry_id"
    t.check_constraint "(period_type IS NULL) = (period_start IS NULL)", name: "check_time_entry_allocations_period_pair"
    t.check_constraint "hours > 0::numeric AND hours <= 24::numeric", name: "check_time_entry_allocations_hours"
    t.check_constraint "period_start IS NULL OR EXTRACT(day FROM period_start) = 1::numeric AND (period_type::text = 'month'::text OR period_type::text = 'quarter'::text AND (EXTRACT(month FROM period_start) = ANY (ARRAY[1::numeric, 4::numeric, 7::numeric, 10::numeric])) OR period_type::text = 'year'::text AND EXTRACT(month FROM period_start) = 1::numeric)", name: "check_time_entry_allocations_period_alignment"
    t.check_constraint "period_type IS NULL OR (period_type::text = ANY (ARRAY['month'::character varying::text, 'quarter'::character varying::text, 'year'::character varying::text]))", name: "check_time_entry_allocations_period_type"
  end

  create_table "time_entry_breaks", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "duration_minutes"
    t.datetime "end_time"
    t.datetime "start_time", null: false
    t.bigint "time_entry_id", null: false
    t.datetime "updated_at", null: false
    t.index ["time_entry_id"], name: "index_time_entry_breaks_on_time_entry_id"
    t.index ["time_entry_id"], name: "index_time_entry_breaks_one_active_per_entry", unique: true, where: "(end_time IS NULL)"
  end

  create_table "time_period_locks", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.date "end_date", null: false
    t.datetime "locked_at", null: false
    t.bigint "locked_by_id", null: false
    t.text "reason"
    t.date "start_date", null: false
    t.datetime "updated_at", null: false
    t.index ["locked_by_id"], name: "index_time_period_locks_on_locked_by_id"
    t.index ["start_date", "end_date"], name: "index_time_period_locks_on_start_date_and_end_date", unique: true
  end

  create_table "transmittals", force: :cascade do |t|
    t.bigint "client_id", null: false
    t.datetime "created_at", null: false
    t.bigint "created_by_id", null: false
    t.date "date"
    t.jsonb "items", default: []
    t.text "notes"
    t.string "status", default: "draft"
    t.bigint "tax_return_id"
    t.string "transmittal_number"
    t.datetime "updated_at", null: false
    t.index ["client_id"], name: "index_transmittals_on_client_id"
    t.index ["created_by_id"], name: "index_transmittals_on_created_by_id"
    t.index ["tax_return_id"], name: "index_transmittals_on_tax_return_id"
  end

  create_table "user_timekeeping_handoffs", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.date "moved_on", null: false
    t.bigint "moved_by_user_id"
    t.text "note"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["moved_by_user_id"], name: "index_user_timekeeping_handoffs_on_moved_by_user_id"
    t.index ["moved_on"], name: "index_user_timekeeping_handoffs_on_moved_on"
    t.index ["user_id"], name: "index_user_timekeeping_handoffs_on_user_id", unique: true
    t.check_constraint "length(note) <= 2000", name: "check_user_timekeeping_handoffs_note_length"
  end

  create_table "users", force: :cascade do |t|
    t.string "clerk_id", null: false
    t.bigint "client_id"
    t.datetime "created_at", null: false
    t.string "email", null: false
    t.string "employment_status", default: "active", null: false
    t.string "first_name"
    t.boolean "flexible_hours", default: false, null: false
    t.string "last_name"
    t.bigint "last_unlinked_payroll_user_id"
    t.string "payroll_clerk_id"
    t.bigint "payroll_grant_id"
    t.string "payroll_issuer"
    t.bigint "payroll_user_id"
    t.string "phone"
    t.string "role", default: "client"
    t.datetime "shared_staff_login_migrated_at"
    t.datetime "terminated_at"
    t.bigint "terminated_by_id"
    t.date "termination_effective_on"
    t.text "termination_reason"
    t.bigint "unlinked_payroll_grant_ids", default: [], null: false, array: true
    t.datetime "updated_at", null: false
    t.index ["clerk_id"], name: "index_users_on_clerk_id", unique: true
    t.index ["client_id"], name: "index_users_on_client_id_unique", unique: true, where: "(client_id IS NOT NULL)"
    t.index ["email"], name: "index_users_on_email"
    t.index ["employment_status"], name: "index_users_on_employment_status"
    t.index ["payroll_clerk_id"], name: "index_users_on_payroll_clerk_id_unique", unique: true, where: "(payroll_clerk_id IS NOT NULL)"
    t.index ["payroll_grant_id"], name: "index_users_on_payroll_grant_id_unique", unique: true, where: "(payroll_grant_id IS NOT NULL)"
    t.index ["payroll_user_id"], name: "index_users_on_payroll_user_id_unique", unique: true, where: "(payroll_user_id IS NOT NULL)"
    t.index ["role"], name: "index_users_on_role"
    t.index ["terminated_by_id"], name: "index_users_on_terminated_by_id"
    t.check_constraint "(payroll_clerk_id IS NULL) = (payroll_issuer IS NULL)", name: "check_users_payroll_identity_pair"
    t.check_constraint "clerk_id::text !~~ 'payroll_only_%'::text OR role IS NOT NULL AND (role::text = ANY (ARRAY['admin'::character varying, 'employee'::character varying]::text[]))", name: "check_users_payroll_only_clerk_id_staff_only"
    t.check_constraint "employment_status::text = ANY (ARRAY['active'::character varying, 'terminated'::character varying]::text[])", name: "check_valid_employment_status"
    t.check_constraint "payroll_clerk_id IS NULL AND payroll_issuer IS NULL AND payroll_user_id IS NULL AND shared_staff_login_migrated_at IS NULL OR role IS NOT NULL AND (role::text = ANY (ARRAY['admin'::character varying, 'employee'::character varying]::text[]))", name: "check_users_payroll_identity_staff_only"
    t.check_constraint "payroll_grant_id IS NULL OR payroll_grant_id > 0", name: "check_users_payroll_grant_id_positive"
    t.check_constraint "payroll_grant_id IS NULL OR role IS NOT NULL AND (role::text = ANY (ARRAY['admin'::character varying, 'employee'::character varying]::text[]))", name: "check_users_payroll_grant_id_staff_only"
    t.check_constraint "role::text = ANY (ARRAY['admin'::character varying::text, 'employee'::character varying::text, 'client'::character varying::text])", name: "check_valid_role"
  end

  create_table "workflow_events", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.text "description"
    t.string "event_type"
    t.string "new_value"
    t.string "old_value"
    t.bigint "tax_return_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.index ["tax_return_id"], name: "index_workflow_events_on_tax_return_id"
    t.index ["user_id"], name: "index_workflow_events_on_user_id"
  end

  create_table "workflow_stages", force: :cascade do |t|
    t.string "color"
    t.datetime "created_at", null: false
    t.text "description"
    t.boolean "is_active", default: true
    t.string "name", null: false
    t.boolean "notify_client", default: false
    t.integer "position", null: false
    t.string "slug", null: false
    t.datetime "updated_at", null: false
    t.index ["position"], name: "index_workflow_stages_on_position"
    t.index ["slug"], name: "index_workflow_stages_on_slug", unique: true
  end

  add_foreign_key "audit_logs", "users"
  add_foreign_key "client_contacts", "clients"
  add_foreign_key "client_operation_assignments", "clients"
  add_foreign_key "client_operation_assignments", "operation_templates"
  add_foreign_key "client_operation_assignments", "users", column: "created_by_id"
  add_foreign_key "client_payroll_checklist_retirements", "clients"
  add_foreign_key "client_payroll_checklist_retirements", "users", column: "retired_by_id"
  add_foreign_key "client_service_types", "clients"
  add_foreign_key "client_service_types", "service_types"
  add_foreign_key "client_status_events", "clients", column: "merged_into_client_id", on_delete: :restrict
  add_foreign_key "client_status_events", "clients", on_delete: :restrict
  add_foreign_key "client_status_events", "users", column: "actor_user_id", on_delete: :nullify
  add_foreign_key "daily_tasks", "clients"
  add_foreign_key "daily_tasks", "service_types"
  add_foreign_key "daily_tasks", "tax_returns"
  add_foreign_key "daily_tasks", "users", column: "assigned_to_id"
  add_foreign_key "daily_tasks", "users", column: "completed_by_id"
  add_foreign_key "daily_tasks", "users", column: "created_by_id"
  add_foreign_key "daily_tasks", "users", column: "reviewed_by_id"
  add_foreign_key "daily_tasks", "users", column: "status_changed_by_id"
  add_foreign_key "dependents", "clients"
  add_foreign_key "documents", "tax_returns"
  add_foreign_key "documents", "users", column: "uploaded_by_id"
  add_foreign_key "income_sources", "tax_returns"
  add_foreign_key "intake_submissions", "clients"
  add_foreign_key "intake_submissions", "clients", column: "matched_client_id"
  add_foreign_key "intake_submissions", "tax_returns"
  add_foreign_key "intake_submissions", "users", column: "reviewed_by_id"
  add_foreign_key "notifications", "clients"
  add_foreign_key "notifications", "tax_returns"
  add_foreign_key "operation_cycles", "client_operation_assignments"
  add_foreign_key "operation_cycles", "clients"
  add_foreign_key "operation_cycles", "operation_templates"
  add_foreign_key "operation_cycles", "users", column: "generated_by_id"
  add_foreign_key "operation_tasks", "clients"
  add_foreign_key "operation_tasks", "operation_cycles"
  add_foreign_key "operation_tasks", "operation_template_tasks"
  add_foreign_key "operation_tasks", "time_entries", column: "linked_time_entry_id"
  add_foreign_key "operation_tasks", "users", column: "assigned_to_id"
  add_foreign_key "operation_tasks", "users", column: "completed_by_id"
  add_foreign_key "operation_template_tasks", "operation_templates"
  add_foreign_key "operation_template_tasks", "users", column: "default_assignee_id"
  add_foreign_key "operation_templates", "users", column: "created_by_id"
  add_foreign_key "report_exports", "users", column: "generated_by_id"
  add_foreign_key "schedules", "users"
  add_foreign_key "schedules", "users", column: "created_by_id"
  add_foreign_key "service_tasks", "service_types"
  add_foreign_key "tax_returns", "clients"
  add_foreign_key "tax_returns", "users", column: "assigned_to_id"
  add_foreign_key "tax_returns", "users", column: "reviewed_by_id"
  add_foreign_key "tax_returns", "workflow_stages"
  add_foreign_key "time_entries", "clients"
  add_foreign_key "time_entries", "schedules"
  add_foreign_key "time_entries", "service_tasks"
  add_foreign_key "time_entries", "service_types"
  add_foreign_key "time_entries", "tax_returns"
  add_foreign_key "time_entries", "time_categories"
  add_foreign_key "time_entries", "users"
  add_foreign_key "time_entries", "users", column: "approved_by_id"
  add_foreign_key "time_entries", "users", column: "overtime_approved_by_id"
  add_foreign_key "time_entry_allocations", "clients"
  add_foreign_key "time_entry_allocations", "service_tasks"
  add_foreign_key "time_entry_allocations", "service_types"
  add_foreign_key "time_entry_allocations", "time_entries", on_delete: :cascade
  add_foreign_key "time_entry_breaks", "time_entries"
  add_foreign_key "time_period_locks", "users", column: "locked_by_id"
  add_foreign_key "transmittals", "clients"
  add_foreign_key "transmittals", "tax_returns"
  add_foreign_key "transmittals", "users", column: "created_by_id"
  add_foreign_key "user_timekeeping_handoffs", "users", column: "moved_by_user_id", on_delete: :nullify
  add_foreign_key "user_timekeeping_handoffs", "users", on_delete: :restrict
  add_foreign_key "users", "clients"
  add_foreign_key "users", "users", column: "terminated_by_id"
  add_foreign_key "workflow_events", "tax_returns"
  add_foreign_key "workflow_events", "users"
end
