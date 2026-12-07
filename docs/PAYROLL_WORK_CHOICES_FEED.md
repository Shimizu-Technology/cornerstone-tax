# Payroll Work Choices feed (v1)

Cornerstone Tax stays the one place where clients, categories and tasks are added, renamed, archived and merged. Cornerstone Payroll reads this feed to offer the same choices on its clock, so nobody keeps a second list. Payroll never edits these records.

Like the [Work Hours feed](PAYROLL_WORK_HOURS_FEED.md), this feed is read-only and carries no pay data, contact details or return information.

## Who owns each list

| List | Edited in | Tax source | Payroll copy |
|---|---|---|---|
| Clients, including **Internal – Cornerstone** | Cornerstone Tax (Clients) | `clients` + `client_status_events` | Mirrored read-only |
| Categories | Cornerstone Tax (Time tracking settings) | `service_types` | Mirrored read-only |
| Tasks | Cornerstone Tax (Time tracking settings) | `service_tasks` | Mirrored read-only |

Payroll's own work categories (assigned per worker for wage and review grouping) are a separate list that Payroll owns.

## Request

```
GET /api/v1/payroll/work_choices
X-Work-Hours-Timestamp: <unix seconds>
X-Work-Hours-Signature: <hex HMAC-SHA256>
```

No query parameters. Authentication is identical to the Work Hours feed: the same `PAYROLL_WORK_HOURS_SECRET` and signature scheme, computed over this path (`/api/v1/payroll/work_choices`). The statuses are the same too: 400 (repeated query key), 401, 503 (secret not configured).

## Response

```json
{
  "schema_version": "1.0",
  "source": "cornerstone_tax",
  "generated_at": "2026-12-07T01:00:00Z",
  "catalog_revision": "9f2c…",
  "clients": [
    { "id": 1, "name": "Internal – Cornerstone", "client_type": "business", "system_kind": "internal",
      "status": "active", "status_effective_at": null, "merged_into_client_id": null, "current_client_id": 1 },
    { "id": 7, "name": "Old Intake Co", "client_type": "business", "system_kind": null,
      "status": "merged", "status_effective_at": "2026-12-01T03:00:00Z", "merged_into_client_id": 345, "current_client_id": 345 }
  ],
  "categories": [
    { "id": 3, "name": "Bookkeeping", "internal": false, "system_key": null, "color": "#2563eb", "is_active": true, "position": 1 }
  ],
  "tasks": [
    { "id": 9, "category_id": 3, "name": "Bank reconciliation", "is_active": true, "position": 1 }
  ],
  "client_events": [
    { "id": 12, "client_id": 7, "kind": "merged", "effective_at": "2026-12-01T03:00:00Z", "merged_into_client_id": 345 }
  ]
}
```

- **`catalog_revision`** is a SHA-256 of everything below it. It changes whenever any choice, status or history row changes, so Payroll can tell cheaply whether its copy is current.
- **`clients[].status`** is `active`, `archived` or `merged`. A merged client was archived as part of an approved merge (the intake review's "merge into existing client"). `merged_into_client_id` is the client it was merged into. `current_client_id` follows a chain of merges to the client now in use, and is `null` when that chain ends in an archived client.
- **Archived and deactivated choices stay in the feed** (clients with `status` other than `active`, categories and tasks with `is_active: false`). Payroll refuses them for new time and keeps showing them on old work.
- **`client_events`** is the full append-only archive, unarchive and merge history, oldest first. Clients archived before this history existed have one `archived` event dated at their archive time.
- Time already recorded keeps the client it was recorded under: a merge does not rewrite old Payroll attribution.
