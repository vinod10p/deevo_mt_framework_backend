# Backend prompt — Business units: store on login, store switch, store-aware permissions

Workspace: **`deevo_mt_framework_backend`**, branch **`dev/bu`**. Database: **`deevo_app_dev3`**.
Backend only. The React screens are a separate prompt for the frontend repo
(`BUSINESS_UNIT_FRONTEND_PROMPT.md`, written in this repo, implemented there with its own tool).

**Status (Nov 28, 2026): steps 0–11 done** on branch `dev/bu` (not committed). dev3 integration
suite: 177 passed, 0 failed in the last full run (Nov 28, after step 10 and `dev3_15`); the only
skips are 8 saved-view tests that need an empty saved-view table. Follow-ups after
step 9 and step 10 are in the "After step 9" and "After step 10" sections below.

Governing design: [`../../sql/business_unit_database_design.md`](../../sql/business_unit_database_design.md)
(decisions D1–D15, as-built status in §0 and §7).
dev3 scripts: [`dev3_10_business_unit_defaults.sql`](../../sql/dev3_10_business_unit_defaults.sql)
(root + `MAIN` per tenant), [`dev3_11_rpt_procedures.sql`](../../sql/dev3_11_rpt_procedures.sql),
[`dev3_12_move_custom_roles_to_store.sql`](../../sql/dev3_12_move_custom_roles_to_store.sql),
[`dev3_13_integrity_triggers.sql`](../../sql/dev3_13_integrity_triggers.sql),
[`dev3_14_business_unit_admin.sql`](../../sql/dev3_14_business_unit_admin.sql) (step 10),
[`dev3_15_app_login_grants.sql`](../../sql/dev3_15_app_login_grants.sql) (EXECUTE on `rpt` for
`deevo_app`, see "After step 10"),
[`dev3_16_store_access.sql`](../../sql/dev3_16_store_access.sql) (step 11).

Not in this prompt (later prompts): the `TenantBUMixin` / repository **read filter** for business
tables, business-unit admin CRUD screens, reports filtered by store, store-owned product tables
(the `email` mailbox schema, the host's own schemas and six host-owned `auth.*` tables are not in dev3 yet;
mailbox endpoints and tests failing on dev3 are expected).

---

## Product decisions — these win over anything else in this file

1. **A tenant has many business units.** Each tenant has exactly one `bu_type = 'root'` unit
   (code `COMPANY`, name = tenant name) and at least one store (first one code `MAIN`).
   Logic checks **`bu_type` only**, never `code` or `name` — one agreed exception: the `MAIN`
   fallback in decision 7.
2. **Login screen** (shared URL): Company, **Store**, Email, Password — all typed text fields.
   No dropdown and no public lookup of stores. The frontend prefills Store with the last store
   used on that device.
3. **Store is required for every client** (`web`, `desktop`, `mobile_*`, `api`) when the user
   is tenant staff (`user_scope = tenant`). No backend fallback.
4. **Portal users** (`tenant_account`) and **system users** do not send a store. If a portal
   user sends one it is ignored; portal sessions sit at the tenant's root unit. System sessions
   have no unit.
5. **Store is checked after the password and the tenant membership**, like the company today.
   A wrong store is **not** a password guess (does not count toward throttling or lockout).
6. **One error for every store failure** — unknown code, inactive/deleted unit, unit of another
   tenant, unit the user may not use:
   `401 AUTH_UNAUTHORIZED`, message **"You don't have access to this store"**.
   Missing/blank store: `401 AUTH_UNAUTHORIZED`, message **"Store is required"**.
   Both are audited as `login_failed` with reasons `store_required` / `store_denied`.
7. **Which stores a staff user may log in to** *(until step 11; replaced by decisions 21–22)*:

   | User | Accepted store codes |
   | --- | --- |
   | Has any live role at the **root** unit | Any active non-root unit of the tenant, **or** the root code (= "All stores" mode, read-only for store-owned data) |
   | Has roles at particular stores only | Those stores |
   | Has roles at both | Union of the two rows above |
   | **Member with no live roles** | Only `tenant_user.default_business_unit_id`; if that is NULL, the active unit with code `MAIN`. Logs in with no permissions (same as today) |

8. **Code matching:** trimmed, case-insensitive, within the tenant from the request only.
9. **Effective permissions in a session** = roles assigned at the root unit **+** roles assigned
   at the session's unit. In "All stores" mode (session unit = root) only root roles count.
10. *(Until step 11; replaced by decision 23.)* **Root assignment rule:** a tenant-scope role may be assigned at the root unit only if
    `role.is_tenant_wide = 1` (only platform `tenant_admin` is tenant-wide). Enforced by the
    service on new assignments; an assignment without a store goes to the root for a
    tenant-wide role, else to the user's default store (step 8). Custom-role rows migrated to
    root were moved to stores (Q1, option B, `dev3_12`).
11. **The session row is the source of truth** for the current unit. The JWT carries
    `business_unit_id` for convenience, but `get_current_user` reads the session's value.
12. **Store switch** is an API (`POST /auth/session/business-unit`, browser variant
    `/auth/browser/session/business-unit`) using the same access rules as login. It updates the
    session and returns a new access **and refresh** token pair (the session keeps only token
    hashes); the old tokens stop working immediately. A refused switch is a `401` with the
    decision-6 message and leaves the session unchanged. Audited as `action = 'update'` on
    `auth.session` with `new_values.event = 'business_unit_switch'` (dev3's
    `CK_audit_log_action` has no switch action).
13. **Refresh** re-checks the session's unit: still active and still allowed for the user. If
    not, the session ends (`401 AUTH_UNAUTHORIZED`, reason `store_access_removed`). No fallback.
14. **Membership dual-write** (`mtf/auth/services/membership_rbac.py`) writes new
    `user_role` rows at the tenant's **root** unit (portal and staff templates).
15. **Onboarding** (`TenantService.create_tenant`) creates the root unit and the `MAIN` store in
    the same transaction. New staff get `tenant_user.default_business_unit_id = MAIN`.
