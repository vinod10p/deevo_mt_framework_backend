# Prompt — Business units (stores) in `deevo_crm`

Paste this whole file into a **chat whose workspace is `deevo_crm`**.

Nov 30, 2026 · written in `deevo_mt_framework_backend`

## Who does what

| Repo | Role |
|---|---|
| `deevo_mt_framework_backend` (package `mtf`) | Generic framework: auth, tenants, **business units**, RBAC, reports, audit |
| `deevo_crm` (this repo) | All CRM code: models, services, routes for accounts, contacts, opportunities, tasks, leads, notes, lookups |
| `deevo_api` | The API the React app calls. It mounts `mtf` **and** `deevo_crm` |

A tenant (one company) now has many **business units**: one **root** unit (`bu_type = 'root'`,
code `COMPANY`, the company itself) and one or more **stores** (`bu_type = 'store'`; every tenant
has `MAIN`). Staff type a store at login and can switch store; the session remembers it.

The CRM tables in the database already carry `business_unit_id`. This prompt makes the
`deevo_crm` code write and filter it.

**Rules for this chat**

- Change only `deevo_crm`. Do **not** edit `deevo_mt_framework_backend`, `deevo_api` or the
  React app. If something is missing in `mtf`, stop and report it (§9).
- Do **not** create or alter tables from Python, and do not run DDL. The database is done.
- The store always comes from the **session**, never from the request body or query string.

---

## 0. Adapt before use

| Placeholder | Meaning | Find it in `deevo_crm` |
|---|---|---|
| `{CRM_MODELS}` | SQLAlchemy models of `crm.*` tables | e.g. `deevo_crm/models/` |
| `{CRM_SERVICES}` | Services / repositories that read and write them | e.g. `deevo_crm/services/` |
| `{CRM_ROUTES}` | FastAPI routers that `deevo_api` mounts | e.g. `deevo_crm/api/` |
| `{MTF_DEP}` | How `mtf` is installed | `pyproject.toml` / `requirements*.txt` |

Start by listing these, with every model, service method and route that touches a `crm.*`
table. Work from that list.

---

## 1. Database — already migrated

Database **`deevo_app_dev3`** has the `crm` schema since Nov 30, 2026 (script
`sql/dev3_17_crm_schema.sql` in `deevo_mt_framework_backend`). `deevo_app_dev2` is untouched
and has **no** `business_unit_id`; the code from this prompt only works on dev3.

### 1.1 Which unit each table belongs to (decided)

| Table | Kind | `business_unit_id` is | Migrated rows |
|---|---|---|---|
| `crm.lookup` | **shared** | the **root** unit (company-wide values) | root |
| `crm.account` | **owned** | the store it was created in | `MAIN` |
| `crm.contact` | owned | **its account's** store | `MAIN` |
| `crm.opportunity` | owned | **its account's** store | `MAIN` |
| `crm.task` | owned | **its account's** store | `MAIN` |
| `crm.lead` | owned | the store it was created in | `MAIN` |
| `crm.note` | owned | **the store of the record it is on** (`entity_type` / `entity_id`) | parent's store |

Every CRM record except lookups lives in exactly one store. A store sees its own records only.

### 1.2 What changed in the tables (compare with your models)

On **all seven** tables:

- New column `business_unit_id varchar(26) NOT NULL`, right after `tenant_id`.
- `FK_<table>_business_unit`: `(business_unit_id, tenant_id)` → `tenant.business_unit (id, tenant_id)`.
  A row can't point at another tenant's unit.
- `CK_<table>_deleted`: when `is_deleted = 1`, both `deleted_at` and `deleted_by` must be set.
  `FK_<table>_deleted_by` → `auth.app_user`.

Same-store foreign keys (the database rejects a child in a different store from its parent):

| Constraint | Columns → target |
|---|---|
| `FK_account_parent_account` | `(parent_account_id, business_unit_id)` → `account (id, business_unit_id)` |
| `FK_contact_account` | `(account_id, business_unit_id)` → `account` |
| `FK_opportunity_account` | `(account_id, business_unit_id)` → `account` |
| `FK_task_account` | `(account_id, business_unit_id)` → `account` |
| `FK_task_opportunity` | `(opportunity_id, business_unit_id)` → `opportunity` |
| `FK_lead_converted_account` / `_contact` / `_opportunity` | `(converted_*_id, business_unit_id)` → that table |

Lookup references are same-**tenant**, any unit: `FK_account_group`, `FK_opportunity_group`,
`FK_lead_group`, `FK_lead_lead_source`, `FK_lead_industry` are `(lookup_id, tenant_id)` →
`lookup (id, tenant_id)`.

