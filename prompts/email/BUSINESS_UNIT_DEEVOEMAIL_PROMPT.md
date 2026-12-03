# Prompt — `deevoemail` owns mailboxes, with business units (stores)

Paste this whole file into a **chat whose workspace is `deevoemail`**.

Dec 2, 2026 · written in `deevo_mt_framework_backend`

## Who does what

| Repo | Role |
|---|---|
| `deevo_mt_framework_backend` (package `mtf`) | Generic framework: auth, tenants, **business units**, RBAC, reports, audit. Today it also holds the mailbox admin and Microsoft sign-in routes; they move to `deevoemail` (this prompt) |
| `deevoemail` (this repo) | Microsoft Graph mail sync: the worker, and the models of all eight `email.*` tables. After this prompt, also the mailbox admin and Microsoft sign-in routes |
| `deevo_api` | The API the React apps call. It mounts `mtf`, `deevo_crm`, `deevo_wf`, `deevo_integration` and, after this work, `deevoemail` |

A tenant (one company) has many **business units**: one **root** unit (`bu_type = 'root'`, code
`COMPANY`) and one or more **stores** (`bu_type = 'store'`; every tenant has `MAIN`).
**Mailboxes belong to a store** (decided Dec 2, 2026). Everything synced from a mailbox lives
in the mailbox's store.

**Why the move:** mailboxes are a product feature, not framework. Two repos model the same
tables today and already disagree (the `mtf` `MailboxCredential` defaults `auth_mode` to
`delegated` and `credential_status` to `active`; the database defaults are `application` and
`pending`), and two repos refresh Microsoft tokens. After this work there is one owner: this repo.

**Rules for this chat**

- Change only `deevoemail`. Do **not** edit `deevo_mt_framework_backend`, `deevo_api` or the
  React apps; §7 lists what they do after you. If something is missing in `mtf`, stop and report
  it (§10).
- Do **not** create or alter tables from Python, and do not run DDL. The database is done.
- `business_unit_id` comes from the session, the parent row, or (§3.3 only) a validated store
  id in a system admin's create request — never from anything else.
- Keep the route paths, error codes and settings names below exactly: the admin app and the
  redirect URL registered with Microsoft must not change.

---

## 0. Adapt before use

