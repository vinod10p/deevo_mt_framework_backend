# Prompt — Business units in `deevo_api` (the host that mounts `mtf` and `deevo_crm`)

Paste this whole file into a **chat whose workspace is `deevo_api`**.

`deevo_api` mounts the `mtf` package from `deevo_mt_framework_backend` and the CRM routers from
`deevo_crm`, and the React app calls `deevo_api`. `mtf` now has **business units** (stores): staff type a store at login, can switch
store, and their permissions follow the store. That work is finished in
`deevo_mt_framework_backend` on branch **`migration/crm`** (it includes everything from
`dev/bu`), on database **`deevo_app_dev3`**.

This prompt makes `deevo_api` run that version, together with the store-aware `deevo_crm`. The
routes come from `mtf` and `deevo_crm`, so most of the work is **installing and checking**, not
new code.

> **Update — Nov 28, 2026 (backend step 11): store access separate from roles.** A staff
> member now has an explicit **list of stores** (`auth.tenant_user_business_unit`, edited
> through `/tenant/users`) and **tenant-level roles**: a role assigned without a store is held
> at the root and applies in every one of their stores. Tenant admins reach every store and are
> the only ones who may open "All stores". If the rest of this prompt is already done, check
> only the step 11 rows in §3 and §4, the §5 test note and smoke-test steps 6–7. Database
> script `dev3_16_store_access.sql` is already applied on dev3.

> **Update — Nov 30, 2026: CRM in dev3, CRM reports filtered by store.** dev3 now has the `crm`
> schema with `business_unit_id` (`dev3_17`), and the 12 CRM report and lookup procedures show
> only the session's store, or every store when the session is at the root ("All stores")
> (`dev3_18`, **already applied**). `mtf` on `migration/crm` passes the session's
> `business_unit_id` to report procedures. **Until `deevo_api` runs that `mtf`, every CRM report
> and CRM criteria lookup fails with `REPORT_EXECUTION_FAILED`.** If the rest of this prompt is
> already done, do §1 (update `mtf`), the `open_report_connection` row in §4, and smoke-test
> step 9. The CRM code itself belongs to `deevo_crm` (its own prompt).

> **Update — Dec 1, 2026: `deevo_crm` is store-aware.** Its models write `business_unit_id`, its
> queries show only the session's store (every store at the root, read-only there), and CRM
> responses now carry `business_unit_id`, `business_unit_code` and `business_unit_name`. If the
> rest of this prompt is already done, do §1 step 3 (update `deevo_crm`), the CRM rows in §3,
> §5 and §7, and smoke-test step 10. These rules come from the `deevo_crm` prompt
> (`prompts/crm/BUSINESS_UNIT_DEEVO_CRM_PROMPT.md`); where `deevo_crm` ended up differently
> (an error code, a field name), follow `deevo_crm` and note the difference in the report.

Do **not** change `deevo_mt_framework_backend` or `deevo_crm` from here. Do **not** add proxy or
wrapper routes for the new `mtf` or CRM endpoints. If something in `mtf` or `deevo_crm` itself is
wrong, stop and say so.