Renamed / changed constraints and indexes (only matters if code or tests name them):

| dev2 | dev3 |
|---|---|
| `UQ_lookup_tenant_category_value (tenant_id, category, value)` | `UQ_lookup_tenant_bu_category_value (tenant_id, business_unit_id, category, value) WHERE is_deleted = 0` |
| `FK_account_parent_account_id`, `FK_*_account_id`, `FK_task_opportunity_id`, `FK_*_group_id`, `FK_lead_lead_source_id`, `FK_lead_industry_id`, `FK_lead_converted_*_id` | names without `_id`, as in the table above |
| `IX_account_tenant`, `IX_contact_tenant`, `IX_lead_tenant` | `IX_<table>_tenant_bu (tenant_id, business_unit_id)`; also new on `opportunity` and `task` |
| `IX_lead_status (tenant_id, status)` | `(tenant_id, business_unit_id, status)` |
| `IX_note_entity (tenant_id, entity_type, entity_id)` | `(tenant_id, business_unit_id, entity_type, entity_id)` |

Column **order** changed for `group_id` (now after `type` / `name` / `status`) and
`lookup.description` (after `label`). Code that uses column names is unaffected; check for any
`SELECT *` or positional row access.

No column was removed or renamed. The `crm` tables have no `is_active` column except `lookup`.

---

## 2. What `mtf` gives you

Install `mtf` from `deevo_mt_framework_backend` branch **`main`** (the business unit work is
merged there), or the commit the user names. Use these; do not copy their logic.

| Need | Use |
|---|---|
| Current tenant | `Depends(mtf.shared.deps.get_tenant_id)` |
| Current store | `Depends(mtf.shared.deps.get_business_unit_id)` — read from the session row; `401 "Store context required"` when missing |
| Whole identity | `Depends(mtf.shared.deps.get_current_user)` → `CurrentUser` (`user_id`, `tenant_id`, `business_unit_id`) |
| Tenant's root unit id | `mtf.tenant.business_units.root_unit_id(db, tenant_id)` (cached per process) |
| A unit row (type, code, name) | `mtf.tenant.services.business_unit_service.BusinessUnitService(db).get_active(tenant_id, unit_id)` |
| Unit type constants | `mtf.tenant.models.business_unit.BU_TYPE_ROOT`, `BU_TYPE_STORE`; `BusinessUnit.is_root()` |
| Stores a staff member may use | `BusinessUnitService(db).allowed_units_for_staff(tenant_id, user_id)` → `.allows(unit)`; `list_open_to_staff(tenant_id, user_id)` for a list |
| Composite FK for SQLAlchemy models | `mtf.shared.model_columns.business_unit_fk("<table>")` (names it `FK_<table>_business_unit`) |
| Column helpers | `mtf.shared.model_columns.ulid`, `ulid_pk`, `TENANT_FK`, `APP_USER_FK`; `mark_deleted(by)` on rows that use `RecordStateMixin` / `StandardColumnsMixin` |
| Audit | `append_audit_log(...)` already records the actor's unit; pass nothing extra |

`mtf` has **no** generic "filter by unit" repository yet (planned `TenantBUMixin`, not built).
Do the filtering in `deevo_crm` with one small helper (§4.1), not by hand in every query.

---

## 3. Models

For every `crm.*` model in `{CRM_MODELS}`:

1. Add `business_unit_id: Mapped[str] = ulid()` after `tenant_id`.
2. Add `business_unit_fk("<table>")` to `__table_args__`.
3. Map the same-store FKs from §1.2 as composite `ForeignKeyConstraint`s **only if** the model
   currently maps the single-column FKs (keep relationships working). Use the dev3 names.
4. If a model uses `mtf`'s `StandardColumnsMixin`, note that it adds `is_active`, which the
   `crm` tables (except `lookup`) do not have. Don't add that column; use the CRM models' own
   columns or `mtf`'s smaller pieces. Report what you chose.
5. Remove duplicated column boilerplate across the seven models where a shared base / mixin
   inside `deevo_crm` makes them simpler. Keep the diff reviewable.

---

## 4. Reading — store scope

### 4.1 One helper for every query

Write one helper in `deevo_crm` (for example `crm_scope(stmt, model, scope)`) and use it in
**every** read of a `crm.*` table, including counts, look-ups by id, duplicate checks,
search, exports and dropdowns. `scope` holds `tenant_id`, `business_unit_id` and whether that
unit is the root.