| Placeholder | Meaning | In `deevoemail` |
|---|---|---|
| `{PKG}` | Import package | `app/` today; renamed to `deevoemail/` (§2.1) |
| `{MODELS}` | Models of the eight tables | `app/models/` (`base.py` holds `AuditMixin`) |
| `{WORKER_WRITES}` | Code that inserts rows | `services/inbox_sync_service.py` (`Folder`, `Message`), `services/attachment_sync_service.py` (`Attachment`), `db/repositories/sync_state_repo.py` (`SyncState`) |
| `{MTF_MAILBOX}` | What moves from `mtf` (read it there, don't edit it) | `mtf/tenant/services/mailbox_service.py`, `mtf/tenant/models/mailbox*.py`, `mtf/tenant/schemas/mailbox.py`, the six mailbox routes in `mtf/tenant/api/tenant.py`, the Microsoft settings in `mtf/shared/config.py`, `tests/tenant/test_mailbox_oauth.py`, the mailbox tests in `tests/tenant/test_mutation_audit.py` and `tests/audit/test_wired_writes.py` |

Start by listing every model, repository, service and script that reads or writes one of the
eight tables, here and in `{MTF_MAILBOX}`. Work from that list.

---

## 1. Database — already migrated

Database **`deevo_app_dev3`** has the tables (script `sql/dev3_21_email_schema.sql` in
`deevo_mt_framework_backend`). `deevo_app_dev2` is untouched and has **no** `business_unit_id`;
the code from this prompt only works on dev3.

### 1.1 Which unit each table belongs to

| Table | Kind | `business_unit_id` is | Migrated rows |
|---|---|---|---|
| `email.mailbox` | **owned** | a **store** | `MAIN` (`diaspark` 1,322 messages, `amipi` 14) |
| `email.mailbox_credential`, `email.folder`, `email.message`, `email.sync_state` | owned | **their mailbox's** store | mailbox's store |
| `email.recipient`, `email.attachment` | owned | **their message's** store | message's store |
| `email.address` | **shared** | the tenant's **root** (one address book per tenant) | root (none in dev2) |

### 1.2 What changed (compare with your models)

On **all eight** tables:

- New column `business_unit_id varchar(26) NOT NULL`, right after `tenant_id`.
- `FK_email_<table>_business_unit`: `(business_unit_id, tenant_id)` → `tenant.business_unit (id, tenant_id)`.

| Constraint | Rule |
|---|---|
| `UQ_email_mailbox_id_bu`, `UQ_email_message_id_bu` | `UNIQUE (id, business_unit_id)` — targets of the FKs below |
| `FK_email_{mailbox_credential,folder,message,sync_state}_mailbox` | `(mailbox_id, business_unit_id)` → `email.mailbox (id, business_unit_id)`: same store as the mailbox |
| `FK_email_{recipient,attachment}_message` | `(message_id, business_unit_id)` → `email.message (id, business_unit_id)`: same store as the message |
| `IX_email_mailbox_tenant_active` | `(tenant_id, business_unit_id, is_active)` |
| `IX_email_message_tenant_active_received` | `(tenant_id, business_unit_id, received_at DESC)` |
| `IX_email_mailbox_credential_mailbox_active2` | dropped (duplicate of `…_mailbox_active`) |

Unchanged: column types and order, computed `normalized_email`, checks, defaults, `row_version`,
the `updated_at` triggers, the other keys (a mailbox address is still unique **per tenant**),
and the single-column FKs to `email.folder` and `email.address`.

Audit ids (`created_by` / `updated_by`) on the migrated diaspark rows are now the system user
`01HYSTEM00000000000000000`: their dev2 user does not exist in dev3.

A row whose unit differs from its mailbox's / message's fails with error **547**. That is a code
bug; let it surface in tests.

---

## 2. Package shape

### 2.1 Make it mountable

1. Rename the import package `app` → `deevoemail` (`app` collides with every other service).
   Update imports, `pyproject.toml` (`include = ["deevoemail*"]`), the Dockerfile, compose,
   README commands (`python -m deevoemail.worker`, `uvicorn deevoemail.main:app`) and scripts.
2. Depend on `mtf`: `deevo-mt-framework-backend` from `../deevo_mt_framework_backend`
   (editable, as `deevo_api` does), branch **`main`** or the commit the user names.
3. Add `deevoemail/module.py` with `routers() -> list[tuple[str, APIRouter]]`, like
   `deevo_integration/module.py`. It returns the mailbox admin router (§3) for `deevo_api` to mount.
4. Keep `deevoemail.main:app` (standalone) and the worker; they may mount the same router for
   local tests.

### 2.2 One set of models

`{MODELS}` are the only models of these tables. In each:

- Add `business_unit_id: str` (`String(26)`, required) after `tenant_id` on all eight.
- Fix defaults to match the database: `MailboxCredential.auth_mode` `'application'`,
  `credential_status` `'pending'`; `Message.graph_id_type` `'immutable'` (the code passes the
  configured value anyway).
- Don't add columns the tables don't have. Don't map `normalized_email` as writable.
- Routes mounted in `deevo_api` use `mtf`'s sync SQLAlchemy session (`mtf.shared.deps.get_db`).
  SQLModel table models work with it; don't build a second engine for the routes.

---

## 3. Take over the mailbox admin routes from `mtf`

### 3.1 Routes (same paths, scope, codes)

Mounted at prefix `/api/v1/tenant` (same as today):

| Method | Path | Scope | Behaviour to keep |
|---|---|---|---|
| GET | `/{tenant_id}/mailboxes` | `system` | List live mailboxes, newest first, `skip` / `limit` |
| POST | `/{tenant_id}/mailboxes` | `system` | Create, `201`, audited insert |
| PATCH | `/{tenant_id}/mailboxes/{mailbox_id}` | `system` | `display_name`, `mailbox_type`, `is_active`; audited; `404 MAILBOX_NOT_FOUND` |
| DELETE | `/{tenant_id}/mailboxes/{mailbox_id}` | `system` | Soft delete, `204`, audited; `404 MAILBOX_NOT_FOUND` |
| GET | `/{tenant_id}/mailboxes/{mailbox_id}/authorize` | `system` | JSON `{authorization_url}` with the signed `state`; `404` for an unknown mailbox |
| GET | `/mailboxes/callback` | none (Microsoft redirect) | Verify `state`, exchange `code`, check the tokens open this mailbox, save the credential, redirect to the success URL; every failure is the generic `400 MAILBOX_OAUTH` and never redirects |

`deevo_api` also serves the callback at `/api/v1/mailboxes/callback` (it must equal
`DEEVO_MICROSOFT_REDIRECT_URI`). Export the callback handler so `deevo_api` can keep that alias.

Use from `mtf` (don't copy): `require_scope`, `CurrentUser`, `get_db` (`mtf.shared.deps`), `get_audit_source` (`mtf.audit.api.deps`),
`audit_insert` / `audit_update` / `audit_soft_delete` / `row_snapshot` (schema `email`),
`bad_request` / `not_found`, `utc_now`, and the signed-state helpers
`mtf.shared.security.create_mailbox_oauth_state` / `decode_mailbox_oauth_state` (they use the
JWT secret, so they stay in `mtf` for now).

### 3.2 Settings and token refresh

- Read the same environment names `mtf` reads today: `DEEVO_MICROSOFT_CLIENT_ID`,
  `DEEVO_MICROSOFT_CLIENT_SECRET`, `DEEVO_MICROSOFT_AUTHORITY`, `DEEVO_MICROSOFT_REDIRECT_URI`,
  `DEEVO_MAILBOX_OAUTH_SUCCESS_URL` (with their unprefixed aliases), and keep the production
  check that the success URL is `https://`. Reconcile with the worker's `MICROSOFT_*` settings
  so one value serves both; report what you chose.
- **One** token refresh: the worker's `CredentialService` and `mtf`'s
  `MailboxService.get_valid_access_token` do the same job. Keep one implementation and use it
  from both the routes and the worker. Keep `mtf`'s rules: a failed refresh is recorded on the
  credential and reported generically (`MAILBOX_TOKEN`), a non-rotated refresh token is kept.

### 3.3 Stores

| Action | `business_unit_id` |
|---|---|
| Create a mailbox | the store in the request's optional `business_unit_id`, checked with `mtf.tenant.services.business_unit_service.BusinessUnitService(db).require_default_store(tenant_id, unit_id)` (active store of that tenant, not the root); when omitted, `mtf.tenant.business_units.first_store_id(db, tenant_id)` (`MAIN`) |
| Update / delete a mailbox | never changes `business_unit_id` (`MailboxUpdate` has no such field) |
| Save a credential (OAuth callback) | the mailbox's `business_unit_id` |

The create body is the one place a unit id is accepted: these routes are for **system** admins,
whose sessions have no store. Add `business_unit_id` to `MailboxRead`. List stays per tenant
(every store); add an optional `business_unit_id` query filter only if it is trivial.

---

## 4. Worker

| Row | `business_unit_id` |
|---|---|
| `Folder`, `Message`, `SyncState` | the **mailbox's** (`mailbox.business_unit_id`) |
| `Attachment`, `Recipient` | the **message's** |
| `Address` (when the worker starts writing it) | `mtf.tenant.business_units.root_unit_id(db, tenant_id)` |
| Updates of any of these | never change `business_unit_id` |

Do it where the row is built, from the parent object already in hand: `_ensure_inbox_folder`
and `_apply_one_message` have the `Mailbox`; `sync_attachments_for_message` has the `Message`;
change `SyncStateRepository.get_or_create_folder_messages` to take the `Mailbox` (or its unit)
instead of loose ids. Lookups by mailbox / message / graph id stay as they are: the ids already
pin the store.

The worker syncs every store's mailboxes in one loop, as today. It has no session, so `mtf`'s
`root_unit_id` needs the worker's sync session; if that does not fit, report it.

---

## 5. Reading

No route in this repo lists mail to staff yet (`api/v1/messages.py` and `sync.py` are empty).
When one is built it is per store, as in `deevo_crm`: `business_unit_id` = session store; every
store when the session is at the root (`mtf` helpers in `mtf.shared.deps`). Don't build it now.

---

## 6. Tests

Run against **`deevo_app_dev3`**. Tenants `diaspark` and `amipi` have `MAIN` mailboxes; `lg`
has stores `MAIN`, `NYSTORE`, `NJ`. Create test units through `mtf`, not by hand.

1. The `mtf` mailbox tests, ported here and passing: `tests/tenant/test_mailbox_oauth.py` and
   the mailbox cases in `test_mutation_audit.py` / `test_wired_writes.py`.
2. Create without a store → `MAIN`; with `NYSTORE` → `NYSTORE`; with the root, another
   tenant's store or a deleted store → rejected; PATCH can't move it.
3. OAuth callback saves the credential in the mailbox's store.
4. Worker tick (Graph mocked) on a `NYSTORE` mailbox: folder, messages, attachments and sync
   state are all at `NYSTORE`.
5. Existing unit tests (sqlite) still pass; update fixtures that build rows.
6. `deevoemail.module.routers()` mounted in a test app serves all six routes at the paths in §3.1.

---

## 7. Cutover (other repos, after you — write it in your report, don't do it)

Both `mtf` and `deevoemail` would serve `/api/v1/tenant/{tenant_id}/mailboxes…`, and FastAPI
uses the first match. So the switch is **one** change across two repos:

1. `deevo_api`: depend on `deevoemail`, mount `deevoemail.module.routers()`, point the
   `/api/v1/mailboxes/callback` alias at `deevoemail`'s handler.
2. `deevo_mt_framework_backend`, in the same release: remove `{MTF_MAILBOX}` (routes, service,
   models, schemas, settings, tests) and decide whether the signed-state helpers stay as generic
   helpers.

Until then `deevoemail`'s router is tested on its own test app only.

---

## 8. Frontend notes (write them, don't change the apps)

- `deevo_admin` mailbox form: optional **Store** (`business_unit_id`; default `MAIN`). The
  stores come from the existing business unit API.
- `MailboxRead` has `business_unit_id`. Routes, other fields and errors unchanged.

---

## 9. Out of scope

Database changes; edits to `mtf`, `deevo_api` or the React apps; a staff mail inbox; moving a
mailbox (and its synced rows) to another store.

## 10. Report back

1. The list from §0.
2. What changed per model / repository / service / route, and the package rename.
3. Settings: the final names and how the worker and routes share them (§3.2).
4. Which token refresh you kept and what you removed.
5. Anything `mtf` is missing (describe it; don't work around it).
6. Test results on dev3.
7. The cutover steps (§7) as concrete tasks for `deevo_api` and `deevo_mt_framework_backend`.
8. Frontend notes (§8).
9. Open questions (below) where the code forced a choice.

## 11. Open questions (ask the user; don't decide alone)

| # | Question | Default used by this prompt |
|---|---|---|
| Q1 | Should tenant admins (not only system admins) manage their own store's mailboxes? | No: system scope only, as today |
| Q2 | Can a mailbox move to another store (its folders, messages and attachments with it)? | No |
| Q3 | Should one mailbox address be allowed in two stores? | No: unique per tenant (database key) |
| Q4 | When a staff inbox is built, does a tenant admin at the root see every store's mail? | Yes, as for CRM |