Source of truth (read, don't edit):

- `../deevo_mt_framework_backend/prompts/tenant/BUSINESS_UNIT_BACKEND_PROMPT.md` (decisions)
- `../deevo_mt_framework_backend/prompts/tenant/BUSINESS_UNIT_FRONTEND_PROMPT.md` (the API the
  React app will call)
- `../deevo_mt_framework_backend/sql/business_unit_database_design.md` (tables, dev3 scripts)

---

## 0. Adapt before use

| Placeholder | Meaning | Find it in `deevo_api` |
|---|---|---|
| `{API_PREFIX}` | Prefix the `mtf` routers are mounted under | e.g. `app.include_router(mtf_auth_router, prefix="/api/v1")` → `/api/v1` |
| `{MTF_DEP}` | How `mtf` is installed | `pyproject.toml` / `requirements*.txt` (git URL, path or editable install) |
| `{CRM_DEP}` | How `deevo_crm` is installed | the same files |
| `{CRM_MOUNT}` | Where `deevo_crm`'s routers are included, and under which prefix | e.g. `app.include_router(crm_router, prefix="/api/v1/crm")` |
| `{ENV}` | Database settings | `.env` (`DEEVO_MSSQL_DATABASE` / `DB_NAME`) |

---

## 1. Use the new `mtf` and `deevo_crm`

1. Point `{MTF_DEP}` at `deevo_mt_framework_backend` branch `migration/crm` (or `main` once the
   user says it is merged), or the commit the user names. For an editable or path install, just
   make sure that checkout is on that branch.
2. Reinstall, then confirm that `mtf.tenant.services.business_unit_service` imports and that
   `mtf.rpt.execution.open_report_connection` accepts `business_unit_id`
   (`inspect.signature(open_report_connection)`). If it does not, the installed commit doesn't
   have the Nov 30 change yet: **stop and tell the user**; don't patch `mtf`.
3. **Use the new `deevo_crm`.** Point `{CRM_DEP}` at the `deevo_crm` branch or commit the user
   names (ask if unsure), and reinstall. Make sure `deevo_crm` and `deevo_api` resolve to the
   **same** `mtf` (one install, no second pinned copy inside `deevo_crm`'s dependencies):
   `pip show mtf` / `uv tree` shows one version. Then check `{CRM_MOUNT}`:
   - the routers still import and mount under the same prefix;
   - no route of `deevo_api` takes a `business_unit_id` or store code from the request for CRM
     (the store always comes from the session).

## 2. Database — **read this first**

This `mtf` needs **`deevo_app_dev3`**:

- It reads `tenant.business_unit` and writes `business_unit_id` on many tables, which only exist
  in dev3.
- On `deevo_app_dev2`, logins and most tenant writes fail.

Set `{ENV}` to `deevo_app_dev3`.

**dev3 does not have everything dev2 has yet.** These are **not** in dev3:

- the `email` and `flow` schemas (`wf` was added Dec 1, `sql/dev3_19_wf_schema.sql`; its code
  changes are in `deevo_wf`, prompt `prompts/wf/BUSINESS_UNIT_DEEVO_WF_PROMPT.md`);
- the six DeevoFlow `auth.*` tables;
- the eight `email.*` triggers.

So on dev3:

- Login, `/auth/me`, store switch, staff, roles, reports and nav work.
- CRM reports and CRM criteria lookups work, filtered by store, once `deevo_api` runs the
  `mtf` from §1.
- CRM screens (through `deevo_crm`) work, store by store, once `deevo_api` runs the
  `deevo_crm` from §1 step 3. With an older `deevo_crm`, CRM inserts fail with a `NOT NULL`
  error on `business_unit_id`.
- Anything in `deevo_api` that reads or writes the schemas above fails: mailboxes.
- Workflow screens (through `deevo_wf`) work, store by store, once `deevo_api` runs a
  `deevo_wf` updated by its prompt. With an older `deevo_wf`, workflow inserts fail with a
  `NOT NULL` error on `business_unit_id`.

**Before changing anything, list the `deevo_api` modules, routes and tests that touch those
schemas, and report them.** The database migration for them is a separate task; do not create
those tables from Python.

**Database login.** Check which login `{ENV}` connects with (`DEEVO_MSSQL_USER` / `DB_USER`):

- In dev3, the restricted login `deevo_app` now has EXECUTE on the `rpt` schema
  (`sql/dev3_15_app_login_grants.sql`, applied Nov 28, 2026). Before that, every report and
  lookup failed under it with error 229 ("The EXECUTE permission was denied").
- That script grants **only** `rpt`. dev2 granted EXECUTE on the whole database. If `deevo_api`
  calls stored procedures in its own schemas, list them. Run as `deevo_app` they fail on dev3
  until those schemas are given their own grant. Report the list; don't grant from here.
- If `{ENV}` connects as the owner login, these gaps stay hidden. Say which login is used.
- The `crm` schema already grants `deevo_app` SELECT / INSERT / UPDATE / DELETE (`dev3_17`), so
  CRM screens work under that login without another grant.

## 3. Routes the React app will call — confirm they are mounted

These live in `mtf`'s existing routers, so mounting those routers is enough. Check
`{API_PREFIX}/openapi.json`:

| Method + path | Change |
|---|---|
| `POST {API_PREFIX}/auth/login`, `POST {API_PREFIX}/auth/browser/login` | Body gains `business_unit_code` (required for tenant staff); response gains `business_unit_id`, `business_unit_code`, `business_unit_name`, `business_unit_type`, `multi_store` |
| `POST {API_PREFIX}/auth/refresh`, `POST {API_PREFIX}/auth/browser/refresh` | Same new response fields; may end the session with `401` if the store was closed or access removed |
| `POST {API_PREFIX}/auth/session/business-unit` | **New** — switch store (`{"business_unit_code": "…"}`), returns a new token pair |
| `POST {API_PREFIX}/auth/browser/session/business-unit` | **New** — browser variant (refresh token in the cookie) |
| `GET {API_PREFIX}/auth/me` | Gains `business_unit`, `multi_store`, `business_units` |
| `POST {API_PREFIX}/tenant/users`, `PATCH {API_PREFIX}/tenant/users/{user_id}` | **Step 11:** body gains `business_unit_ids` (the user's stores) next to `default_business_unit_id`; the user rows also return `business_unit_ids` and `all_business_units` |
| `POST {API_PREFIX}/tenant/users/{user_id}/roles` | Body gains optional `business_unit_id`. **Step 11:** normally left out — the role is held at the root and applies in every store the user has |
| `DELETE {API_PREFIX}/tenant/users/{user_id}/roles/{role_id}` | Gains query `?business_unit_id=` (only for a role held at one store) |

If `deevo_api` has **any of these**, update them; otherwise there is nothing to do here:

- its own login, refresh or `/me` route wrapping `mtf`'s: pass the new fields and the request
  field through, and use `mtf`'s response models rather than copies;
- a route allowlist, proxy or gateway rule for `/auth/*`: add the two switch routes;
- CORS or browser-origin settings: the browser switch route uses the same allowed origins as
  `/auth/browser/login`;
- a generated OpenAPI client or schema snapshot: regenerate it.

**CRM routes (Dec 1, from `deevo_crm`).** Check that they are still in
`{API_PREFIX}/openapi.json` at the same paths. What changed is behaviour, not paths:

| Change | What `deevo_api` checks |
|---|---|
| CRM list and detail responses gain `business_unit_id`, `business_unit_code`, `business_unit_name` | Regenerate any OpenAPI client / snapshot; response wrappers in `deevo_api` (if any) pass them through |
| Records of another store answer `404` | Nothing to change; don't turn it into `403` in a wrapper or error handler |
| At the root ("All stores") CRM writes answer `409 CRM_STORE_REQUIRED` | Error handlers keep the code and message |
| Request bodies no longer accept `business_unit_id` | Remove it from any `deevo_api` code that builds CRM requests |

## 4. Code that uses `mtf` directly — check each item

Search `deevo_api` for each name below. Change only what the search finds.

| Search for | What changed in `mtf` | What to do |
|---|---|---|
| `PermissionResolver(`, `permission_codes(`, `has_permission(`, `report_grants(` with your **own** actor object | The `Actor` protocol now needs `business_unit_id` | Pass `mtf.shared.deps.CurrentUser`, or add `business_unit_id` to the custom actor (the session's unit; `None` = root roles only) |
| `CurrentUser(` built by hand (dependency overrides, background jobs) | New optional `business_unit_id` (default `None`) | Fine for system users. For tenant staff, `None` means only roles held at the root count; pass the unit when acting in a store |
| `get_current_user` | Now also loads `business_unit_id` from the session row | Nothing; use `mtf.shared.deps.get_business_unit_id` in tenant routes that need the store |
| `utc_naive_now`, `_utc_naive_now` | Removed | Use `mtf.shared.clock.utc_now` |
| `apply_soft_delete(` | Takes a model on `StandardColumnsMixin` and calls `row.mark_deleted(by)` | Pass `mtf` model rows only, with keyword `deleted_by=` |
| `.soft_delete(`, `soft_delete_for_tenant(`, `soft_delete_for_account(`, `soft_delete_tenant(` | `deleted_by` is now **required** (was optional) on `TenantUserService`, `TenantAccountUserService`, `TenantAccountService`, `TenantAccountAddressService` and `TenantService` | Always pass the acting user id |
| `invite_token` on `TenantUser` | The plain-text column was dropped in dev3 and removed from the model. dev3 keeps `invite_token_hash`, but `mtf` does not map it | Remove the use. If `deevo_api` really needs invites, stop and report it; mapping `invite_token_hash` is an `mtf` change |
| `append_audit_log(` | New optional `business_unit_id`; defaults to the actor's unit, else the tenant root | Nothing, unless you log for a different tenant than the actor's |
| `create_access_token(` | New optional keyword `business_unit_id` | Nothing |
| `open_report_connection(` called by `deevo_api` itself (not through `mtf`'s `/reports` routes) | **Nov 30:** new keyword `business_unit_id`, put into `SESSION_CONTEXT` for the report procedures. Without it the CRM procedures throw (`REPORT_EXECUTION_FAILED`) instead of showing every store | Pass `business_unit_id=current_user.business_unit_id` |
| `SESSION_CONTEXT` / `sp_set_session_context` in `deevo_api`'s own SQL or procedures | **Nov 30:** a third key, `business_unit_id`, is set and cleared next to `tenant_id` and `user_id` | Nothing, unless `deevo_api` sets the keys itself: then set `business_unit_id` too |
| Copies of `rpt.usp_crm_*` / `rpt.usp_lookup_crm_*` (SQL files, migrations, seed scripts) | **Nov 30:** the store-aware versions live in `sql/dev3_18_crm_report_store_scope.sql` of `deevo_mt_framework_backend` | Don't redeploy an old copy: it would remove the store filter. Report any copy found |
| Direct inserts into `mtf` tables: `tenant_user`, `tenant_user_business_unit`, `tenant_account_user`, `role`, `user_role`, `role_report`, `tenant_account`, `tenant_account_address`, `tenant_setting`, `screen_field_config`, `screen_permission`, `report_definition`, `report_saved_view`, `session`, `audit_log` | dev3 rejects rows without `business_unit_id` (`NOT NULL` or a check) | Prefer `mtf` services. If you must insert, use `mtf.tenant.business_units.root_unit_id(db, tenant_id)`, or `membership_units(...)` for staff memberships, and the `Model.new(by=…)` constructor |
| `user_role` rows for **custom** roles | **Step 11:** held at the **root** and applied in every store the user can use (`dev3_16` moved existing ones back) | Assign through `POST /tenant/users/{id}/roles` without a store |
| Code that decides which stores a staff user may use (from role rows, the default store or `MAIN`) | **Step 11:** access is the user's store list, or every store for tenant admins; there is no `MAIN` fallback. `BusinessUnitService.default_store_id` was removed | Use `BusinessUnitService(db).allowed_units_for_staff(tenant_id, user_id)` or `list_open_to_staff(...)` |
| Staff memberships created outside `mtf`'s services | **Step 11:** a membership without a store-list row can't log in | Create staff through `/tenant/users` (or `TenantUserService`), which writes the list |

`deevo_api`'s **own** tables (workflow …) do **not** get `business_unit_id` in this prompt.
That is part of their dev3 migration. CRM tables and code belong to `deevo_crm`, which has its
own prompt; `deevo_api` only mounts its routers.

## 5. Tests in `deevo_api`

- Any test that logs in as **tenant staff** must send `"business_unit_code": "MAIN"`. Every new
  staff member can use `MAIN`: created without `business_unit_ids`, their list is their default
  store, which is the first store (`MAIN`).
- **Step 11:** tests that gave a member access to a store by assigning a role there must give
  the store through `business_unit_ids` on `/tenant/users` instead; a role at a store the user
  doesn't have is now `409`.
- Tests that log in as portal or system users are unchanged.
- Fixtures that create tenants: onboarding now also creates the root unit `COMPANY` and the store
  `MAIN`. Do not insert tenants by hand.
- Run the suite against dev3. Expect failures only in the modules listed in §2; report them
  separately.
- **Nov 30:** tests that run a CRM report through `/reports/crm_*/run` need a staff login at a
  store (`MAIN` holds the migrated CRM data); without a store in the session they get
  `REPORT_EXECUTION_FAILED`.
- **Dec 1:** `deevo_api` tests that create or read CRM records log in at a store, expect the
  record's `business_unit_code` in responses, and expect `404` for another store's record. The
  detailed CRM rules are tested in `deevo_crm`; here, one test per area is enough to prove the
  mount works.

## 6. Smoke test (against the running `deevo_api`)

1. `POST {API_PREFIX}/auth/login` as a tenant admin with `business_unit_code: "MAIN"` → `200`, and
   `business_unit_code` in the body is `MAIN`.
2. The same without a store → `401`, message `Store is required`.
3. `GET {API_PREFIX}/auth/me` with the token → `business_unit.code` is `MAIN` and
   `business_units` is listed.
4. `POST {API_PREFIX}/auth/session/business-unit` with `{"business_unit_code": "COMPANY"}` as the
   admin → `200` and `business_unit_type: "root"`. With `"NOPE"` → `401`,
   `You don't have access to this store`.
5. `POST {API_PREFIX}/auth/refresh` → `200` with the same store.
6. **Step 11:** as the admin, create a member with `business_unit_ids` = [MAIN] →
   `GET {API_PREFIX}/tenant/users/{id}` returns that list and `all_business_units: false`; the
   member logs in at `MAIN` (`200`) but not at `COMPANY` (`401`). The admin's own row shows
   `all_business_units: true`.
7. **Step 11:** assign the member a custom role without a store → its `business_unit_id` is the
   company (root) unit.
8. Run one report (e.g. the tenant user list) through `deevo_api` → `200` with rows, not a
   `REPORT_EXECUTION_FAILED` error.
9. **Nov 30 — CRM reports per store.** Log in as a tenant admin of tenant `lg` (ask the user for
   the login; `lg` has stores `MAIN`, `NYSTORE`, `NJ`) and run
   `POST {API_PREFIX}/reports/crm_lead_list/run` with body `{"criteria": {}}`:
   - at `MAIN` → `200`, `row_count` > 0 (the migrated leads);
   - switch to `NYSTORE` → `200`, `row_count` 0;
   - switch to `COMPANY` ("All stores") → `200`, the same rows as at `MAIN`;
   - `GET {API_PREFIX}/reports/crm_lead_list/lookups/lead_source_id`
     at `NYSTORE` → `200` with the company's values (lookups are shared).

   `REPORT_EXECUTION_FAILED` on all of them means `deevo_api` is still on an `mtf` without the
   §1 change.
10. **Dec 1 — CRM screens per store (through `{CRM_MOUNT}`).** Same `lg` admin:
    - at `NYSTORE`, create an account → `201`, `business_unit_code` is `NYSTORE`; add a contact
      and a note to it → both `NYSTORE`;
    - switch to `MAIN`: the account is not in the account list, and `GET` by its id → `404`;
    - at `MAIN`, the migrated accounts are listed with `business_unit_code` `MAIN`;
    - switch to `COMPANY`: the list shows both stores' accounts with their store; creating or
      editing an account → `409 CRM_STORE_REQUIRED`;
    - run `crm_account_list` at `NYSTORE` → only the new account;
    - clean up: switch back to `NYSTORE` and delete the account (soft delete). Report the id if
      it can't be deleted.

## 7. Report back

- the `mtf` and `deevo_crm` versions installed (one `mtf` only), the database in use and the
  login it connects with;
- the CRM mount (`{CRM_MOUNT}`) and anything changed for the CRM response fields;
- any `deevo_api` stored procedures outside `rpt` (they need their own EXECUTE grant on dev3);
- each item from §3 and §4 found, and what was changed;
- the §2 list of `deevo_api` modules that need the not-yet-migrated schemas;
- test results, with the §2 failures separated out;
- the smoke-test results, including steps 9 and 10 (row counts and stores per step);
- any `open_report_connection` calls or copies of the CRM procedures found (§4).

## 8. Out of scope

React changes (`BUSINESS_UNIT_FRONTEND_PROMPT.md`), migrating the `email` / `flow`
schemas to dev3, adding `business_unit_id` to `deevo_api`'s own tables, any change inside
`deevo_crm` (report CRM bugs to the user instead), and any change inside
`deevo_mt_framework_backend`, including the CRM report procedures and a Store column in CRM
reports.
