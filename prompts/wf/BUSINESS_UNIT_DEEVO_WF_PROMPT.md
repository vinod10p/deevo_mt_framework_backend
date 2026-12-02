# Prompt — Business units (stores) in `deevo_wf`

Paste this whole file into a **chat whose workspace is `deevo_wf`**.

Dec 1, 2026 · written in `deevo_mt_framework_backend`

## Who does what

| Repo | Role |
|---|---|
| `deevo_mt_framework_backend` (package `mtf`) | Generic framework: auth, tenants, **business units**, RBAC, reports, audit |
| `deevo_wf` (this repo) | All workflow code: templates, step definitions, runs (instances), steps, comments, files, inbox |
| `deevo_api` | The API the React app calls. It mounts `mtf`, `deevo_crm` **and** `deevo_wf` |

A tenant (one company) now has many **business units**: one **root** unit (`bu_type = 'root'`,
code `COMPANY`, the company itself) and one or more **stores** (`bu_type = 'store'`; every tenant
has `MAIN`). Staff type a store at login and can switch store; the session remembers it.

The `wf` tables in the database already carry `business_unit_id`. This prompt makes the
`deevo_wf` code write and filter it.

**Rules for this chat**

- Change only `deevo_wf`. Do **not** edit `deevo_mt_framework_backend`, `deevo_crm`,
  `deevo_api` or the React app. If something is missing in `mtf`, stop and report it (§9).
- Do **not** create or alter tables from Python, and do not run DDL. The database is done.
- The store always comes from the **session**, never from the request body or query string.
- `deevo_wf` must not import `deevo_crm` (domains never import each other).

---

## 0. Adapt before use

| Placeholder | Meaning | In `deevo_wf` |
|---|---|---|
| `{WF_MODELS}` | SQLAlchemy models of `wf.*` tables | `deevo_wf/models/` (`base.py` holds the mixins) |
| `{WF_SERVICES}` | Services that read and write them | `deevo_wf/services/` (`template.py`, `instance.py`, `_validators.py`, `_helpers.py`) |
| `{WF_ROUTES}` | FastAPI routers that `deevo_api` mounts | `deevo_wf/api/` (`template.py`, `instance.py`, `inbox.py`) |
| `{MTF_DEP}` | How `mtf` is installed | `pyproject.toml` |

Start by listing every model, service method and route that touches a `wf.*` table. Work from
that list.

---

## 1. Database — already migrated

Database **`deevo_app_dev3`** has the `wf` schema (script `sql/dev3_19_wf_schema.sql` in
`deevo_mt_framework_backend`). `deevo_app_dev2` is untouched and has **no**
`business_unit_id`; the code from this prompt only works on dev3.

### 1.1 Which unit each table belongs to (decided Dec 1, 2026)

| Table | Kind | `business_unit_id` is | Migrated rows |
|---|---|---|---|
| `wf.wf_template` | **shared** | the **root** unit (company-wide templates) | root |
| `wf.wf_step_def` | shared | **its template's** unit | root |
| `wf.wf_instance` | **owned** | the store the run was started in | the store of its CRM record (`entity_type` / `entity_id`), else `MAIN` |
| `wf.wf_step_instance` | owned | **its instance's** store | instance's store |
| `wf.wf_instance_comment` | owned | **its instance's** store | instance's store |
| `wf.wf_instance_file` | owned | **its instance's** store | instance's store |

Templates are defined once for the company and used in every store. Each run lives in exactly
one store; a store sees its own runs only.

### 1.2 What changed in the tables (compare with your models)

On **all six** tables:

- New column `business_unit_id varchar(26) NOT NULL`, right after `tenant_id`.
- `FK_<table>_business_unit`: `(business_unit_id, tenant_id)` → `tenant.business_unit (id, tenant_id)`.

Same-unit foreign keys (the database rejects a child in a different unit from its parent):

