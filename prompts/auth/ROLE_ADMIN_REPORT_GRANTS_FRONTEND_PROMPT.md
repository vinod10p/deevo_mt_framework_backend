# Prompt — Role Admin report grants (React)

Paste this whole file into a **chat whose workspace is the frontend repo** (the staff app).

This extends tenant Role Admin so admins can grant **report** access on custom roles. Without
it, menu items that open a report (list pages) stay hidden even when `screen.*` permissions are
ticked.

Do **not** implement this from `deevo_mt_framework_backend`. Do **not** change the RBAC
backend here. Do **not** implement this in the host backend.

Parent contract: [`ROLE_ADMIN_FRONTEND_PROMPT.md`](ROLE_ADMIN_FRONTEND_PROMPT.md). Keep its
rules (JWT tenant, gate on `api.auth.role.update`, templates read-only, grant by id).

---

## Why this exists (read before coding)

Menu items have a type, and each type has its own gate:

| Nav item type | Opens | Gate |
|---|---|---|
| `item_type=report` | A list / report page | `role_report.can_view` on that report |
| `item_type=screen` | A screen or settings page | a `screen.*` or `menu.*` permission |

**Add / Edit / View** buttons on a list report are separate: they open a `txn.screen` and need
**screen** grants (for example `screen.customer.create`, `screen.customer.view`,
`screen.customer.update`).

So a role that should use a list page with its buttons needs **both**:

1. **Reports tab** — `can_view` (and optional `can_export`) on the list report;
2. **Permissions grid** — `screen.{entity}.view|create|update|delete|export` (already built).

Ticking only the permission grid shows the screen-type items, not the report-type ones.

Do **not** hide or invent nav items in React. After grants change, refetch nav
(`GET {API_BASE}/nav/modules` and module items) and `/auth/me`.

---

## 0. Adapt before use

Same placeholders as the parent Role Admin prompt (`{API_BASE}`, HTTP client, Roles page).

**Backend first.** OpenAPI / live API must expose:

- `GET {API_BASE}/tenant/reports` → grantable report catalog (Role Admin only)
- `GET|POST {API_BASE}/tenant/roles/{role_id}/reports`
- `PATCH|DELETE {API_BASE}/tenant/roles/{role_id}/reports/{report_id}`

If `GET /tenant/reports` is missing, stop and say the sibling framework checkout is behind.
Do **not** use `GET {API_BASE}/reports` for this screen — that list is filtered by the
caller’s own `can_view`, so a thin admin sees **zero** rows.

---

## 1. Product rules (never violate)

1. Same Role Admin gate: show only when `/auth/me` → `permissions` includes
   `api.auth.role.update`.
2. **Custom roles only.** Templates (`is_system`) stay read-only — no report grant edits.
3. Grant by **`report_id`** from `GET /tenant/reports`, never by inventing a `report_key` string
   in the POST body (you may **display** `report_key` / `display_name`).
4. Do not send `tenant_id` in query or body.
5. Do not call system default-report APIs (`/auth/roles/.../default-reports`).
6. Do not wrap routes under a product prefix. Call `/tenant/...` and `/nav/...` directly.
7. After saving report grants on a role that the signed-in user holds, invalidate nav + me
   queries so the sidebar updates.

---

## 2. APIs

All require tenant JWT + `api.auth.role.update`.

### Catalog (new)

`GET {API_BASE}/tenant/reports` → **200** array of:

```ts
{
  id: string           // 26-char ULID — use this in POST
  report_key: string   // e.g. "customer_list"
  display_name: string
  description: string | null
  scope_type: "system" | "tenant"
}
```

Not filtered by the admin’s personal report access. Prefer sorting/grouping by `report_key`
prefix (`tenant_`, a product prefix, …) in the UI.

### Grants on a role

| Method | Path | Body / notes |
|---|---|---|
| GET | `/tenant/roles/{role_id}/reports` | Current grants |
| POST | `/tenant/roles/{role_id}/reports` | `{ "report_id", "can_view": true, "can_export": false }` → **201** |
| PATCH | `/tenant/roles/{role_id}/reports/{report_id}` | `{ "row_version", "can_view?", "can_export?", "is_active?" }` |
| DELETE | `/tenant/roles/{role_id}/reports/{report_id}` | **204** |

Grant row shape includes `report_id`, `can_view`, `can_export`, `row_version` (base64).
Join to the catalog by `report_id` → `report_key` / `display_name` for labels.

`can_export` requires `can_view` (backend enforces). Turning view off while export is on → error.

---

## 3. UI — Reports tab on a custom role

On **Settings → Roles**, when a **custom** role is selected, add a second tab (or section)
next to the permission grid:

**Permissions** | **Reports**

### Reports tab

- Load in parallel: `GET /tenant/reports` and `GET /tenant/roles/{role_id}/reports`.
- Table / checklist:
  - Columns: Report (`display_name` + muted `report_key`), **View**, **Export**
  - Checked View iff a live grant has `can_view`
  - Checked Export iff grant has `can_export` (disable Export when View is unchecked)
- Save = diff vs last fetch:
  - New view/export → `POST` with `{ report_id, can_view, can_export }`
  - Changed flags → `PATCH` with `row_version`
  - Cleared view → `DELETE` (or PATCH `can_view: false` if you prefer soft deactivate —
    prefer **DELETE** for a clean grant list)
- Templates: same list, all controls disabled; caption that platform templates are read-only.
- Optional: a filter chip per `report_key` prefix, so long catalogs stay easy to scan.

### Helper copy (one line under the tab)

“List menus need View on their report. Add/Edit buttons still use the Permissions tab
(`screen.*`).”

---

## 4. Verification checklist (local)

As tenant **admin** (`api.auth.role.update`), with one list report and its screen seeded (here
`customer_list` and screen `customer`):

1. Open a custom role (or create one).
2. Permissions tab: grant `screen.customer.view`, `create` and `update`.
3. Reports tab: enable **View** on `customer_list`. Save.
4. Assign the role to a member if not already.
5. Log in as that member → the module shows the Customers list item.
6. Open it → Add visible only if `screen.customer.create` is granted; opening a row needs
   `screen.customer.view` (the update API needs `screen.customer.update`).

Member with screen grants but no report grant → the list item is hidden.
Member with the report grant but without `screen.customer.create` → list visible, Add hidden / 403.

---

## 5. What not to build

- Changing nav seed / hard-coding sidebar entries in React.
- Granting reports via `GET /reports` (empty for thin admin).
- Editing platform `tenant_admin` / `tenant_member` report grants.
- Portal / account Role Admin.
- Auto-granting reports when a screen permission is ticked (keep the two tabs explicit).

---

## Suggested steps (one per user message)

1. **Confirm API** — `GET /tenant/reports` returns the report catalog for an admin JWT. Stop if 404.
2. **Reports tab shell** — load catalog + role grants; read-only table joined by `report_id`.
3. **Save diff** — POST / PATCH / DELETE; toasts for 403/409; refetch grants.
4. **Nav invalidation** — after save, invalidate nav + `/auth/me` queries.
5. **Manual verify** — the §4 checklist.
6. Stop.

## Security checklist

- Role Admin permission required.
- Templates not editable.
- Grant body uses `report_id` only (plus booleans / `row_version`).
- No `tenant_id` in client payloads.
- Sidebar still comes only from `/nav/*`.
