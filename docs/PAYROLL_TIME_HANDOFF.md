# Payroll time handoff for moved workers (p2.12, cornerstone-payroll#854)

When a staff member's live time moves to Cornerstone Payroll, Tax stops taking new time for them from
that date and points them (and admins) at the Payroll replacement screens. Everything recorded before
that date stays in Tax exactly as it was.

Dark by default: with `PAYROLL_TIME_HANDOFF_ENABLED` unset or not `true`, no Tax route, screen, export or
report changes, and the admin endpoints answer 404.

## Switch on

1. Set `PAYROLL_APP_URL` to the Payroll origin (https, no path; same validation as Notice Response).
2. Set `PAYROLL_TIME_HANDOFF_ENABLED=true` on the Tax backend and redeploy. (The migration
   `create_user_timekeeping_handoffs` is additive and can ship before the switch.)
3. In Users, give each moved person a "Moves to Payroll on" date (Guam date). Nothing changes for anyone
   without a date.

## What changes for a moved worker (from their date on)

- `POST /api/v1/time_entries/clock_in` and `POST /api/v1/time_entries` with a `work_date` on or after the
  date answer `409` with `code: "timekeeping_moved_to_payroll"`, `moved_on` and `payroll_clock_url`.
- `PATCH /api/v1/time_entries/:id` that moves an entry onto, or edits an entry on, a moved day answers the
  same `409`. Corrections to earlier entries still work (period locks still apply).
- Clock-out and breaks always still work, so an open shift is never stranded.
- Nothing is hidden or deleted: time entries, work lines, tax-return and operation-task links and saved
  exports are untouched, and historical reads, `Payroll::TimeSummaryBuilder`, Staff Time History, PDFs and
  CSVs return them as before.
- `Payroll::TimeSummaryBuilder` and the admin hours report screen add a `timekeeping_handoff` coverage
  note (moved workers, `covered_until`) only when a moved date falls in the range. Totals are unchanged;
  saved report exports and PDFs do not carry it.

## Endpoints

- `GET /api/v1/timekeeping_handoff_status` (staff, `no-store`): own status and Payroll routes; admins also
  get `moved_workers`, `any_moved_workers`, `all_active_staff_moved`. Disabled shape when the flag is off.
- `GET|POST /api/v1/admin/timekeeping_handoffs`, `PUT|DELETE /api/v1/admin/timekeeping_handoffs/:user_id`
  (admin; 404 when off). Each change writes an `AuditLog` row.

Payroll links (`/clock`, `/clock/work`, `/clock/summary`, `/schedule`; admins also `/timekeeping-review`,
`/timekeeping-work-details`, `/timekeeping-hours-report`, `/timekeeping-schedule`, `/timekeeping-team`) are
built from the validated `PAYROLL_APP_URL` origin only.

## Roll back

- Per person: Users, "Clear" (or `DELETE /api/v1/admin/timekeeping_handoffs/:user_id`). Their time
  entries are not touched.
- Everything: unset `PAYROLL_TIME_HANDOFF_ENABLED` (or set it to `false`) and redeploy. Tax time screens
  and endpoints behave as before. The table can stay; `rails db:rollback` drops only
  `user_timekeeping_handoffs`.