| Constraint | Columns → target |
|---|---|
| `FK_wf_step_def_template` | `(template_id, business_unit_id)` → `wf_template (id, business_unit_id)` |
| `FK_wf_step_instance_instance` | `(instance_id, business_unit_id)` → `wf_instance (id, business_unit_id)` |
| `FK_wf_instance_comment_instance`, `FK_wf_instance_file_instance` | `(instance_id, business_unit_id)` → `wf_instance` |
| `FK_wf_instance_comment_step_instance`, `FK_wf_instance_file_step_instance` | `(step_instance_id, instance_id, business_unit_id)` → `wf_step_instance (id, instance_id, business_unit_id)` |

**New** same-tenant foreign keys (dev2 had none); a run in a store uses a root template:

| Constraint | Columns → target |
|---|---|
| `FK_wf_instance_template` | `(template_id, tenant_id)` → `wf_template (id, tenant_id)` |
| `FK_wf_step_instance_template` | `(template_id, tenant_id)` → `wf_template (id, tenant_id)` |
| `FK_wf_step_instance_step_def` | `(step_def_id, tenant_id)` → `wf_step_def (id, tenant_id)` |

Renamed / changed constraints and indexes (only matters if code or tests name them):

| dev2 | dev3 |
|---|---|
| `UQ_wf_template_tenant_id (tenant_id, id)` | `UQ_wf_template_id_tenant (id, tenant_id)` and `UQ_wf_template_id_bu (id, business_unit_id)` |
| `UQ_wf_instance_tenant_id (tenant_id, id)` | `UQ_wf_instance_id_bu (id, business_unit_id)` |
| `UQ_wf_step_instance_tenant_instance_id (tenant_id, instance_id, id)` | `UQ_wf_step_instance_id_instance_bu (id, instance_id, business_unit_id)` |
| — | `UQ_wf_step_def_id_tenant (id, tenant_id)` |
| `FK_wf_step_def_tenant_template`, `FK_*_tenant_instance` | `FK_wf_step_def_template`, `FK_*_instance` (table above) |
| `IX_wf_template_tenant_id (tenant_id, is_deleted)` | `IX_wf_template_tenant_bu (tenant_id, business_unit_id) WHERE is_deleted = 0` |
| `IX_wf_instance_tenant_*` | same names, `business_unit_id` after `tenant_id` |
| `IX_wf_step_instance_assignee (tenant_id, performer_role, …)` | `(tenant_id, business_unit_id, performer_role, assignee_id, status)` |

Unchanged: column types and order, all checks and defaults, `UQ_wf_template_tenant_name`
(template names stay unique per **tenant**), `UQ_wf_step_def_template_order`,
`UQ_wf_step_instance_order`, nullable `created_by` / `updated_by` on `wf_template` and
`wf_step_def`. No column was removed or renamed.

The `deevo_wf/sql/*.sql` DDL files describe dev2. Replace their contents with a pointer to
`dev3_19_wf_schema.sql`, or update them to match it; report which.

Permissions (`menu.wf_*.view`) and menu items (`WF.*`) are already in dev3. Don't re-run
`nav_seed_wf_screens.sql`.

---

## 2. What `mtf` gives you

Install `mtf` from `deevo_mt_framework_backend` branch **`main`**, or the commit the user names.
Use these; do not copy their logic.

