# Payroll Staff Time History export (v1)

Cornerstone Payroll keeps a reconciled copy of the staff time recorded here, so profitability and the move to the Payroll clock can be checked against what Tax actually recorded. This export is how that copy gets there. Payroll's side (what it does with each row, and how it reconciles them) is Payroll's `docs/STAFF_TIME_HISTORY_IMPORT.md`; this page is the Tax side of the same contract.

Tax stays authoritative for its time, clients, returns and operations tasks. The export is read-only: it changes no entry, captures no report export and protects no entries. Nothing in it becomes approved, billable or payable time in Payroll.

## Getting the file

Staff upload one JSON file on Payroll's **Tax time history** page. Produce it either way; both give the same bytes.

**Rake task** (run by whoever operates Tax):

```bash
cd backend
OUTPUT=/path/to/tax-staff-time-history.json bin/rails tax_payroll:export_staff_time_history
# optional: START_DATE=2026-01-01 END_DATE=2026-11-30
```

The task refuses to overwrite an existing file, writes it readable only by its owner (`0600`), and prints the export id and counts. The file holds staff emails and correction reasons, so treat it like any other staff record and delete it once Payroll has imported it.

**Endpoint** (service to service):

```
GET /api/v1/payroll/staff_time_history[?start_date=YYYY-MM-DD&end_date=YYYY-MM-DD]
X-Work-Hours-Timestamp: <unix seconds>
X-Work-Hours-Signature: <hex HMAC-SHA256>
```

Authentication is identical to the [Work Hours feed](PAYROLL_WORK_HOURS_FEED.md): the same `PAYROLL_WORK_HOURS_SECRET` and signature scheme, computed over this path. The response is always `Cache-Control: no-store`.

| Status | When |
|---|---|
| 200 | The export, as `application/json` |
| 400 | A repeated query key, a date that isn't `YYYY-MM-DD`, an end before the start, or a range that would need more than 10,000 chunks |
| 401 | Missing or wrong signature, a signature for another path or query, or a timestamp more than 5 minutes off |
| 503 | `PAYROLL_WORK_HOURS_SECRET` isn't set |

Nothing calls this endpoint yet; Payroll reads the uploaded file.

### Dates

`start_date` and `end_date` are work dates and both are optional. Without `start_date` the export starts at the earliest time entry; without `end_date` it runs through the later of today (Guam time) and the latest time entry. An empty range is still a valid export: one chunk with no rows.

## The file

`{ "manifest": {...}, "chunks": [ {...}, ... ] }`

### Manifest

| Field | Value |
|---|---|
| `schema_version` | `"1.0"` |
| `source` | `"cornerstone_tax"` |
| `export_id` | `tax-sth-<generated at, UTC, YYYYMMDDTHHMMSSZ>-<12 hex of a digest of the range and contents>`. Matches `[A-Za-z0-9._:-]{1,128}`. The same data exported in the same second gets the same id and identical bytes; anything else is a new export. |
| `generated_at` | UTC, ISO 8601 |
| `range` | `{ "start", "end" }`, the work dates covered |
| `chunk_count` | 1 to 10,000 |
| `chunk_checksums` | SHA-256 of each chunk, in order (see Checksums) |
| `expected` | `entries`, `allocations` (splits), `exports`, `practice_references`, `recorded_minutes`, and `by_approval_status` with `approved`, `pending`, `denied` and `none` always present |
| `users` | Every Tax user with time in the export, `{ id, role, email }`, ordered by id, with the role they have now |

`recorded_minutes` is the sum over entries of `round(hours × 60)`, the same rule Payroll counts with.

### Chunks

`{ export_id, index, entries, exports, practice_references }`. Entries fill chunks in id order, each entry with its practice references, and a chunk ends at 2,000 entries or 2,000 references. Saved exports fill the first chunks, 500 per chunk, adding chunks after the entry chunks if needed (Payroll applies a chunk's exports before its entries).

**Entry**: one `time_entries` row, sent as Tax holds it, whatever its state. That includes pending, denied and unreviewed entries, unassigned time, duration-only entries, locked entries, exported entries, entries still open on the clock, and time on **Internal – Cornerstone**.

| Field | Tax source |
|---|---|
| `id`, `work_version`, `user_id`, `work_date`, `hours`, `break_minutes`, `entry_method`, `status`, `approval_status`, `overtime_status`, `client_id`, `tax_return_id`, `period_type`, `period_start`, `locked_at`, `updated_at` | The column of the same name |
| `category_id`, `task_id` | `service_type_id`, `service_task_id` (the ids in the [Work Choices feed](PAYROLL_WORK_CHOICES_FEED.md)) |
| `clock_in_at`, `clock_out_at` | The clock punches. Only clock entries have them. |
| `start_time`, `end_time` | The entry's start and end as staff see them, `HH:MM` Guam time. Manual entries have these without punches; duration-only entries have neither. |
| `allocations` | The entry's work lines: `id`, `position`, `hours`, `client_id`, `category_id`, `task_id`, `period_type`, `period_start` |
| `correction` | Only when Tax recorded a correction reason for an edit: `{ reason, authorized_by, authorized_at }`, from the newest such edit. `authorized_by` is that person's email. Otherwise the key is absent. |

Tax records the reason it asks for when exported time is edited in the audit log (`"…; correction reason: …"`); that is where `correction` comes from. Locks by time period (`time_period_locks`) aren't on the entry, so `locked_at` is only the entry's own lock; Tax refuses edits in a locked period, so such time can't change without the period being unlocked first.

**Export**: each saved `report_exports` row whose dates overlap the range, active or stale: `public_id`, `export_type`, `checksum`, `state`, `readiness_status`, `protects_entries`, `start_date`, `end_date`, `generated_at`, `stale_at`, `stale_reason`, `entry_ids`, `summary`. A saved export can list entries outside the range (overtime looks at whole weeks), and Payroll lists those as not arrived; export the full history to avoid that.

**Practice reference**: `{ kind: "tax_return", id, entry_id, label, status }` for an entry's `tax_return_id` (label like `2025 individual return · Alpha Co`, status the return's filing status), and `{ kind: "operation_task", id, entry_id, client_id, label, status }` for an operations task whose `linked_time_entry_id` is the entry (label is the task title). `label` is absent when Tax has nothing to show.

## Checksums

Each chunk checksum is SHA-256 (lowercase hex) of the chunk as compact JSON with every object's keys sorted, recursively: `Payroll::CanonicalJson`, the same computation as Payroll's `Timekeeping::StaffTimeHistory.checksum` and Python's `json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False)`. `spec/services/payroll/canonical_json_spec.rb` pins Payroll's own golden vector and a second one computed in Python.

Payroll's page reads the file with the browser's `JSON.parse` and posts each chunk back with `JSON.stringify`, then hashes what it received. JavaScript writes `8.0` as `8`, so a whole number written as a float would hash differently on the two sides. The export therefore:

- writes whole numbers as integers (`"hours": 8`, a summary's `6.0` as `6`) and other numbers as plain decimals (`2.5`, `0.75`);
- refuses `NaN`, `Infinity`, numbers Ruby would write in exponent form, and integers above 2^53 − 1, rather than send something that can't be checked;
- writes text as UTF-8 without `\u` escapes, and `/` as itself;
- writes times as UTC ISO 8601 to the second and dates as `YYYY-MM-DD`.

## Rollback

Nothing reads from Tax through this export except a person running the task or a signed request, and it writes nothing. Removing the route, controller, rake task and the two services undoes it with no data to clean up.
