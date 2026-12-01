# Project Context — deevo_mt_framework_backend

Lightweight orientation for humans and AI assistants.
**Coding rules live in [CONVENTIONS.md](CONVENTIONS.md)** — do not duplicate them here.
Update this file when the **current step** or **scope** changes.

---

## Project

| Item | Value |
|------|-------|
| **Project** | `deevo_mt_framework_backend` |
| **Package** | `mtf` (Deevo Multi-Tenant Framework) |
| **Stack** | FastAPI, SQLAlchemy 2.0, Pydantic v2, SQL Server, pyodbc, uv |
| **Python** | >= 3.11 |
| **Runs on** | `http://localhost:8000` |
| **Conventions** | [CONVENTIONS.md](CONVENTIONS.md) — authoritative |

---

## Database (DDL)

| Item | Decision |
|------|----------|
| **Tables** | Already exist on SQL Server — created and managed in **SSMS** |
| **Canonical DDL** | [database_schema_v1.sql](../sql/database_schema_v1.sql) — SSMS export for `deevo_app_dev2` (v1) |
| **ORM role** | SQLAlchemy models must **match** live DDL (not the other way around) |
| **Alembic** | **Not used** in this repo for v1 — schema changes are scripts you run in SSMS |
| **Runtime user** | `deevo_app` via `.env`: read/write on the framework schemas, `EXECUTE` on schema `rpt` only ([../sql/dev3_15_app_login_grants.sql](../sql/dev3_15_app_login_grants.sql)), append-only on `audit.audit_log`, no DDL |
| **DDL user** | `deevo_ddl` only when you execute change scripts in SSMS (never in the app) |

When you change a table in SSMS, update [database_schema_v1.sql](../sql/database_schema_v1.sql) (or add `database_schema_v2.sql`) and the matching `mtf/**/models` (and schemas/services) in the same change.

---

## Current Step

Update statuses as work progresses.

