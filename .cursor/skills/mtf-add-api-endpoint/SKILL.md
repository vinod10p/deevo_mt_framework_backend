---
name: mtf-add-api-endpoint
description: >-
  Adds a new MTF HTTP endpoint following api → services → models layering. Use when
  creating routes, CRUD for framework entities (auth, tenant, audit, rpt, txn, nav),
  new API modules, or nested tenant resources like POST /api/tenant/{id}/users.
disable-model-invocation: true
---

# MTF Add API Endpoint

Read [docs/CONVENTIONS.md](../../../docs/CONVENTIONS.md) (API, Layering, Errors) and
[docs/PROJECT_CONTEXT.md](../../../docs/PROJECT_CONTEXT.md) (scope, mount points).

Worked example of every rule below: the stores admin —
[mtf/tenant/api/tenant_business_unit.py](../../../mtf/tenant/api/tenant_business_unit.py),
[mtf/tenant/services/business_unit_admin.py](../../../mtf/tenant/services/business_unit_admin.py),
[mtf/tenant/schemas/business_unit.py](../../../mtf/tenant/schemas/business_unit.py).

## Scope check

In scope: `mtf/auth`, `mtf/tenant`, `mtf/audit`, `mtf/rpt`, `mtf/txn`, `mtf/nav`, `mtf/shared`.

Out of scope: product entities and product schemas — they belong to the host's own packages.
`mtf/txn` is generic screen metadata only.

## Checklist

```
- [ ] 1. Pydantic schemas (Create, Read, Update with row_version)
- [ ] 2. Service methods (business logic, Model.new, soft delete, audit, errors)
- [ ] 3. API router module (HTTP only — Depends, status codes, response_model)
- [ ] 4. Register router in mtf/<domain>/api/__init__.py (static paths before param routes)
- [ ] 5. Export schemas in mtf/<domain>/schemas/__init__.py if new public types
- [ ] 6. Permission: new code seeded and granted in a numbered SQL script (see mtf-schema-change)
- [ ] 7. Unit tests (service or API with mocks)
- [ ] 8. Integration test if the endpoint hits the live DB (pytestmark = pytest.mark.integration)
- [ ] 9. DEEVO_SKIP_DB_TESTS=1 uv run pytest -m "not integration" -v
- [ ] 10. If a frontend calls it: update the matching prompt in prompts/ and its contract test
```

## Layering rules

| Layer | Responsibility |
|-------|----------------|
| `api/` | Routing, `Depends`, HTTP status, call service |
| `services/` | Validation, queries, audit rows, commits, `conflict` / `not_found` |
| `models/` | SQLAlchemy mappings only |

**Never** put SQL queries or business rules directly in `api/` handlers.

## Error shape

Use helpers from `mtf.shared.exceptions` — one `_PREFIX` per service:

```python
from mtf.shared.exceptions import conflict, not_found, bad_request, row_version_conflict

_PREFIX = "TENANT_BUSINESS_UNIT"

not_found(_PREFIX, "Business unit not found")                # 404 TENANT_BUSINESS_UNIT_NOT_FOUND
conflict(_PREFIX, "A business unit with this code already exists")  # 409 …_CONFLICT
bad_request(_PREFIX, "Invalid unit type")                    # 400 …_BAD_REQUEST
row_version_conflict(_PREFIX)                                # 409, stale row_version
```

Also: `forbidden`, `unauthorized`, `validation_error(prefix, message, fields)` (422 with a
`fields` map). Stable `code` values — frontends depend on them.

## Auth on routes

Import from `mtf.shared.deps`. The tenant and store always come from the token, never the body:

- `require_scope("system")` / `require_scope("tenant")` / `require_any_scope(...)`
- `require_permission("api.tenant.business_unit.update")` — RBAC gate; missing grant → 403
  `AUTH_FORBIDDEN`. Permissions follow the session's store
- `get_tenant_id` — the caller's tenant (tenant scope)
- `get_business_unit_id` — the session's store, for store-aware routes
- `get_current_user` — the `CurrentUser` (pass it to services as `actor`)

