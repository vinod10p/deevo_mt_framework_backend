---
name: mtf-schema-change
description: >-
  Syncs SQL Server DDL changes with MTF Python code. Use when altering tables in
  SSMS, adding columns or stored procedures, granting database rights, fixing a
  model/DDL mismatch, or when the user mentions schema change, DDL, grants or deevo_ddl.
disable-model-invocation: true
---

# MTF Schema Change Workflow

SQLAlchemy models **match** live SSMS DDL — not the other way around. Alembic is **not** used in v1.

Authoritative references:

- [docs/CONVENTIONS.md](../../../docs/CONVENTIONS.md) — Database, Database Users, Schema changes (SSMS — v1)
- [docs/PROJECT_CONTEXT.md](../../../docs/PROJECT_CONTEXT.md) — in-scope tables per module
- [sql/business_unit_database_design.md](../../../sql/business_unit_database_design.md) — the reference database `deevo_app_dev3` and its numbered scripts

## Checklist

Copy and track progress:

```
- [ ] 1. Write and run the SQL script as deevo_ddl
- [ ] 2. Grant deevo_app what the change needs (same or next numbered script)
- [ ] 3. Update the canonical DDL file
- [ ] 4. Update SQLAlchemy model(s) in mtf/**/models/
- [ ] 5. Update Pydantic schema(s) in mtf/**/schemas/ (or audit/schemas.py)
- [ ] 6. Update service(s) — queries, create/update payloads, soft-delete filters
- [ ] 7. Update API routes if request/response shape changed
- [ ] 8. Add or update tests (unit + integration if DB behavior changed)
- [ ] 9. Run unit tests, then integration tests against live SQL Server — at least one as deevo_app
```

## Step 1 — SQL script (deevo_ddl only)

- Apply DDL in **SQL Server Management Studio** (or `sqlcmd`) logged in as **`deevo_ddl`** / the
  owner login.
- **Never** run DDL from the running app or from Python. If a column is missing, stop and say so.
- Limit changes to MTF schemas: `auth`, `tenant`, `audit`, `rpt`, `txn`, `nav`, and `email` for the
  optional mailbox connection. `txn` is framework-owned metadata (screens, lookups,
  permissions) — not entity CRUD.
- Save the script in `sql/` with the next number (`sql/dev3_NN_<what>.sql`), safe to rerun.

## Step 2 — Grants for the app login

The app connects as **`deevo_app`**: read/write on the framework schemas, `EXECUTE` on schema
`rpt` only, and `SELECT` / `INSERT` only on `audit.audit_log`. Grants go in a SQL script, never
in Python, and are granted **per schema**, never database-wide.

| Change | Grant needed |
|---|---|
| New table in an existing framework schema | None, if the schema-level rights already cover it; check with `HAS_PERMS_BY_NAME` as `deevo_app` |
| New stored procedure in `rpt` | None: [sql/dev3_15_app_login_grants.sql](../../../sql/dev3_15_app_login_grants.sql) grants `EXECUTE ON SCHEMA::rpt` |
| Procedure in any other schema | `GRANT EXECUTE ON SCHEMA::<schema> TO deevo_app;` (or on that object) |
| New framework schema | Table rights and, if it has procedures, `EXECUTE` on it |
| Append-only table (like `audit.audit_log`) | `SELECT, INSERT` only; `DENY UPDATE, DELETE` |

Check the grant as the app login before moving on:

```sql
EXECUTE AS USER = 'deevo_app';
SELECT HAS_PERMS_BY_NAME('<schema>.<object>', 'OBJECT', 'EXECUTE');  -- or 'SELECT', 'INSERT', …
REVERT;
```

Local `.env` usually connects as the owner, so a missing grant does **not** fail locally. It
shows up only under `deevo_app`, as SQL error 229 (`REPORT_EXECUTION_FAILED` for reports).
Security changes need the user's OK before they are run.

## Step 3 — Canonical DDL file

The reference database is `deevo_app_dev3`. The `sql/` DDL files are the pre-business-unit
baseline; keep them matching when you change a table they hold:

- `auth` / `tenant` / `audit` v1: [sql/database_schema_v1.sql](../../../sql/database_schema_v1.sql)
- `rpt`: [sql/rpt_schema_v5.sql](../../../sql/rpt_schema_v5.sql)
- `txn` (and V2 `rpt.report_permission` / `report_action` / `report_action_param` /
  `permission_mode`): [sql/txn_schema_v2.sql](../../../sql/txn_schema_v2.sql)
- `nav`: [sql/nav_menu_schema_v1.sql](../../../sql/nav_menu_schema_v1.sql)
- RBAC: [sql/auth_rbac_schema_v3.sql](../../../sql/auth_rbac_schema_v3.sql)

Record dev3-only changes in the numbered `sql/dev3_NN_*.sql` script and in
`sql/business_unit_database_design.md` (Step 4b table).

## Step 4 — SQLAlchemy models

- `auth` / `tenant` / `rpt` / `txn` / `nav`: one file per entity under `mtf/<domain>/models/`
- `audit`: flat `mtf/audit/models.py`
- Match column names, types, nullability, and SQL schema (`__table_args__ = {"schema": "auth"}` etc.)
- Include `row_version`, `is_deleted`, `deleted_by`, audit columns and `business_unit_id` where the
  table has them

## Step 5 — Pydantic schemas

- Create / Read / Update / List variants as needed
- Use `@field_validator` for JSON bytes — not invalid Pydantic v1 patterns
- PATCH schemas: optional fields only; send `row_version` as base64 for concurrency

## Step 6 — Services

- Generate ULIDs in services (`python-ulid`)
- All list/get queries: `is_deleted == False` unless intentionally listing deleted rows
- Use `mtf.shared.exceptions`: `not_found`, `conflict`, `bad_request`
- Handle `IntegrityError` via `mtf.shared.db_integrity` where applicable

## Step 7 — API

- Thin routers only — delegate to services
- Register new routers in `mtf/<domain>/api/__init__.py`
- Mount prefix already set in [main.py](../../../main.py): `/api/auth`, `/api/tenant`, `/api/audit`,
  and `/api` for `rpt` (`/reports`), `txn` (`/screens`) and `nav` (`/nav`)

## Step 8 — Tests

- Unit: `DEEVO_SKIP_DB_TESTS=1 uv run pytest -m "not integration" -v`
- Integration: `uv run pytest -m integration -v` (requires `.env` SQL Server credentials)
- Mark integration modules: `pytestmark = pytest.mark.integration`
- Integration tests should clean up created rows (soft-delete pattern in existing tests)
- A test that impersonates `deevo_app` (`EXECUTE AS USER`) must `REVERT` and then discard the
  connection: a rollback does not undo `EXECUTE AS`

## Out of scope guard

If the change targets product tables or a product schema, stop — it belongs in that product's
repo, which grants its own login on its own schema.