| Step | Description | Status |
|------|-------------|--------|
| 1 | Project scaffold, `pyproject.toml`, folder layout, docs | ✅ Done |
| 2 | `shared/` — config, database, security, deps, exceptions, `db_integrity` | ✅ Done |
| 2b | `shared/schemas.py` (shared Pydantic helpers, e.g. `row_version`) | ⬜ Pending |
| 3 | `auth/` models | ✅ Done |
| 4 | `tenant/` models | ✅ Done |
| 5 | `auth/` schemas | ✅ Done |
| 6 | `tenant/` schemas | ✅ Done |
| 7 | `auth/` services | ✅ Done |
| 8 | `tenant/` services | ✅ Done |
| 9 | `auth/` + `tenant/` API routers | ✅ Done |
| 10 | `audit/` — models, schemas, service, router | 🔄 In progress |
| 11 | Verify SQLAlchemy models match [database_schema_v1.sql](../sql/database_schema_v1.sql) / SSMS | ⬜ Pending |
| 12 | `main.py` — app entry, CORS, mount routers, `GET /health` | ✅ Done |
| 13 | Tests — `conftest`, auth, tenant, audit (+ `@pytest.mark.integration`) | ⬜ Pending |
| 14 | `rpt/` Phase 1 — report catalog read service (`GET /api/reports`, `GET /api/reports/{report_key}`) | ✅ Done |
| 15 | `rpt/` Phase 2 — execution engine: lookups + `/run` (parameterized proc call, tenant session context) | ✅ Done |
| 16 | `rpt/` Phase 3 — saved view CRUD (`report_saved_view`) + User → Tenant → System default | ⬜ Pending |
| 17 | `txn/` models — screen, section, field, lookup, permission + V2 `rpt` metadata | ✅ Done |
| 18 | `txn/` PermissionService (screens only) + `require_screen_permission()` | ✅ Done |
| 19 | `txn/` Screen metadata API `GET /api/screens/{screen_key}` | ✅ Done |
| 20 | `rpt/` embed `actions[]` on `GET /api/reports/{report_key}` | ✅ Done |
| 21 | `rpt/` `POST /api/reports/{report_key}/actions/{action_key}/resolve` | ✅ Done |
| 22 | RBAC v3 — models + constraint tests ([sql/rbac_development_steps.md](../sql/rbac_development_steps.md) step 1) | ✅ Done |
| 23 | RBAC v3 — `PermissionResolver` + `require_permission` (step 2) | ✅ Done |
| 24 | RBAC v3 — idempotent seed `sql/auth_rbac_seed_v3.sql` (step 3) | ✅ Done |
| 25 | RBAC v3 — backfill existing tenants `sql/auth_rbac_backfill_v3.sql` (step 4) | ✅ Done |
| 26 | RBAC v3 — onboarding + dual-write on membership APIs (step 5) | ✅ Done |
| 27 | RBAC v3 — report catalog/run enforce `role_report` (step 6) | ✅ Done |
| 28 | RBAC v3 — `GET /api/auth/me` returns grants (step 7) | ✅ Done |
| 29 | RBAC v3 — system catalog CRUD (step 8) | ✅ Done |
| 30 | RBAC v3 — tenant assignment CRUD (step 9) | ✅ Done |
| 31 | RBAC v3 — screen gates prefer RBAC, else `screen_permission` (step 10) | ✅ Done |
| 32 | `nav/` — `GET /api/nav/modules` and `GET /api/nav/modules/{module_code}/items` | ✅ Done |
| 33 | RBAC v3 — fail-closed `rbac.screens=on` one-way tenant flag | ✅ Done |
| 34 | RBAC v3 — React Role Admin prompt (`prompts/auth/ROLE_ADMIN_FRONTEND_PROMPT.md`) | ✅ Done |
| 35 | RBAC v3 — tenant Role Admin mount prompt for a host backend | ✅ Done |
| 36 | Business units (stores) on `deevo_app_dev3` — [../prompts/tenant/BUSINESS_UNIT_BACKEND_PROMPT.md](../prompts/tenant/BUSINESS_UNIT_BACKEND_PROMPT.md) steps 0–10 | ✅ Done (branch `dev/bu`) |
| 37 | `deevo_app` may run report procedures on dev3 (`dev3_15`: `EXECUTE` on `rpt`) | ✅ Done |
| 38 | Docs, prompts and Cursor skills made product-neutral; host-specific prompts moved to [`../prompts/hosts/`](../prompts/hosts/) | ✅ Done |
| 39 | Cursor rule and skills updated: grant step in `mtf-schema-change`, current service / auth / test patterns in `mtf-add-api-endpoint`, dev3 run in `mtf-dev-and-test` | ✅ Done |

---

## Scope

### In Scope

| Python module | SQL schema | Tables |
|---------------|-----------|--------|
| `mtf/shared` | — | config, database, security, deps, exceptions, schemas |
| `mtf/auth` | `auth` | `app_user`, `session`, `tenant_user`, `tenant_account_user`, `permission`, `role`, `role_permission`, `user_role`, `role_report`, `default_role_report` (DDL: [../sql/auth_rbac_schema_v3.sql](../sql/auth_rbac_schema_v3.sql); tenant integrity: [../sql/rbac_fix_01_tenant_integrity.sql](../sql/rbac_fix_01_tenant_integrity.sql); catalog columns: [../sql/rbac_fix_02_permission_catalog.sql](../sql/rbac_fix_02_permission_catalog.sql)) |
| `mtf/tenant` | `tenant`, `email` | `tenant`, `business_unit`, `tenant_setting`, `tenant_account`, `tenant_account_address`; optional mailbox connection `email.mailbox`, `email.mailbox_credential` |
| `mtf/audit` | `audit` | `audit_log` (append-only) |
| `mtf/rpt` | `rpt` | `report_definition` (incl. `permission_mode`), `report_column`, `report_criteria`, `report_saved_view`, `report_action`, `report_action_param` — see [REPORTING_FRAMEWORK_CONTEXT.md](REPORTING_FRAMEWORK_CONTEXT.md) |
| `mtf/txn` | `txn` | `screen`, `screen_section`, `screen_field`, `screen_field_config`, `lookup`, `lookup_column`, `screen_permission` — generic transaction-screen metadata only (DDL: [txn_schema_v2.sql](../sql/txn_schema_v2.sql)) |
| `mtf/nav` | `nav` | `menu_module`, `screen` (SPA routes, not `txn.screen`), `menu_item` — platform menu catalog (DDL: [../sql/nav_menu_schema_v1.sql](../sql/nav_menu_schema_v1.sql); seed: [../sql/nav_menu_seed_v1.sql](../sql/nav_menu_seed_v1.sql)) |