| Need | Use |
|---|---|
| Current tenant | `Depends(mtf.shared.deps.get_tenant_id)` |
| Current store | `Depends(mtf.shared.deps.get_business_unit_id)` — read from the session row; `401 "Store context required"` when missing |
| Whole identity | `Depends(mtf.shared.deps.get_current_user)` → `CurrentUser` (`user_id`, `tenant_id`, `business_unit_id`) |
| Tenant's root unit id | `mtf.tenant.business_units.root_unit_id(db, tenant_id)` (cached per process) |
| A unit row (type, code, name) | `mtf.tenant.services.business_unit_service.BusinessUnitService(db).get_active(tenant_id, unit_id)` |
| Unit type constants | `mtf.tenant.models.business_unit.BU_TYPE_ROOT`, `BU_TYPE_STORE`; `BusinessUnit.is_root()` |
| Stores a staff member may use | `BusinessUnitService(db).allowed_units_for_staff(tenant_id, user_id)` → `.allows(unit)` |
| Composite FK for SQLAlchemy models | `mtf.shared.model_columns.business_unit_fk("<table>")` (names it `FK_<table>_business_unit`; string target, so it works on `deevo_wf`'s own `Base` like the existing `ForeignKey("tenant.tenant.id")`) |
| Audit | `append_audit_log(...)` already records the actor's unit; pass nothing extra |

`mtf` has **no** generic "filter by unit" repository yet. Do the filtering in `deevo_wf` with
one small helper (§4.1), not by hand in every query.

---

## 3. Models

For every model in `{WF_MODELS}`:

1. Add `business_unit_id: Mapped[str]` (`String(26)`, not null) after `tenant_id`. The cleanest
   place is the mixins in `base.py` that already declare `tenant_id`.
2. Add `business_unit_fk("<table>")` to each model's `__table_args__` (keep `{"schema": "wf"}`).
3. Map the renamed composite FKs from §1.2 **only if** the models map the old ones today
   (keep relationships working). Use the dev3 names.
4. Don't add columns that the tables don't have.

---

## 4. Reading — store scope

### 4.1 One helper for every query

Write one helper (for example `wf_scope(stmt, model, scope)`) and use it in **every** read of a
`wf.*` table: lists, counts, look-ups by id, the inbox, `_validators.py`, `_next_step_order`,
`_step_order_taken`, duplicate-name checks. `scope` holds `tenant_id`, `business_unit_id`, the
root id and whether the session is at the root.

| Table kind | Session at a **store** | Session at the **root** ("All stores", admins only) |
|---|---|---|
| owned (`wf_instance`, `wf_step_instance`, `wf_instance_comment`, `wf_instance_file`) | `tenant_id = @t AND business_unit_id = @bu` | `tenant_id = @t` (every store) |
| shared (`wf_template`, `wf_step_def`) | `tenant_id = @t AND business_unit_id IN (@bu, @root)` | `tenant_id = @t AND business_unit_id = @root` |

Keep the existing `is_deleted = 0` filters. There are no store-level templates now; reading
with `IN (@bu, @root)` keeps them working if they are added later.

The template-name uniqueness check stays **per tenant** (`UQ_wf_template_tenant_name`), not per
store.

### 4.2 Look-ups by id

`GET /…/{id}` of a run (or its step, comment, file) in **another store** returns **`404`**,
exactly like another tenant's. Never `403`.

The same applies to every id taken from a request body or path: `template_id`, `instance_id`,
`step_instance_id`, `step_def_id`. Load them through the scope helper first.

### 4.3 Inbox

`GET` inbox / "my steps" lists active steps assigned to the user **in the session's store**
only. At the root, it lists them across stores, with the store fields from §4.4.

### 4.4 "All stores" mode

When the session unit is the root (only tenant admins can switch there):

- Run lists and the inbox show every store. Add the store to run and step list responses:
  `business_unit_id`, `business_unit_code`, `business_unit_name` (join `tenant.business_unit`
  with a read-only mapping or a plain SQL select). Add them in store mode too; the frontend hides
  the column when `multi_store` is false.
- **Runs are read-only**: start, update, delete, step actions, ad-hoc steps, comments and files
  on owned tables return **`409`**, code `WF_STORE_REQUIRED`, message
  `Switch to a store to change workflow runs`. Check this once (helper or dependency), not in
  each route.
- Templates and step definitions can be edited here (they are root data).

---

## 5. Writing

### 5.1 Which unit to write

| Action | `business_unit_id` |
|---|---|
| Create / edit template, add / edit step definition | the **root** (`root_unit_id(db, tenant_id)`), from any session. Who may edit templates is unchanged (existing permission) |
| Start a run (instance) | the session's store |
| Its step instances (from step defs or ad hoc) | **the run's** unit |
| Comment, file | **the run's** unit |
| Update / delete anything | never change `business_unit_id` |

Never accept `business_unit_id` (or a store code) in request bodies. Remove it from request
schemas if present; keep it in response schemas.

### 5.2 Runs linked to a CRM record (`entity_type` / `entity_id`)

A run linked to a CRM record should be in that record's store. Migrated runs are. `deevo_wf`
does not check the link today and must not import `deevo_crm`. Keep it unchecked: the run is
created in the session's store, and the user can only reach CRM records of that store through
`deevo_crm`. List it as open question Q1.

### 5.3 Assignees

`wf_step_instance.assignee_id` is polymorphic: `employee` → `auth.app_user.id`,
`customer` / `vendor` → a `crm.account.id`. When an **employee** is assigned or reassigned, the
user must be able to use the run's store:
`BusinessUnitService(db).allowed_units_for_staff(tenant_id, assignee_id).allows(unit)`.
Otherwise `422` with the route's usual validation error. Employee pickers (if `deevo_wf` serves
them) list only those staff. Customer / vendor assignees are not checked (no `deevo_crm`
import; Q2). Existing assignments are not changed.