16. **dev3 already enforces business units.** Every insert into a tenant table must set
    `business_unit_id`, or the database rejects it (`NOT NULL` or a `CK_*_tenant_bu` /
    `CK_*_scope` check). Until store-owned data exists, **every tenant row is written at the
    tenant's root unit**, except `auth.session` (the session's unit), `audit.audit_log`
    (the acting session's unit, else root) and staff `auth.user_role` rows of non-tenant-wide
    roles (a store, decision 10). Platform / system rows keep `business_unit_id = NULL`.
17. **Company admins manage their own business units by default.** Permission
    `api.tenant.business_unit.update` (on platform `tenant_admin`, so every tenant's admins
    have it; custom roles may be given it) lets tenant staff add stores and edit, deactivate and
    reactivate them. System users can do the same for any tenant. Menu permission
    `menu.admin_business_units.view` shows the screen.
18. **No store limit yet.** `tenant.max_business_units` exists (default 1) but is **not
    enforced** and not editable through the API (decided Nov 28, 2026). When billing plans need
    it, it will cap a tenant's **active non-root** units and only system users will change it.
19. **Units are never hard-deleted;** they are deactivated. A deactivated unit cannot be logged
    in to or switched to, and sessions at it end at their next refresh (decision 13). The root
    can never be deactivated, deleted or re-typed; only its name may change. The tenant's
    **last active store** cannot be deactivated.
20. **A unit's code may change** (unique per tenant, stored upper-case). Staff then type the new
    code; a device that remembered the old one sees the decision-6 message once.

**Decisions 21–27 — store access separate from roles (step 11, agreed Nov 28, 2026):**

21. **Store access is an explicit list per staff member** (`auth.tenant_user_business_unit`),
    managed on the staff user form. It decides where a staff member may log in, switch to and
    refresh. It no longer comes from where their roles are held.
22. **Tenant admins reach every store automatically**, including stores added later, with no
    list rows. A tenant admin is staff holding a live tenant-wide role (`is_tenant_wide = 1`,
    today platform `tenant_admin`) at the root. **Only tenant admins may open "All stores"**
    (a session at the root).
23. **Roles are tenant-level by default.** An assignment sent without a store is held at the
    root and applies in every store the user can access, for every role, custom ones included.
    A store-specific assignment (`business_unit_id` sent) stays possible for later; its store
    must be in the user's list. The decision-10 root rule and the `dev3_12` move are reversed.
24. **Effective permissions keep the decision-9 shape:** roles held at the root + roles held at
    the session's store. A session can only be at a store the user can access (decisions 21–22).
25. **Every non-admin staff member has at least one store, and the default store is one of
    them.** Omitted on create: the list is the default store (itself defaulting to the first
    store). The list holds stores only, never the root.
26. **Removing a store from a user's list ends their live sessions at that store at once**
    (`revoke_reason = 'store_access_removed'`); the refresh re-check (decision 13) stays as the
    backstop. Deactivating a store keeps the list rows; an inactive store simply opens nothing.
27. **Portal and system users are unchanged** (decision 4).

---

## Master instructions

- Inspect first: `mtf/auth/services/session_service.py`, `mtf/auth/api/session.py`,
  `mtf/auth/schemas/session.py`, `mtf/shared/deps.py`, `mtf/shared/security.py`,
  `mtf/auth/services/permission_resolver.py`, `mtf/auth/services/membership_rbac.py`,
  `mtf/auth/services/me.py`, `mtf/tenant/services/tenant_service.py`,
  `mtf/tenant/api/tenant_rbac.py`, `tests/auth/`.
- **Implement only the step named in the user message.** After each step report: files changed,
  APIs changed, tests added/run, assumptions, pending.
- Do not commit or push. Do not touch other repos.
- Keep today's error codes and helpers (`mtf/shared/exceptions.py`). No new error-code prefixes.
- Do not put permission codes in the JWT or the login response.
- Do not change portal login rules beyond decision 4.
- Do not drop or stop writing `tenant_user.role` / `tenant_account_user.role`.
- Models must match the dev3 DDL exactly. If a column in this prompt is missing from dev3,
  **stop and say so** — do not add DDL from Python.
- Unit tests for logic; integration tests (live DB) where the existing suite has them.

---

## Database columns this work relies on (dev3 — verified in step 0)

`tenant.business_unit`: `id`, `tenant_id`, `parent_id`, `bu_type`, `code`, `name`, address
fields, `timezone`, `currency`, `sort_order`, standard columns.

`business_unit_id` on existing tables and the rule dev3 enforces:

| Table | dev3 rule | Value written by this work |
| --- | --- | --- |
| `auth.tenant_user` | `NOT NULL` (+ `default_business_unit_id` NULL) | root; default = `MAIN` |
| `auth.tenant_account_user` | `NOT NULL` | root |
| `auth.role_report` | `NOT NULL` | root |
| `tenant.tenant_account` | `NOT NULL` | root |
| `tenant.tenant_account_address` | `NOT NULL` | root (same as its account) |
| `tenant.tenant_setting` | `NOT NULL` | root |
| `txn.screen_field_config` | `NOT NULL` | root |
| `txn.screen_permission` | `NOT NULL` | root |
| `auth.session` | `CK_session_tenant_bu`: set for tenant / portal, NULL for system | session's unit |
| `audit.audit_log` | `CK_audit_log_tenant_bu`: set when `tenant_id` set | acting session's unit, else root |
| `auth.role` | `CK_role_tenant_bu`: set when `tenant_id` set | root (tenant roles) |
| `auth.user_role` | `CK_user_role_scope_shape`: set for tenant / portal rows | root for tenant-wide roles and portal rows; a store for other staff roles (step 8, `dev3_12`) |
| `rpt.report_definition` | `CK_report_definition_scope`: set for `scope_type = 'tenant'` | root |
| `rpt.report_saved_view` | `CK_report_saved_view_scope`: set for `tenant` / `user` scope | root |

Also new: `auth.role.is_tenant_wide`. Already removed from the model: `tenant_user.invite_token`
(dropped in dev3).

---

## Steps

### Step 0 — Verify the environment ✅ done (Nov 25, 2026)
- `.env` points at `deevo_app_dev3`.
- All columns above exist in dev3; every tenant has `COMPANY` + `MAIN`; all `user_role` rows are
  at root; every live staff member has `default_business_unit_id`; only `tenant_admin` is
  tenant-wide.
- `tenant_user.invite_token` removed from the model (dropped in dev3).
- Finding: dev3 rejects tenant inserts that lack `business_unit_id` (decision 16), so tenant and
  portal login, onboarding and most tenant writes fail on dev3 until step 2.

### Step 1 — Models ✅ done (Nov 26, 2026)
Done as below, plus: standard columns now come from `mtf/shared/model_columns.py`
(`StandardColumnsMixin`, `RecordStateMixin`, `ulid()`, `business_unit_fk()`); the 15 models
touched here use it (the other model files still repeat the columns — convert when touched).
`deleted_at` is now mapped on every touched table. Integration tests run SQL scripts through
`tests/sql_scripts.py`, which strips every `USE` line (a `USE [deevo_app_dev2]` hidden after
the header comment used to switch pooled connections to dev2).
Findings for step 2: dev3 has `CK_<table>_deleted` on every table, so every soft delete must
set `deleted_at` and `deleted_by`; dev3 has **no triggers** (dev2's
`TR_tenant_setting_rbac_screens_one_way` and the RBAC triggers were not recreated) —
resolved after step 9 by `dev3_13` (and `dev3_11` for the report trigger).

- New `mtf/tenant/models/business_unit.py` (`BusinessUnit`), exported from `mtf.tenant.models`.
- Map `business_unit_id` on all 14 models in the table above (nullability exactly as dev3),
  plus `TenantUser.default_business_unit_id` and `Role.is_tenant_wide`.
- Update the matching Pydantic read schemas to expose `business_unit_id` where the table's
  other keys are exposed.
- Model tests: columns, nullability, FK targets, `bu_type` values. Fix existing model tests that
  list exact column sets.

### Step 2 — Write the root unit on every insert ✅ done (Nov 26, 2026)
Done as below. Shared pieces: `mtf/tenant/business_units.py` (`root_unit_id`,
`first_store_id`, `membership_units`, `create_default_units` — flushes the units at once,
because rows referencing a unit have no ORM relationship to order them),
`mtf/shared/clock.py` (`utc_now`, replaced 11 copies), `Model.new(by=…)` and
`row.mark_deleted(by)` on the standard mixin (every soft delete now sets `deleted_at`;
`deleted_by` is required). `User`, `Tenant`, `Permission`, `RolePermission`,
`DefaultRoleReport` moved onto the mixin. Tests: `tests/cleanup.py` replaces six copied
clean-up helpers; `tests/conftest.py` answers unit lookups for mock sessions.
dev3 result: 1070 passed, 40 failed — none from business units. Remaining: missing `rpt`
procedures in dev3 (dev2 has 38, dev3 0) — resolved by `dev3_11`; the last 7 report failures
were stale admin/member tests, fixed with `tests/tenant/rbac_fixtures.report_access`. Stale tests (retired `tenant_member` template,
product screen permissions for admins, last-admin rule) were updated to the admin/member model
(`THIN_ADMIN_PERMISSIONS` in `tests/tenant/rbac_fixtures.py`). The six tests that re-run dev2
SQL scripts are not run on dev3.

Goal: everything that worked on dev2 works on dev3 again. No store filtering, no login change.
- As built: `mtf/tenant/business_units.py` (`root_unit_id`, cached per process;
  `first_store_id`; `membership_units`) instead of `get_root` / `get_main`, used by the writers
  below.
- `TenantService.create_tenant`: create root (`COMPANY`, name = tenant name, address and
  timezone from the tenant) and store `MAIN` in the same transaction, **before** any other
  tenant row or audit row is written (decision 15).
- Every service that inserts into a `NOT NULL` / checked table in the table above sets
  `business_unit_id = root` (find them with a search for each model's constructor / `add`).
  Includes `membership_rbac` dual-write (`user_role`, decision 14), `copy_default_role_reports`
  (`role_report`), tenant roles, tenant settings (incl. `rbac.screens`), customers and their
  addresses, portal and staff memberships (staff also get `default_business_unit_id = MAIN`),
  screen field config, screen permissions, tenant reports and saved views.
- **Interim session unit** (replaced in step 4): staff → `tenant_user.default_business_unit_id`
  (else root); portal → root; system → NULL.
- `append_audit_log` gains `business_unit_id`. When not passed and `tenant_id` is set: use the
  acting session's unit if the source has a session, else the tenant's root. NULL only when
  `tenant_id` is NULL.
- Tests: each writer writes root; onboarding creates exactly one root and one `MAIN`; audit rows
  carry a unit; the integration suite that failed in step 0 (`test_session_revocation_integration`,
  `test_login_rate_limit_integration`, onboarding and RBAC integration tests) passes on dev3.
  Report any remaining failures that are not mailbox / `email.*`.

### Step 3 — Business unit service ✅ done (Nov 26, 2026)
Done: `BusinessUnitService` with `AllowedUnits` (`has_root_role`, `store_ids`, `allows(unit)`)
and one `StoreAccessError(reason)` for `store_required` / `store_denied` (message per
decision 6; step 4 maps it to `401 AUTH_UNAUTHORIZED`). A member with no live roles falls back
to `default_business_unit_id`, else the active store with code `MAIN` (decision 7 as written;
confirmed Nov 26, 2026 as the one exception to decision 1). Tests: `tests/tenant/test_business_unit_service.py`
(rules) and `..._integration.py` (dev3: case/whitespace, inactive, deleted, other tenant).

`mtf/tenant/services/business_unit_service.py`:
- `get_root(tenant_id)`, `get_active_by_code(tenant_id, code)` (trimmed, case-insensitive),
  `list_active(tenant_id)`.
- `allowed_units_for_staff(tenant_id, user_id) -> AllowedUnits` implementing decision 7
  (root-role flag, set of store ids, fallback unit for members with no roles).
- `resolve_login_unit(tenant_id, user_id, code) -> BusinessUnit` — raises a domain error the
  session service maps to decision 6.
- Unit tests for every row of decision 7, plus: inactive unit, deleted unit, other tenant's code,
  root code without root role, case and whitespace in the code.

### Step 4 — Login ✅ done (Nov 26, 2026)
Done: staff must send `business_unit_code`; `StoreAccessError` → `_reject_login` (reasons
`store_required` / `store_denied`, not throttled). Portal sessions use the root unit. The token
has claim `business_unit_id`; login responses (and `/auth/browser/login`) have
`business_unit_id/code/name/type` and `multi_store`; the `login` audit row has
`new_values.business_unit_id`. Live tests log in through one helper, `tests/staff_login.py`
(store `MAIN` by default). Tests: `tests/auth/test_login_store_integration.py`.
Not covered by a live test: a portal user sending a store (ignored by design).

- `LoginRequest.business_unit_code: str | None = Field(None, max_length=30)`.
- In `SessionService.login`, tenant branch, after the membership check: required check
  (decision 3), then `resolve_login_unit`. Failures go through `_reject_login` with reasons
  `store_required` / `store_denied` (not in `_GUESS_REASONS`).
- Portal branch: session unit = tenant root. System branch: none.
- Save `business_unit_id` on the session; add it to `audit_log` `new_values` for `login`.
- `create_access_token(..., business_unit_id=...)` adds claim `business_unit_id` when set.
- `AccessTokenResponse` gains: `business_unit_id`, `business_unit_code`, `business_unit_name`,
  `business_unit_type` (`root` / `store` / …), `multi_store: bool` (tenant has more than one
  active non-root unit). Same fields on `/auth/browser/login`.
- Tests: decisions 3–8 over `/auth/login` and `/auth/browser/login`; throttle not incremented
  by store failures; audit reasons written.

### Step 5 — Current user and refresh ✅ done (Nov 26, 2026)
Done: `get_current_user` reads `session.business_unit_id` in its existing session query (the
token claim is ignored). `get_business_unit_id` (tenant scope) → 401 "Store context required"
when the session has none. Refresh calls `BusinessUnitService.recheck_session_unit`; a store
that is inactive, deleted or no longer open to the user ends the session
(`revoke_reason = store_access_removed`, 401 "Invalid refresh token"). Portal refresh returns the
root unit. Refresh responses carry the same business unit fields as login. Tests:
`tests/shared/test_current_user_session.py`, `tests/auth/test_refresh_membership.py`,
`tests/auth/test_login_store_integration.py` (refresh section).
Note: staff sessions created before step 4 have the interim unit (default store); refresh
re-checks them like any other.

- `CurrentUser.business_unit_id: str | None`, loaded from the session row in the same query
  `get_current_user` already runs (no extra round trip).
- New dependency `get_business_unit_id` (tenant scope; 401 if missing).
- `SessionService.refresh`: re-check decision 13; keep the unit; new access token carries it.
  Refresh response has the same business unit fields as login.
- Tests: role removed at the session's store → refresh ends the session; unit deactivated →
  same; normal refresh keeps the unit.

### Step 6 — Store-aware permissions and `/me` ✅ done (Nov 26, 2026)
Done: the resolver's tenant role query joins `tenant.business_unit` and keeps `user_role` rows
held at a `bu_type = 'root'` unit or at the session's unit (no root-id lookup, so an unknown
tenant still resolves to nothing). `business_unit_id` is in `Actor` and the cache key; a caller
with no unit gets root roles only.
`/me` adds `business_unit`, `multi_store` and `business_units`
(`BusinessUnitService.list_open_to_staff`; empty for portal users). Tests:
`tests/auth/test_permission_resolver.py`, `tests/auth/test_store_permissions_integration.py`;
`tests/business_unit_fixtures.grant_store_role` now takes permission codes.

- `PermissionResolver._role_ids_stmt` (tenant branch): only `user_role` rows whose
  `business_unit_id` is the root unit or the actor's `business_unit_id` (decision 9).
  Include `business_unit_id` in the resolver's cache key and in the `Actor` protocol.
- `GET /auth/me` adds: `business_unit` (`id`, `code`, `name`, `bu_type`), `multi_store`,
  `business_units` (the units the user may switch to: `id`, `code`, `name`, `bu_type`,
  sorted by `sort_order`, root first only if allowed).
- Tests: a role at KNIGHTSBRIDGE grants nothing in MAYFAIR; a root role grants in both;
  "All stores" mode ignores store roles; `/me` lists exactly the allowed units.

### Step 7 — Switch store ✅ done (Nov 26, 2026)
Done: `SessionService.switch_business_unit` (login rules via `resolve_login_unit`), routes
`POST /auth/session/business-unit` and `/auth/browser/session/business-unit` (cookie, browser
shape), tenant scope only (403 otherwise). A switch issues a **new access and refresh pair**
(shared `_rotate_tokens` with refresh): the session keeps only token hashes, so it cannot
return the old refresh token. Audit: dev3's `CK_audit_log_action` has no switch action, so it
is `action = 'update'` on `auth.session` with `new_values.event = 'business_unit_switch'` and
the old / new unit (confirmed Nov 26, 2026). Note for the frontend: a denied switch is a
**401** with "You don't have access to this store" — not a session expiry. Tests:
`tests/auth/test_business_unit_switch.py`, `tests/auth/test_store_switch_integration.py`.

- `POST /auth/session/business-unit` body `{ "business_unit_code": "MAYFAIR" }`, tenant scope.
- Same rules as login (decisions 6–8). On success: update `session.business_unit_id`, rotate
  the access **and refresh** token hashes on the session, audit the switch (`update` + event,
  old and new unit), return the same body as refresh (`/auth/browser/...` variant returns the
  browser shape and puts the new refresh token in the cookie).
- Tests: allowed switch; denied switch (same 401 message, session unchanged); old access token
  rejected after a switch; portal and system users get 403 `AUTH_FORBIDDEN`.

### Step 8 — Assign a role at a store ✅ done (Nov 26, 2026)
Done: `UserRoleCreate.business_unit_id` (optional). **Omitted:** a tenant-wide role goes to the
root; any other role goes to the user's **default store** (else `MAIN`) — confirmed Nov 26,
2026, so today's Role Admin screen keeps working. **Named:** must be an active unit of the
tenant (404 `TENANT_BUSINESS_UNIT_NOT_FOUND`); the root only for tenant-wide roles (409
`AUTH_ROLE_CONFLICT` "This role can only be assigned to a store"). `DELETE
/tenant/users/{user_id}/roles/{role_id}?business_unit_id=…` — the store may be omitted when the
role is held at one unit; 409 when held at several. Tests: `tests/auth/test_rbac_assignment.py`,
`tests/auth/test_store_role_assignment_integration.py`.
Note: tenants cannot mark custom roles tenant-wide yet (no field in `TenantRoleCreate`), so only
platform `tenant_admin` can be held at the root through this API (see Q4).

(Onboarding and dual-write at root are done in step 2.)
- `POST /tenant/users/{user_id}/roles`: optional `business_unit_id` in `UserRoleCreate`
  (default: root for tenant-wide roles, else the user's default store — see "Done" above). Reject a unit of another tenant (404) and a non-tenant-wide role at root
  (`409 AUTH_ROLE_CONFLICT`, "This role can only be assigned to a store"). List and delete
  include `business_unit_id`; the unique key includes it, so one role can be held at two stores.
- Tests: assignment rules above; the same role held at two stores; revoking at one store
  leaves the other.

### Step 9 — Frontend prompt ✅ done (Nov 26, 2026)
Done: [`BUSINESS_UNIT_FRONTEND_PROMPT.md`](BUSINESS_UNIT_FRONTEND_PROMPT.md) for the React app
(login Store field, remembered store, errors, header switcher, refresh, role assignment at a
store, acceptance checks). `tests/tenant/test_business_unit_frontend_prompt.py` fails if a
field name, route or store message in the prompt drifts from the code.

Write `prompts/tenant/BUSINESS_UNIT_FRONTEND_PROMPT.md` (in this repo) from the final API:
login request/response fields, error messages, "remember store on this device", the store
switcher using `/me.business_units` and the switch endpoint, hiding store UI when
`multi_store = false`. Do not implement React.

### After step 9 — database and test follow-ups ✅ done (Nov 27, 2026)
- **Report procedures:** `dev3_11` copied dev2's 38 `rpt.usp_*` procedures and
  `rpt.TR_report_definition_scope_guard`. The host's product report procedures among them fail at
  run time until their schemas are in dev3.
- **Q1 option B:** `dev3_12` moved 30 custom-role assignments from root to the member's default
  store (0 retired, 0 left at root; only 2 were in a live tenant, `lg`). Every change is logged in
  `auth.user_role_store_move_log`; the undo SQL is at the end of the script. Running it again
  changes nothing.
- **Integrity triggers:** `dev3_13` copied `auth.TR_user_role_integrity`,
  `TR_role_report_integrity`, `TR_default_role_report_integrity`, `TR_role_tenant_immutable` and
  `tenant.TR_tenant_setting_rbac_screens_one_way`, unchanged (the composite unit FK already keeps
  each row's unit in its tenant). The 15 constraint tests that skipped now run;
  `test_role_tenant_id_is_immutable` and `test_report_scope_guard_while_granted` clear
  `business_unit_id` together with `tenant_id`, so the trigger (not `CK_*_tenant_bu`) is what
  refuses. The eight `email.*` triggers wait for the email migration.
- **Test clean-up:** live test tenants leaked because a module-scoped fixture deleted them
  through the API after the per-test override reset. New `tests/cleanup.soft_delete_tenants`
  deletes in the database and fails loudly; used by `tests/auth/conftest.staff` and the business
  unit service fixture. 28 leftover test tenants and their 24 `@example.com` users were
  soft-deleted in dev3.
- **Audit tests:** `tests/audit/test_audit_integration.py` now targets the database named in
  `.env` (`DEEVO_MSSQL_DATABASE`) instead of a hard-coded dev2; all 6 pass on dev3, including the
  append-only check for the `deevo_app` login.
- **Shared test helpers:** `tests/staff_login.py` (`login_staff`, `staff_headers`, `bearer`,
  `PASSWORD`; store `MAIN` by default), `tests/business_unit_fixtures.py` (`add_stores`,
  `grant_store_role`), `tests/tenant/rbac_fixtures.report_access`.
- **Not run on dev3:** the six tests that re-apply old dev2 SQL scripts
  (`test_admin_member_model_integration`, `test_rbac_backfill_integration`,
  `test_rbac_fix_04_integration`, `test_rbac_seed_integration`,
  `test_rbac_tenant_catalog_seed_integration`, `test_rbac_screens_flag_integration`).

### Step 10 — Manage business units (admin) ✅ done (Nov 28, 2026)
Done as below, with one change: the write side is its own `BusinessUnitAdminService`
(`mtf/tenant/services/business_unit_admin.py`), so `BusinessUnitService` keeps only the login and
access rules (it gained `require_default_store`, used by the staff create / update paths). Routes
in `mtf/tenant/api/tenant_business_unit.py`, mounted before the `/{tenant_id}` routes; the same
four routes serve staff (`/business-units`) and system users (`/{tenant_id}/business-units`).
Codes are normalised in the schema (`mtf/tenant/schemas/business_unit.py`). Deactivation and
reactivation are a `PATCH` of `is_active` (no separate routes). A stale `row_version` and a
duplicate code share the code `TENANT_BUSINESS_UNIT_CONFLICT`; the message tells them apart.
`dev3_14_business_unit_admin.sql` is applied to dev3; admins now hold five permissions
(`THIN_ADMIN_PERMISSIONS` in `tests/tenant/rbac_fixtures.py`). Tests:
`tests/tenant/test_business_unit_admin.py` (19), `tests/auth/test_business_unit_admin_integration.py`
(5, dev3), `tests/tenant/test_business_unit_frontend_prompt.py` (now also checks the admin API).

Goal: company admins (and system users) add and edit stores from the app (decisions 17–20).
No store limit is enforced (decision 18). Today a store can only be added with SQL.

**10a. Database seed** — `sql/dev3_14_business_unit_admin.sql` (rerunnable, as the other dev3
scripts):
- `auth.permission` rows, `user_scope = 'tenant'`: `api.tenant.business_unit.update` and
  `menu.admin_business_units.view`.
- Grant both to platform `tenant_admin` (`auth.role_permission`), the same way `rbac_fix_05`
  grants the current three.
- `nav.menu_item` `ADMIN.BUSINESS_UNITS` next to `ADMIN.USERS` / `ADMIN.PORTAL_ACCOUNTS`, tied to
  `menu.admin_business_units.view` (follow `nav_menu_fix_01_permissions.sql`).
- No DDL: `tenant.business_unit` already exists. If a column used below is missing in dev3, stop
  and say so.

**10b. Service** — `BusinessUnitService` gains the write side (one place for the rules; the
routes stay thin):
- `list_for_admin(tenant_id, *, include_inactive=True)` — every live unit, root first, then
  `sort_order`, `code`.
- `create(tenant_id, data, *, actor, source)`:
  - `bu_type` is `store` (default), `warehouse`, `workshop` or `online`, never `root`;
  - the parent is always the tenant's root;
  - `code` is trimmed, stored upper-case, and must match `^[A-Z0-9][A-Z0-9_-]{0,29}$`;
  - `sort_order` defaults to the last one + 1;
  - address, timezone and currency are optional (`NULL` = the tenant's);
  - use `BusinessUnit.new(by=…)`.
- `update(tenant_id, unit_id, data, *, actor, source)`:
  - `row_version` is required (`row_version_conflict`);
  - editable: `name`, `code`, address fields, `timezone`, `currency`, `sort_order`, `is_active`;
  - **root:** only `name`; any other change is `409`;
  - setting `is_active` runs the deactivate / reactivate checks below.
- **Deactivate** (`is_active = false`) refuses:
  - the root;
  - the last active non-root unit;
  - a unit that is the `default_business_unit_id` of live staff (`409`, with the count; the
    admin changes their default store first, see 10d).

  Role assignments held there stay: they simply open nothing while the unit is inactive.
- Every write audits with `audit_insert` / `audit_update` (`tenant.business_unit`) in the same
  transaction, and commits through `commit_or_conflict` so a duplicate code is a `409`.
- Errors use the existing prefix `TENANT_BUSINESS_UNIT`. Messages:

  | Status | Message |
  |---|---|
  | `404` | "Business unit not found" |
  | `409` | "A business unit with this code already exists" |
  | `409` | "The company unit (All stores) cannot be changed, except its name" |
  | `409` | "The last active store cannot be deactivated" |
  | `409` | "{n} staff use this store as their default store" |

**10c. Routes** — schemas in `mtf/tenant/schemas/business_unit.py`:
- `BusinessUnitRead`: `id`, `tenant_id`, `parent_id`, `bu_type`, `code`, `name`, address fields,
  `timezone`, `currency`, `sort_order`, `is_active`, `row_version`, `created_at`, `updated_at`.
- `BusinessUnitCreate`, `BusinessUnitUpdate`.

| Route | Who |
|---|---|
| `GET /tenant/business-units` (`?include_inactive=`) | tenant staff with `api.tenant.business_unit.update` |
| `POST /tenant/business-units` | same |
| `GET /tenant/business-units/{unit_id}` | same |
| `PATCH /tenant/business-units/{unit_id}` | same |
| `GET/POST /tenant/{tenant_id}/business-units`, `GET/PATCH /tenant/{tenant_id}/business-units/{unit_id}` | system users (same service) |

The tenant id always comes from the token for tenant staff, and from the path only for system
users. No new error-code prefixes. Ordinary staff keep seeing only their own stores through
`/auth/me.business_units`.

**10d. Default store on staff** — `TenantUserCreate` / `TenantUserUpdate` (tenant staff API)
and `TenantMembershipCreate` / `TenantMembershipUpdate` (system API) gain optional
`default_business_unit_id`:
- it must be an active **store-type** unit of the tenant (`404` / `409`), never the root;
- omitted on create: the first store, as today;
- `TenantUserRead` shows it (`TenantMembershipRead` already does).

This lets the admin place a new clerk at MAYFAIR, and clear a store before deactivating it.

**10e. Tests**
- **Unit tests:** every rule in 10b — code format and upper-casing, the root rules, the last
  active store, the default-store check, and `row_version`.
- **Live dev3 tests:**
  - an admin adds MAYFAIR and logs in there;
  - a duplicate code is `409`;
  - a second and third store can be added (no limit);
  - deactivating MAYFAIR ends a session there at its next refresh;
  - reactivating MAYFAIR works again;
  - a member without the permission gets `403`;
  - another tenant's unit is `404`;
  - renaming the code works, and the new code logs in;
  - an audit row is written.
- **Contract:** the store fields in `/auth/me` are unchanged.

**10f. Prompts**
- Add a "Stores (admin)" section to `BUSINESS_UNIT_FRONTEND_PROMPT.md`: Settings → Stores,
  shown when `/auth/me.permissions` has `menu.admin_business_units.view`. It covers the list
  with active / inactive, add and edit forms, deactivate with the messages above, and the
  default store on the staff user form.
- Extend `tests/tenant/test_business_unit_frontend_prompt.py` to cover the new routes.
- A host needs no change if it mounts the tenant router as it is.

### After step 10 — app login grant and a test leak ✅ done (Nov 28, 2026)
- **App login grant:** in dev3, `deevo_app` (the restricted app login) had table rights but no
  EXECUTE, so every report and lookup failed with error 229 under that login. Local `.env`
  connects as the owner, which hid it. `dev3_15_app_login_grants.sql` grants
  `EXECUTE ON SCHEMA::rpt` — less than dev2's database-wide EXECUTE; product schemas grant their
  own. Applied and checked as `deevo_app`. Any deployment that connects as `deevo_app` needs it.
- **Test leak:** the audit append-only test ran `EXECUTE AS USER = 'deevo_app'` and only rolled
  back. A rollback does not undo `EXECUTE AS`, and even an invalidated connection was reused by
  the driver, so 10 later report tests ran as `deevo_app` and failed. The helper now runs
  `REVERT` before discarding the connection; the audit and report tests pass together (34).

### Step 11 — Store access separate from roles ✅ built (Nov 28, 2026)
Built as below, with these differences:
- **No grant needed:** `deevo_app` has `SELECT / INSERT / UPDATE / DELETE` on schema `auth`,
  which covers the new table; `dev3_16` checks it as `deevo_app` instead of granting.
- **`dev3_16` applied** (with the user's OK): 5 list rows, 0 defaults set, 2 roles moved to the
  root, 0 retired; deleted (test) tenants left as they were; a rerun changes nothing. It sets
  `QUOTED_IDENTIFIER ON` (the filtered indexes need it under `sqlcmd`).
- **Writes** live in `mtf/auth/services/store_access.py` (`StoreAccessService`: `unit_ids`,
  `validate`, `replace`, `end_sessions_at`); `BusinessUnitService` keeps the read rules
  (`allowed_units_for_staff`, `is_tenant_admin`, `tenant_admin_ids`). `AllowedUnits` is now
  `for_admin` / `for_stores`; `default_store_id` and the role-based access query are gone.
- **Staff service:** one `_save_store_access` step, after the membership write, in all four
  create / update paths; read rows get `business_unit_ids` / `all_business_units` in two queries
  for a whole staff list. The system API (`/auth/tenant-users`) accepts `business_unit_ids` on
  create / update but its `TenantMembershipRead` does not return the list (use
  `/tenant/{tenant_id}/users`). `_count_active_admins` became `_is_last_admin`.
- **Ended sessions** are audited as `logout` with `new_values.event = 'store_access_removed'`.
- **Tests:** `tests/auth/test_store_access.py` (unit), `tests/tenant/test_business_unit_service.py`
  and `tests/auth/test_rbac_assignment.py` (rewritten for decisions 21–23),
  `tests/auth/test_store_access_integration.py` (live), `tests/business_unit_fixtures.give_store_access`,
  and the frontend prompt contract test (store-access fields and messages).

Goal: the frontend manages **where** a staff member works (a list of stores) and **what** they
can do (tenant-level roles) independently (decisions 21–27). Asked for by the frontend team on
Nov 28, 2026. Today access comes from role rows held at stores (decisions 7 and 10).

**Data on dev3 (checked Nov 28, read-only):** 4 live staff hold tenant roles; none holds roles
at more than one store, and none holds different roles at different stores; 1 tenant has more
than one store. Collapsing store-held role rows to the root therefore widens nobody's access.
Re-run the check (11a) right before applying, and stop if any user holds different roles at
different stores.

**11a. Database script** — `sql/dev3_16_store_access.sql`, rerunnable, applied as the owner
login **with the user's OK** (it is DDL and changes role rows):
- **Table** `auth.tenant_user_business_unit`:
  - `id varchar(26)` PK, `tenant_id`, `business_unit_id`, `tenant_user_id` (FK
    `auth.tenant_user.id`);
  - composite FK `(business_unit_id, tenant_id)` → `tenant.business_unit`, as every tenant table;
  - standard columns (`is_active`, `is_deleted`, `row_version`, `created_*`, `updated_*`,
    `deleted_*`) and `CK_*_deleted` like `auth.user_role`;
  - `UQ_tenant_user_business_unit (tenant_user_id, business_unit_id) WHERE is_deleted = 0`;
  - index `(tenant_id, business_unit_id)` for "who works at this store".
- **Grant:** check that `deevo_app` can `SELECT, INSERT, UPDATE` it (mtf-schema-change skill,
  step 2); its schema-level rights on `auth` already cover it.
- **Backfill access rows** for every live staff membership: the distinct live stores where they
  hold a tenant role today, plus their `default_business_unit_id` (else `MAIN`). Set a NULL
  `default_business_unit_id` to `MAIN` while there.
- **Collapse roles to tenant level:** for each (membership, role) of a non-tenant-wide role held
  only at stores, insert one root row and soft-delete the store rows
  (`deleted_by` = the seed system user). Log every change in
  `auth.user_role_tenant_level_log` with undo SQL at the end of the file, as `dev3_12` did.
- **Pre-check** at the top: `THROW` if any staff member holds different role sets at different
  stores (the query used on Nov 28), so the collapse never widens access silently.
- Report counts: access rows added, role rows collapsed, defaults set.

**11b. Model** — `mtf/auth/models/tenant_user_business_unit.py`, `TenantUserBusinessUnit` on
`StandardColumnsMixin` (as `UserRole`), matching the dev3 DDL exactly; export it from
`mtf/auth/models/__init__.py`. If a column differs from 11a, stop and say so.

**11c. Access rules** — `BusinessUnitService` (`mtf/tenant/services/business_unit_service.py`):
- `allowed_units_for_staff(tenant_id, user_id)`:
  - **tenant admin** (decision 22): every active store **plus** the root;
  - **everyone else:** the live, active stores in their access list. No role-based or `MAIN`
    fallback any more.
- `is_tenant_admin(tenant_id, user_id)` — a live tenant-wide role held at the root. Replaces
  "any role at the root" in today's `_role_units` check; with step 11 most custom roles sit at
  the root, so that old test would let every member into "All stores".
- `resolve_login_unit`, `recheck_session_unit`, `list_open_to_staff` and `_open_to` keep their
  signatures and messages (decision 6); only the rule underneath changes.
- New `store_access_ids(tenant_id, tenant_user_id) -> list[str]` and
  `replace_store_access(membership, unit_ids, *, actor, source) -> set[str]` (returns the removed
  ids, for 11d). One place for the rules: stores only, active, in the tenant.

**11d. Staff user API** — the four create / update paths in `mtf/auth/services/tenant_user.py`
(staff API schemas `TenantUserCreate` / `TenantUserUpdate` / `TenantUserRead` in
`mtf/tenant/schemas/tenant_user.py`; system API `TenantMembershipCreate` / `Update` / `Read` in
`mtf/auth/schemas/tenant_user.py`):
- Create / update gain optional `business_unit_ids: list[str]` (26-char ULIDs, no duplicates).
- **Create:** omitted → `[default store]`. Sent → every id an active store of the tenant, and
  the default (sent or defaulted) in the list.
- **Update:** omitted → unchanged. Sent → replaces the list. Saved together with
  `default_business_unit_id` in one transaction under the membership's existing `row_version`
  check; the default must end up in the list.
- **Tenant admins:** the list is not needed (decision 22). A sent list is still stored (so it
  is right if they stop being admin) but does not limit them.
- **Read** gains `business_unit_ids` (the stored list, sorted by `sort_order`, `code`) and
  `all_business_units: bool` (true for tenant admins).
- **Removed stores:** revoke the user's live sessions at those stores in the same transaction
  (decision 26), audited like other revocations.
- **Admin → member** (membership `role` change): if their list is empty, write the default
  store, so they keep a place to log in.
- Audit: `audit_insert` / `audit_soft_delete` on `auth.tenant_user_business_unit` for each added
  or removed row, in the same transaction.
- Errors (existing prefixes, no new ones):

  | Status | Code | Message |
  |---|---|---|
  | `404` | `TENANT_BUSINESS_UNIT_NOT_FOUND` | "Business unit not found" (unknown, inactive or other tenant) |
  | `409` | `TENANT_BUSINESS_UNIT_CONFLICT` | "All stores is not a store; tenant admins have every store automatically" (root in the list) |
  | `409` | `TENANT_BUSINESS_UNIT_CONFLICT` | "A staff member needs at least one store" (empty list for a non-admin) |
  | `409` | `TENANT_BUSINESS_UNIT_CONFLICT` | "The default store must be one of the staff member's stores" |
  | `409` | `TENANT_USER_CONFLICT` | stale `row_version` (unchanged) |

**11e. Role assignment** — `mtf/auth/services/user_role.py`:
- `_assignment_unit`: no `business_unit_id` → the **root**, for every tenant role (decision 23).
  `business_unit_id` sent → that store, which must be in the user's access list (or the user a
  tenant admin): else `409 AUTH_USER_ROLE_CONFLICT`, "The staff member has no access to this
  store".
- `GET /tenant/users/{user_id}/roles` unchanged in shape; after 11a each role appears once (at
  the root) unless a store-specific row is added later.
- `DELETE /tenant/users/{user_id}/roles/{role_id}` without `?business_unit_id` revokes the root
  row; the ambiguous-`409` rule stays for the rare role held at the root and at a store.
- Last-admin and escalation rules unchanged.

**11f. Login, switch, refresh, `/auth/me`** — no request or response field changes:
- login, switch and refresh use 11c through the existing calls;
- `/auth/me.business_units` = the stores 11c allows (all active stores for tenant admins, else
  the list); `multi_store` unchanged;
- the permission resolver (`_held_in_session_unit`) is unchanged: root roles + session-store
  roles.

**11g. Stores admin (step 10)** — unchanged rules, two effects to note:
- a **new store** is open to tenant admins at once; other staff need it added to their list;
- **deactivating** a store keeps list rows; the "default store of live staff" refusal stays.
  Optional: also return how many staff have it in their list, in the `GET` (not required).

**11h. Tests**
- **Unit:** 11c rules (admin vs list, root only for admins, inactive store closed); 11d
  validation table; replace-versus-unchanged on update; default-in-list; 11e store-in-list rule.
- **Live dev3:**
  - a clerk with stores MAYFAIR + KNIGHTSBRIDGE and one custom role logs in to both and gets the
    same permissions in each; cannot log in to a third store or to "All stores";
  - an admin logs in to a store added after their account was created, and to "All stores";
  - removing KNIGHTSBRIDGE from the clerk's list ends their session there at once (next call
    `401`), and refresh there is refused;
  - assigning a role without a store holds it at the root; with a store not in the list → `409`;
  - update without `business_unit_ids` leaves the list unchanged; a stale `row_version` → `409`;
  - an admin demoted to member keeps a store to log in to;
  - audit rows for list changes.
- Existing tests that rely on decision 7 or 10 (`test_store_role_assignment_integration`,
  `test_login_store_integration`, `test_store_permissions_integration`,
  `tests/business_unit_fixtures.grant_store_role`) move to the new rules: give access through
  the list, roles at the root.
- **Contract:** auth request and response fields unchanged; frontend prompt test extended (11i).

**11i. Prompts and docs**
- `BUSINESS_UNIT_FRONTEND_PROMPT.md`: rewrite §8 (roles once per user, no store picker on
  roles) and the staff user form (multi-select of stores, default store among them; "All stores
  (admin)" read-only for tenant admins); the messages from 11d; session end when a store is
  removed. Extend `tests/tenant/test_business_unit_frontend_prompt.py`.
- `ROLE_ADMIN_FRONTEND_PROMPT.md`: the stores note in §7 points to the new model.
- `docs/framework_guide.md` §5 (login and stores) and `sql/business_unit_database_design.md`
  (new table, D16 for decisions 21–23, `dev3_16` in Step 4b).
- A host needs no code change if it mounts the routers as they are.

---

## Open items for review

| # | Question | State |
| --- | --- | --- |
| Q1 | *(Superseded by step 11: roles move back to tenant level.)* Existing custom-role assignments were migrated to root, but custom roles default to `is_tenant_wide = 0`. Leave them, move them to `MAIN`, or mark those roles tenant-wide? | ✅ **Decided Nov 26, 2026: option B — move them to a store.** `sql/dev3_12_move_custom_roles_to_store.sql` moves live staff assignments of non-tenant-wide roles from the root to the member's default store (else `MAIN`); applied to dev3: 30 moved, 0 retired, 0 left at root; portal and `tenant_admin` rows untouched. Logged in `auth.user_role_store_move_log` (undo SQL at the end of the script). Effect: those users keep their permissions at that store but can no longer log in to "All stores" |
| Q2 | Should root ("All stores") mode be offered to root-role users at login, or only through the switcher? | ✅ Built: both — typing the root code at login is allowed for root-role users |
| Q3 | Token claim name: `business_unit_id` or a short `bu`? | ✅ Built: `business_unit_id`, matching `tenant_id` / `account_id` |
| Q4 | Should tenants be able to mark custom roles tenant-wide ("all stores" roles)? | *Superseded by step 11:* every role held at the root applies in all of the user's stores; `is_tenant_wide` then only marks who is a tenant admin. Was: Open. Today only platform `tenant_admin` can be held at the root; adding `is_tenant_wide` to `TenantRoleCreate` / update is a small backend change plus a frontend prompt update |
| Q6 | Store-specific roles (different roles per store) in the UI? | Later. The API keeps the optional `business_unit_id` on role assignment (decision 23); no frontend work until a tenant needs it |
| Q5 | Enforce the store limit from step 10, with every tenant at `max_business_units = 1` today? | ✅ Decided Nov 28, 2026: **not yet** (decision 18). Revisit with billing plans: enforce on create / reactivate, editable by system users only |

**Later prompts (not in this one):** the `TenantBUMixin` read filter, store filters on reports, store-owned product tables, and the `email` schema (with its eight `email.*` triggers) and the
host's own schemas in dev3.