### Out of Scope

Product domains are **not** implemented here: no product schemas and no entity CRUD (orders, customers, stock, …). Those belong to product packages that a host application mounts next to `mtf`. Products seed `txn.screen` rows and implement entity APIs; they must not add generic metadata services here.

Products may share the same SQL Server instance but must never write to
`auth.*`, `tenant.*`, `audit.*`, `rpt.*`, `txn.*`, or `nav.*` tables directly (only via this API, or documented seed scripts).

---

## API Surface (mount points)

| Prefix | Domain | Notes |
|--------|--------|--------|
| `GET /health` | — | No auth; load balancers |
| `/api/auth` | `mtf.auth` | login, refresh, users, memberships, RBAC catalog |
| `/api/tenant` | `mtf.tenant` | tenants, accounts, settings, addresses, RBAC assignments |
| `/api/account` | `mtf.tenant` (portal) | account self-service — users menu (`tenant_account` scope) |
| `/api/audit` | `mtf.audit` | read/create audit log (append-only) |
| `/api/reports` | `mtf.rpt` | report catalog metadata (`tenant` + `tenant_account` scope) |
| `/api/screens` | `mtf.txn` | generic screen metadata (`GET /{screen_key}`; JWT tenant required) |
| `/api/nav` | `mtf.nav` | menu catalog (`GET /modules`, `GET /modules/{module_code}/items`; JWT scope filter) |

Public (no Bearer token): `GET /health`, `POST /api/auth/login`, `POST /api/auth/refresh`.

---

## Quick Pointers

Full details and examples are in [CONVENTIONS.md](CONVENTIONS.md).

| Topic | Value |
|-------|-------|
| All IDs | ULID `VARCHAR(26)` |
| Login table | `auth.app_user` — not `auth.user` |
| User scope values | `system` \| `tenant` \| `tenant_account` |
| User type values | `system` \| `tenant` \| `tenant_account` |
| Soft delete | `is_deleted` + `deleted_by`; every list query filters `is_deleted = False` |
| Layering | `api/` (HTTP only) → `services/` → models |
| Audit layout | Flat — `models.py`, `schemas.py`, `service.py` (no subpackages) |
| Errors | `{"code": "DOMAIN_ENTITY_REASON", "message": "..."}` |
| Concurrency | `row_version` (ROWVERSION) on all mutable tables |
| Config | `DEEVO_*` vars in `.env`, loaded by `mtf/shared/config.py` |
| DB users | Runtime `deevo_app` (`EXECUTE` on `rpt` only, per `dev3_15`); DDL changes in SSMS as `deevo_ddl` (never in running app) |
| Schema changes | SSMS only (no Alembic in this repo for v1) |
| Tokens | Never stored raw — SHA-256 hashed as `BINARY(32)` |
| Seed user | `id = 01HYSTEM00000000000000000`, `user_scope = system` |
| Integration tests | Skip with `DEEVO_SKIP_DB_TESTS=1` or `pytest -m "not integration"`. Live runs use `deevo_app_dev3`, with six data-changing tests excluded (`mtf-dev-and-test` skill) |

---

## Frontend Applications

One frontend per user scope: a platform admin app (`system`), a staff app (`tenant`) and a
portal (`tenant_account`). Frontends call the host application, which serves the framework's
routes next to its own. See [CONVENTIONS.md](CONVENTIONS.md) "Frontend Applications".

---

## Related Docs