| Table kind | Session at a **store** | Session at the **root** ("All stores", admins only) |
|---|---|---|
| owned (`account`, `contact`, `opportunity`, `task`, `lead`, `note`) | `tenant_id = @t AND business_unit_id = @bu` | `tenant_id = @t` (every store) |
| shared (`lookup`) | `tenant_id = @t AND business_unit_id IN (@bu, @root)` | `tenant_id = @t AND business_unit_id = @root` |

Keep the existing `is_deleted = 0` filters.

### 4.2 Look-ups by id

`GET /…/{id}` of a record in **another store** returns **`404`**, exactly like a record of
another tenant. Never `403` (it would confirm the id exists).

The same applies to every id taken from a request body: `account_id`, `opportunity_id`,
`parent_account_id`, `owner_id`, `group_id`, `lead_source_id`, `industry_id`, a note's
`entity_id`, conversion targets. Load them through the scope helper first; not found → `404`
(or the validation error the route already uses for a bad reference).

### 4.3 Lookups (dropdown values)

- A store sees root values. Store-level overrides are **not** in scope now: there are no
  store rows yet and no screen to create them. Still read with `IN (@bu, @root)` so they work
  later; if both exist for the same `(category, value)`, the store's row wins.
- Lookup lists are ordered by `display_order` as today.

### 4.4 "All stores" mode

When the session unit is the root (only tenant admins can switch there):

- Lists show records of every store. Add the store to list responses: `business_unit_id` plus
  `business_unit_code` and `business_unit_name` (join `tenant.business_unit`), so the screen
  can show a Store column. Add them in store mode too; the frontend hides the column when
  `multi_store` is false.
- **Owned records are read-only**: create, update, delete, convert and note-adding on owned
  tables return **`409`**, code `CRM_STORE_REQUIRED`, message
  `Switch to a store to change CRM records`. Check this once, in the same helper or a
  dependency, not in each route.

---

## 5. Writing

### 5.1 Which unit to write

| Action | `business_unit_id` |
|---|---|
| Create account, lead | the session's store |
| Create contact, opportunity, task | **the parent account's** unit (it is the session's store anyway, after §4.2) |
| Create note | the unit of the record in `entity_type` / `entity_id` (load it through the scope helper) |
| Convert lead | new account, contact and opportunity get **the lead's** unit |
| Create / edit lookup | the **root** (`root_unit_id(db, tenant_id)`). Who may edit lookups is unchanged (existing permission) |
| Update / delete anything | never change `business_unit_id` |

Never accept `business_unit_id` (or a store code) in request bodies. Remove it from request
schemas if present; keep it in response schemas.

### 5.2 Moving a record to another store

Not supported now. Don't add an endpoint. The same-store FKs would reject moving an account
without its contacts, opportunities, tasks and notes. If `deevo_crm` already has an
"assign / transfer" feature that changes ownership across stores, list it in the report.

### 5.3 Owners

`account.account_owner_id`, `opportunity.owner_id`, `task.owner_id`, `lead.owner_id` point at
`auth.tenant_user.id`. When an owner is set or changed, the owner must be a staff member of the
tenant **who can use the record's store**:
`BusinessUnitService(db).allowed_units_for_staff(tenant_id, owner_user_id).allows(unit)`
(map `tenant_user.id` → `user_id` first). Otherwise `422` with the route's usual validation
error for `owner_id`. Owner dropdowns (if `deevo_crm` serves them) list only those staff.

Existing records whose owner can't use the store are **not** changed; only new assignments
are checked.

### 5.4 Soft delete

`CK_<table>_deleted` now requires `deleted_at` **and** `deleted_by` when `is_deleted = 1`.
Every delete path must set both (the acting `user_id`). Cascading deletes (account →
contacts, opportunities, tasks, notes) stay inside the same store automatically.

### 5.5 Database errors

A wrong-store or wrong-tenant reference that slips past §4.2 hits a same-store FK (error 547).
Map it to the same `404` / `422` the route uses for a missing reference, not `500`.

---

## 6. Reports and lookup procedures (`rpt.usp_crm_*`) — done in the framework

The CRM report and lookup procedures are **already store-aware** (Nov 30, 2026, branch
`migration/crm` of `deevo_mt_framework_backend`):

- `mtf`'s report connection puts the session's `business_unit_id` into `SESSION_CONTEXT`
  (`mtf/rpt/execution/connection.py`).