### 5.4 Files

`storage_path` stays `/tenants/{tenant_id}/wf/{instance_id}/…`. No change.

### 5.5 Database errors

A wrong-store or wrong-tenant reference that slips past §4.2 hits a same-unit FK (error 547).
Map it to the same `404` / `422` the route uses for a missing reference, not `500`.

---

## 6. Reports

No `rpt` procedure reads `wf.*` today. If `deevo_wf` keeps any SQL procedure or view of its
own over `wf.*`, list it; it needs the same store filter (`rpt.ufn_session_unit()` in dev3 gives
tenant, unit, root, `all_stores`).

---

## 7. Tests

- Run against **`deevo_app_dev3`**. Staff logins must send `"business_unit_code": "MAIN"`.
- Tenant `lg` has `MAIN` (all migrated runs), `NYSTORE` and `NJ`, and 5 templates at `COMPANY`.
  Or create a test tenant through `mtf` onboarding (`COMPANY` + `MAIN`) and add a store through
  `POST /tenant/business-units`. Don't insert units by hand.
- Test tenants named `wf-*` exist only in dev2; tests that relied on them must create their
  own tenant on dev3.

Cover at least:

1. Create a template from a `MAIN` session → stored at the root; visible from `NYSTORE`.
2. Start a run at `MAIN` → run, its steps, comments and files have `MAIN`'s id.
3. At `NYSTORE`, list runs → none of `MAIN`'s; `GET` a `MAIN` run → `404`; comment / file /
   step action on it → `404`.
4. Inbox at `NYSTORE` shows no `MAIN` steps; at `COMPANY` it shows all stores with the store
   fields.
5. Admin at `COMPANY`: start run / step action / comment → `409 WF_STORE_REQUIRED`; template
   edit works.
6. Assign an employee who can't use the run's store → `422`.
7. Request bodies containing `business_unit_id` cannot move a record (ignored or rejected).

---

## 8. Frontend notes (write them, don't change the React app)

- New response fields (`business_unit_id`, `business_unit_code`, `business_unit_name`) on run
  and inbox lists.
- Store column only when `multi_store` is true (from `/auth/me`) or the session is at the root.
- In "All stores" mode, hide or disable run actions; the API returns `409 WF_STORE_REQUIRED`.
- Templates screens are unchanged: the same templates in every store.
- Any route whose request or response shape changed.

---

## 9. Report back

1. The list from §0.
2. What changed per model / service / route, and the helper(s) added.
3. Anything `mtf` is missing for this work. Describe it; don't work around it.
4. What you did with `deevo_wf/sql/*.sql` (§1.2) and any `wf` procedures (§6).
5. Test results on dev3.
6. The frontend notes from §8.
7. Open questions (below) where the code forced a choice.

## 10. Open questions (ask the user; don't decide alone)

| # | Question | Default used by this prompt |
|---|---|---|
| Q1 | Must a run linked to a CRM record be started in that record's store (checked)? | Not checked; session's store |
| Q2 | Check that customer / vendor assignees (`crm.account`) are in the run's store? | Not checked |
| Q3 | Can store managers create store-only templates? | No: templates at the root |
| Q4 | Who may edit templates: anyone with today's permission, or only root-role users (tenant admins)? | Unchanged permission |
| Q5 | Is "All stores" mode read-only for runs? | Yes |

## 11. Out of scope

Database changes, `deevo_mt_framework_backend`, `deevo_crm`, `deevo_api` mounting (unchanged:
same routers), the React app, and the `email` and `flow` schemas.