| File | Purpose |
|------|---------|
| [CONVENTIONS.md](CONVENTIONS.md) | Full coding rules — authoritative |
| [LAYERING.md](LAYERING.md) | api, model, schema, service responsibilities |
| [database_schema_v1.sql](../sql/database_schema_v1.sql) | Canonical MTF table DDL (auth, tenant, audit) |
| [REPORTING_FRAMEWORK_CONTEXT.md](REPORTING_FRAMEWORK_CONTEXT.md) | Generic reporting framework design (`rpt`) |
| [rpt_schema_v5.sql](../sql/rpt_schema_v5.sql) | Canonical `rpt` table DDL (V2 additions are in txn_schema_v2.sql) |
| [txn_schema_v2.sql](../sql/txn_schema_v2.sql) | Canonical `txn` table DDL + report permission/action tables |
| [../sql/auth_rbac_schema_v3.sql](../sql/auth_rbac_schema_v3.sql) | Canonical RBAC v3 tables |
| [../sql/rbac_fix_01_tenant_integrity.sql](../sql/rbac_fix_01_tenant_integrity.sql) | Additive tenant-integrity FKs and triggers (51000–51010) |
| [../sql/rbac_fix_02_permission_catalog.sql](../sql/rbac_fix_02_permission_catalog.sql) | Role Admin catalog columns and unique `(user_scope, code)` |
| [../sql/auth_rbac_seed_tenant_catalog_v1.sql](../sql/auth_rbac_seed_tenant_catalog_v1.sql) | Tenant-grantable permission catalog (includes sample product codes) |
| [../sql/nav_menu_schema_v1.sql](../sql/nav_menu_schema_v1.sql) | Canonical `nav` table DDL (`menu_module`, `menu_item`) |
| [../sql/nav_menu_seed_v1.sql](../sql/nav_menu_seed_v1.sql) | Tenant menu rows (sample product menus; lookup reports by key; skip missing) |
| [../prompts/nav/NAV_FRONTEND_PROMPT.md](../prompts/nav/NAV_FRONTEND_PROMPT.md) | React shell contract — copy into the frontend repo / Cursor chat |
| [../prompts/auth/ROLE_ADMIN_FRONTEND_PROMPT.md](../prompts/auth/ROLE_ADMIN_FRONTEND_PROMPT.md) | React Role Admin contract — copy into the frontend repo |
| [rpt_seed_sample_report.sql](../sql/rpt_seed_sample_report.sql) | Grants + five sample system reports (accounts, account summary, addresses, staff users, portal users) and their lookup procs; delete-and-reinsert, re-runnable |
| [../prompts/rpt/REPORT_API_PROMPT.md](../prompts/rpt/REPORT_API_PROMPT.md) | Report API spec — rules, error codes, endpoints, build order |
| [../prompts/rpt/REPORT_FRONTEND_PROMPT.md](../prompts/rpt/REPORT_FRONTEND_PROMPT.md) | Report frontend contract — copied into each consuming app |
| [../prompts/rpt/REPORT_FRONTEND_REPORT_DRILLDOWN_PROMPT.md](../prompts/rpt/REPORT_FRONTEND_REPORT_DRILLDOWN_PROMPT.md) | Report → report drilldown add-on for the reports React UI |
| [../prompts/rpt/NEW_REPORT_PROMPT.md](../prompts/rpt/NEW_REPORT_PROMPT.md) | Adding a report — procs, metadata rows per table, worked example, checks |
| [../prompts/txn/TRANSACTION_FRONTEND_PROMPT.md](../prompts/txn/TRANSACTION_FRONTEND_PROMPT.md) | Transaction screen React contract — copied into each consuming frontend |
| [framework_guide.md](framework_guide.md) | How any host backend installs, mounts and uses the framework |
| [../README.md](../README.md) | Setup, install, run commands, Cursor rules/skills |
| [../.cursor/rules/mtf-python.mdc](../.cursor/rules/mtf-python.mdc) | Agent rule for `mtf/**/*.py` (layering, tenant and store from the token, `Model.new` + audit rows, no DDL or grants from Python) |
| [AI_SKILLS.md](AI_SKILLS.md) | Cursor rules/skills rationale and reference |
| [../.cursor/skills/](../.cursor/skills/) | Task workflow skills: `mtf-schema-change` (script, **grants for `deevo_app`**, DDL, models), `mtf-add-api-endpoint` (service, auth, tests, frontend prompt), `mtf-dev-and-test` (server, dev3 test run) |
| [../prompts/hosts/](../prompts/hosts/) | Tasks for specific host apps (not framework contracts) |
| [../prompts/](../prompts/) | Historical codegen prompts |