Public (no Bearer): `GET /health`, `POST /api/auth/login`, `POST /api/auth/refresh` and the
browser variants.

## Router registration

**auth** — [mtf/auth/api/__init__.py](../../../mtf/auth/api/__init__.py): compose entity routers into one `router`.

**tenant** — [mtf/tenant/api/__init__.py](../../../mtf/tenant/api/__init__.py): static paths (e.g.
`/business-units`, staff) **before** `/{tenant_id}` routes.

**audit** — flat [mtf/audit/api/audit_log.py](../../../mtf/audit/api/audit_log.py); append-only (no update/delete).

When staff and system users need the same routes, mount one route set twice with different
callers (staff: `/business-units`, system: `/{tenant_id}/business-units`) — see `_add_routes`
in the worked example.

App mounts in [main.py](../../../main.py): `/api/auth`, `/api/tenant`, `/api/account`,
`/api/audit`, and `/api` for `rpt`, `txn` and `nav`.

## Service pattern (sketch)

```python
from mtf.audit.service import audit_insert
from mtf.auth.services.rbac_catalog import commit_or_conflict

class TenantFooService:
    def __init__(self, session: Session) -> None:
        self._db = session

    def create(self, tenant_id: str, data: TenantFooCreate, *, actor: CurrentUser) -> TenantFoo:
        row = TenantFoo.new(by=actor.user_id, tenant_id=tenant_id, **data.model_dump())
        self._db.add(row)
        audit_insert(
            self._db, entity=row, schema_name="tenant", table_name="foo",
            actor=actor, tenant_id=tenant_id,
        )
        commit_or_conflict(self._db, code_prefix=_PREFIX, message="Foo already exists")
        self._db.refresh(row)
        return row

    def list_active(self, tenant_id: str) -> list[TenantFoo]:
        return list(
            self._db.scalars(
                select(TenantFoo).where(
                    TenantFoo.tenant_id == tenant_id,
                    TenantFoo.is_deleted == False,  # noqa: E712
                )
            )
        )
```

- `Model.new(by=…)` fills the id (ULID) and the standard columns; framework tables also need a
  valid `business_unit_id` (use `mtf.tenant.business_units.root_unit_id` for tenant-wide rows).
- Updates: check `row_version`, take `row_snapshot` before, set `updated_at` / `updated_by`,
  then `audit_update(..., before=before)`.
- Soft delete only; never hard-delete framework rows.

## API pattern (sketch)

```python
router = APIRouter()

def _service(db: Session = Depends(get_db)) -> TenantFooService:
    return TenantFooService(db)

@router.post("/foos", response_model=TenantFooRead, status_code=status.HTTP_201_CREATED)
def create_foo(
    payload: TenantFooCreate,
    actor: CurrentUser = Depends(require_permission("api.tenant.foo.update")),
    tenant_id: str = Depends(get_tenant_id),
    service: TenantFooService = Depends(_service),
) -> TenantFoo:
    return service.create(tenant_id, payload, actor=actor)
```

## Integration test pattern

Follow [tests/auth/test_business_unit_admin_integration.py](../../../tests/auth/test_business_unit_admin_integration.py):

- `pytestmark = pytest.mark.integration`
- Log in through the real route with [tests/staff_login.py](../../../tests/staff_login.py)
  (`login_staff`, `staff_headers`); staff logins send `business_unit_code` (default `MAIN`).
  Never build tokens by hand
- Extra stores and store roles: [tests/business_unit_fixtures.py](../../../tests/business_unit_fixtures.py)
- Unique emails / subdomains via `uuid`; clean up in the database with
  [tests/cleanup.py](../../../tests/cleanup.py) (`soft_delete_tenants`), not through the API after
  the auth override is reset
- Stub `get_current_user` via `app.dependency_overrides` only when testing as the system user

## Module layout reference

| Domain | Split layout | Flat layout |
|--------|--------------|-------------|
| auth, tenant, rpt, txn, nav | `api/`, `models/`, `schemas/`, `services/` per entity | — |
| audit | — | `models.py`, `schemas.py`, `service.py`, `api/audit_log.py` |