- `sql/dev3_18_crm_report_store_scope.sql` changes the 12 procedures that read `crm.*`
  (`usp_crm_account_list`, `_contact_list`, `_lead_list`, `_lead_summary`, `_note_list`,
  `_opportunity_list`, `_task_list`, `usp_lookup_crm_account`, `_account_group`, `_industry`,
  `_lead_source`, `_opportunity_group`). They follow the same rules as §4.1: own store, or every
  store at the root; lookups own store + root, store row wins. Without a valid store they throw
  (`REPORT_EXECUTION_FAILED`), never return all stores. `usp_crm_deal_pipeline` and
  `usp_crm_lead_analysis` return fixed sample rows and are unchanged.
- Two helpers you may reuse in any new CRM procedure: `rpt.ufn_session_unit()` (tenant, unit,
  root, `all_stores`) and `rpt.ufn_crm_lookup(@Category)` (lookup values visible in the session).

What is left for `deevo_crm`:

1. Search `deevo_crm` for copies of these procedures (`usp_crm_`, `usp_lookup_crm_`). If it
   keeps its own copy, replace it with the framework version or delete it, so a redeploy does not
   undo the store filter. Report what you found.
2. If `deevo_crm` calls `mtf.rpt.execution.open_report_connection` itself, pass
   `business_unit_id=current_user.business_unit_id`.
3. Not done yet: a **Store column** in the CRM list reports. The report engine checks every
   procedure's output against `rpt.report_column`, so it needs new column rows as well as the
   procedure change. Don't add it from here; list it as an open item.

---

## 7. Tests

- Run against **`deevo_app_dev3`**. Staff logins must send `"business_unit_code": "MAIN"`
  (required for tenant staff).
- Tenant `lg` has three stores: `MAIN` (all migrated CRM data), `NYSTORE` and `NJ`. Use them for
  cross-store tests, or create a test tenant through `mtf` onboarding (it creates `COMPANY` +
  `MAIN`) and add a second store through `POST /tenant/business-units`. Don't insert units by
  hand.
- A staff member can log in only at stores in their list (`business_unit_ids` on
  `/tenant/users`); tenant admins reach every store and `COMPANY` (root).

Cover at least:

1. Create each record type at `MAIN` → row has `MAIN`'s id; contact / opportunity / task /
   note inherit it from the parent.
2. A user at `NYSTORE` lists accounts → none of `MAIN`'s; `GET` a `MAIN` account by id → `404`.
3. At `NYSTORE`, create a contact / opportunity / task on a `MAIN` account → `404` (or the
   route's reference error), never `500`.
4. Add a note to a `MAIN` record from `NYSTORE` → `404`.
5. Convert a lead → account, contact and opportunity are in the lead's store.
6. Lookups: created at the root; visible from every store.
7. Admin at `COMPANY` ("All stores"): lists show all stores with the store column; create /
   update / delete / convert → `409 CRM_STORE_REQUIRED`.
8. Owner from a store the owner can't use → `422`.
9. Soft delete sets `deleted_at` and `deleted_by`.
10. Request bodies containing `business_unit_id` cannot move a record (ignored or rejected).

---

## 8. Frontend notes (write them, don't change the React app)

The React app needs no store picker on CRM screens; the store comes from the session. Write
down for the user, in the report:

- the new response fields (`business_unit_id`, `business_unit_code`, `business_unit_name`);
- that the Store column should show only when `multi_store` is true (from `/auth/me`) or the
  session is at the root;
- that in "All stores" mode CRM edit buttons should be hidden or disabled, and what error
  (`409 CRM_STORE_REQUIRED`) the API returns otherwise;
- any route whose request or response shape changed.

---

## 9. Report back

1. The list from §0: models, services, routes that touch `crm.*`.
2. What changed per model / service / route, and the shared helper(s) added.
3. Anything `mtf` is missing for this work. Describe it; don't work around it inside
   `deevo_crm`.
4. Any copies of the `rpt.usp_crm_*` procedures in `deevo_crm` (§6) and what you did with them.
5. Existing ownership / transfer features that cross stores (§5.2).
6. Test results on dev3.
7. The frontend notes from §8.
8. Open questions (below) where the code forced a choice.

## 10. Open questions (ask the user; don't decide alone)

| # | Question | Default used by this prompt |
|---|---|---|
| Q1 | Should a store see other stores' accounts when searching (e.g. to avoid duplicate customers)? | No — strictly own store |
| Q2 | Move an account (with everything under it) to another store? | Not supported |
| Q3 | Can store managers add store-only lookup values? | No — root only |
| Q4 | Is "All stores" CRM mode read-only? | Yes |

## 11. Out of scope

Database changes, `deevo_mt_framework_backend`, `deevo_api` mounting (unchanged: same routers),
the React app, and the `email`, `flow` and `wf` schemas.
