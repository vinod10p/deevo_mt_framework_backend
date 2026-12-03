# Prompt — Business units (stores) in `deevo_integration`

Paste this whole file into a **chat whose workspace is `deevo_integration`**.

Dec 2, 2026 · written in `deevo_mt_framework_backend`

## Who does what

| Repo | Role |
|---|---|
| `deevo_mt_framework_backend` (package `mtf`) | Generic framework: auth, tenants, **business units**, RBAC, reports, audit |
| `deevo_integration` (this repo) | Portal chat (`flow.*`), WhatsApp and SMS webhooks, MCP server lookup, integration API keys |
| `deevo_api` | The API the React app calls. It mounts `mtf`, `deevo_crm`, `deevo_wf` **and** `deevo_integration` |

A tenant (one company) now has many **business units**: one **root** unit (`bu_type = 'root'`,
code `COMPANY`, the company itself) and one or more **stores** (`bu_type = 'store'`; every tenant
has `MAIN`). Staff type a store at login and can switch store. **Portal sessions** (customers,
scope `tenant_account`) always sit at the root.

The `flow` and six `auth.*` tables of this repo already carry `business_unit_id` in the
database. This prompt makes the `deevo_integration` code write it.

**Rules for this chat**

- Change only `deevo_integration`. Do **not** edit `deevo_mt_framework_backend`, `deevo_crm`,
  `deevo_wf`, `deevo_api` or the React app. If something is missing in `mtf`, stop and report
  it (§8).
- Do **not** create or alter tables from Python, and do not run DDL. The database is done.
- Never take `business_unit_id` (or a store code) from a request body, query string or webhook.
- `deevo_integration` must not import `deevo_crm` / `deevo_wf`.

---

## 0. Adapt before use

| Placeholder | Meaning | In `deevo_integration` |
|---|---|---|
| `{CHAT_MODELS}` | Models of `flow.*` | `deevo_integration/chat/models/` (`base.py` holds the mixins) |
| `{CHANNEL_MODELS}` | Models of the six `auth.*` tables | `whatsapp/models.py`, `sms/models.py`, `shared/mcp/models.py`, `integrations/models/integration_api_key.py` |
| `{CHAT_SERVICES}` | Services that write `flow.*` | `chat/services/` (`conversation.py`, `message.py`, `orchestrator.py`, `_validators.py`), `whatsapp/services/session.py`, `sms/services/session.py` |
| `{RESOLVERS}` | Inbound number → tenant | `whatsapp/resolver.py`, `sms/resolver.py` |
| `{MTF_DEP}` | How `mtf` is installed | `pyproject.toml` |

Start by listing every model, service method and route that reads or writes one of the eight
tables. Work from that list.

---

## 1. Database — already migrated

Database **`deevo_app_dev3`** has the tables (script `sql/dev3_20_integration_schema.sql` in
`deevo_mt_framework_backend`). `deevo_app_dev2` is untouched and has **no**
`business_unit_id`; the code from this prompt only works on dev3.

### 1.1 Which unit each table belongs to (decided Dec 2, 2026)

| Table | Kind | `business_unit_id` is | Migrated rows |
|---|---|---|---|
| `flow.conversation` | **owned** | a store: portal → the tenant's **first store** (`MAIN`); WhatsApp / SMS → **the store of the number** the customer messaged | `MAIN` |
| `flow.message` | owned | **its conversation's** store | conversation's store |
| `auth.tenant_whatsapp_channel`, `auth.tenant_sms_channel` | **owned** | a store; **one business number per store** | `MAIN` |
| `auth.tenant_mcp_server` | **shared** | the **root**; one per tenant | root |
| `auth.whatsapp_customer_map`, `auth.sms_customer_map` | shared | the root (they map a phone to a customer, and customers are at the root) | root |
| `auth.integration_api_key` | shared | the root | (none in dev2) |

Every conversation belongs to a store. Customers (`tenant.tenant_account`) are shared at the
root, so a customer's conversations are all theirs, whatever the store. A customer who
messages two stores' numbers has one thread in each store.

### 1.2 What changed in the tables (compare with your models)

On **all eight** tables:

- New column `business_unit_id varchar(26) NOT NULL`, right after `tenant_id`.
- `FK_<table>_business_unit`: `(business_unit_id, tenant_id)` → `tenant.business_unit (id, tenant_id)`.

On `flow.*`:

| Constraint | Rule |
|---|---|
| `UQ_flow_conversation_id_bu_account` | `UNIQUE (id, business_unit_id, account_id)` — target of the message FK |
| `FK_flow_message_conversation` (was `FK_flow_message_conversation_id`) | `(conversation_id, business_unit_id, account_id)` → `flow.conversation (id, business_unit_id, account_id)`: a message has its conversation's store **and** customer |
| `FK_flow_conversation_account_id`, `FK_flow_message_account_id` | now `(account_id, tenant_id)` → `tenant.tenant_account (id, tenant_id)` (same tenant) |
| `CK_flow_conversation_channel` (new) | `channel IN ('portal','whatsapp','sms')` |
| `CK_flow_conversation_external_key` (new) | `portal` → `external_key IS NULL`; `whatsapp` / `sms` → `external_key IS NOT NULL` |
| `IX_flow_conversation_tenant_account`, `IX_flow_message_tenant_account` | `business_unit_id` after `tenant_id` |
| `UX_conversation_whatsapp_thread`, `UX_conversation_sms_thread` | `(tenant_id, business_unit_id, account_id, external_key)`: one open thread per **store**, customer and phone (the SMS one was missing in dev2) |

On the channel tables:

| Constraint | Rule |
|---|---|
| `UX_tenant_whatsapp_channel_store`, `UX_tenant_sms_channel_store` (replace `UX_tenant_*_channel_tenant_id`) | `(tenant_id, business_unit_id)`: one number per store |
| `UX_tenant_whatsapp_channel_number`, `UX_tenant_sms_channel_number` | unchanged: a number is unique, so it finds the tenant **and** the store |

Unchanged: column types and order, the other checks and defaults, table and schema names,
the one-per-tenant key on the MCP server. On the other `auth.*` tables the only change is the
column and its FK. dev3 also has the SMS indexes that `sql/tenant_sms_channel.sql` and
`sql/sms_customer_map.sql` declare but dev2 lacked.

The `deevo_integration/sql/*.sql` files describe dev2. Replace their contents with a pointer
to `dev3_20_integration_schema.sql`, or update them to match it; report which. Ops scripts or
docs that insert rows must now set `business_unit_id`: a **store** for a WhatsApp / SMS
channel (`MAIN` unless told otherwise; never the root), the tenant's **root** for MCP
servers, customer maps and API keys.

---

## 2. What `mtf` gives you

Install `mtf` from `deevo_mt_framework_backend` branch **`main`**, or the commit the user names.
Use these; do not copy their logic.

| Need | Use |
|---|---|
| Tenant's root unit id | `mtf.tenant.business_units.root_unit_id(db, tenant_id)` (cached per process) |
| Tenant's first store (`MAIN` today) | `mtf.tenant.business_units.first_store_id(db, tenant_id)` (portal conversations) |
| Composite FK for SQLAlchemy models | `mtf.shared.model_columns.business_unit_fk("<table>")` (names it `FK_<table>_business_unit`; string target, so it works on this repo's own `Base`) |
| Current user (portal) | `CurrentUser` from `mtf.shared.deps` — `business_unit_id` is the root for portal sessions. Don't use `get_business_unit_id` here: it requires staff scope |

---

## 3. Models

1. Add `business_unit_id: Mapped[str]` (`String(26)`, not null) after `tenant_id` on all eight
   models. For `flow.*` the cleanest place is `TenantScopedMixin` in `chat/models/base.py`
   (`Message` doesn't use it today; give it the column directly or the mixin).
2. Add `business_unit_fk("<table>")` to each model's `__table_args__` (keep the schema:
   `{"schema": "flow"}` / `{"schema": "auth"}`).
3. If the `Conversation` ↔ `Message` relationship needs explicit join columns after the FK
   change, keep it joining on `conversation_id` only (`primaryjoin` / `foreign_keys`); don't
   map the composite FK unless the relationship requires it.
4. Don't add columns the tables don't have.

---

## 4. Reading

### 4.1 Portal chat (`/conversations`, messages, search)

Portal users are customers at the root. They keep seeing **all of their own** conversations,
whatever the store: filters stay `tenant_id` + `account_id` (+ `is_deleted = 0`). Do **not** add
a store filter to portal reads, and do not use the session's unit (the root) as a filter —
it would hide every conversation.

### 4.2 Webhooks (WhatsApp, SMS)

- **Number → tenant and store.** In `{RESOLVERS}`, the lookup by the Twilio `To` number
  returns the channel's `tenant_id` **and** `business_unit_id`. Add `business_unit_id` to
  `WhatsappInboundContext` / `SmsInboundContext`, and replace
  `get_tenant_id_for_*_number` with one lookup that returns both. The number is unique, so
  there is one row.
- **Customer map**: unchanged, by tenant and phone (maps are at the root).
- **Open-thread lookup** (`_find_open_whatsapp_conversation`, `_find_open_sms_conversation`):
  add `Conversation.business_unit_id == ctx.business_unit_id`. The legacy title-keyed
  fallback gets the same filter, so it only upgrades a thread in the number's store.
- **Outbound replies** already go from `ctx.business_number`, the store's number. No change.

### 4.3 Other lookups (MCP server, API keys)

Root (shared) data read by tenant or key hash. No change; don't add `business_unit_id` filters.

### 4.4 Staff

No route in this repo shows conversations to staff today. If you find one, list it in your
report (§8) instead of changing it: staff reads of `flow.*` need the store filter
(`business_unit_id = session store`; every store when the session is at the root), as in
`deevo_crm` / `deevo_wf`.

---

## 5. Writing

| Action | `business_unit_id` |
|---|---|
| Create a portal conversation | `first_store_id(db, tenant_id)` — **not** the session's unit (portal sessions are at the root) |
| Create a WhatsApp / SMS conversation | the **channel's** `business_unit_id` (from the inbound context) |
| Append a message (user, assistant, tool, tool_use — portal, stream, webhook agent run) | **its conversation's** `business_unit_id` |
| Update / close / soft-delete a conversation, or upgrade a legacy WhatsApp thread | never change `business_unit_id` |
| Insert a WhatsApp / SMS channel (no Python writer today) | a store, never the root |
| Insert MCP server, customer map, API key (no Python writer today) | `root_unit_id(db, tenant_id)` |

Do it once, not at every call site:

- `ConversationService.create` takes `business_unit_id` as a keyword argument (not from
  `ConversationCreate`). The portal route passes `first_store_id(db, tenant_id)`;
  `get_or_create_whatsapp_conversation` / `get_or_create_sms_conversation` take it from the
  inbound context and pass it on.
- `MessageService.append` takes the unit from the conversation. Prefer passing the loaded
  `Conversation` (the routes and `run_agent` already call `require_conversation`) over a second
  lookup per message; `_persist_new_messages` appends many rows per turn.

Never accept `business_unit_id` in request schemas. Add it to `ConversationRead` and
`MessageRead` (response only).

A message whose unit, account or tenant doesn't match its conversation hits
`FK_flow_message_conversation` (error 547). That is a code bug, not a user error: let it
surface as `500` in tests rather than masking it.

---

## 6. Tests

- Run against **`deevo_app_dev3`**. Portal logins work as before (sessions at the root).
- Tenants `lg` (`MAIN`, `NYSTORE`, `NJ`) and `amipi` (`MAIN`) have migrated conversations; all
  are at `MAIN`. Or create a test tenant through `mtf` onboarding (`COMPANY` + `MAIN`) and add
  a store through `POST /tenant/business-units`. Don't insert units by hand.

Cover at least:

1. Portal: create a conversation → its unit equals `first_store_id(db, tenant_id)` (`MAIN`);
   its messages (send and stream, including tool rows) have the same unit.
2. Portal: list / get / search still return the account's conversations and messages
   (migrated ones included), with `business_unit_id` in the response.
3. WhatsApp and SMS inbound (`handle_inbound_text` with a resolved context, MCP mocked): the
   resolver returns the number's store; a new thread lands in that store, the next message
   reuses it, messages have its unit; a legacy title-keyed thread is upgraded without
   changing its unit.
4. Per store: give `lg` a second number at `NYSTORE` (test rows, rolled back or deleted).
   The same customer phone messaging the `MAIN` number and the `NYSTORE` number gets two
   threads, one per store, and neither lookup returns the other store's thread.
5. Request bodies containing `business_unit_id` cannot move a conversation (ignored or
   rejected).
6. Unit tests (`-m no_db`) still pass; update mocks that build model rows and inbound contexts.

---

## 7. Frontend notes (write them, don't change the React app)

- New response field `business_unit_id` on conversations and messages. The portal does not
  need to show it.
- No route, request shape or error changed otherwise.
- A customer can now see two WhatsApp (or SMS) threads with the same title when they message
  two stores' numbers. If that matters, the portal can show the store; say so in the notes.

---

## 8. Report back

1. The list from §0.
2. What changed per model / service / route.
3. Anything `mtf` is missing for this work. Describe it; don't work around it.
4. What you did with `deevo_integration/sql/*.sql` and any seed / ops scripts (§1.2).
5. Any staff-facing reads of `flow.*` you found (§4.4).
6. Test results on dev3.
7. The frontend notes from §7.
8. Open questions (below) where the code forced a choice.

## 9. Open questions (ask the user; don't decide alone)

| # | Question | Default used by this prompt |
|---|---|---|
| Q1 | Should a conversation go to the customer's "home" store instead of the first store? Customers have no store today (they are at the root) | Tenant's first store (`MAIN`) |
| Q2 | WhatsApp / SMS thread titles are the customer's phone. With one thread per store, should the title include the store? | Unchanged title |
| Q3 | `ConversationCreate` accepts `channel` and `external_key` from the portal body. Should portal creates be limited to `channel = 'portal'`? | Unchanged (the new database check rejects `whatsapp` / `sms` without `external_key`) |
| Q4 | When staff get a conversation inbox, is it per store (owned) as for CRM? | Yes, when built |

## 10. Out of scope

Database changes, `deevo_mt_framework_backend`, `deevo_crm`, `deevo_wf`, `deevo_api` mounting
(unchanged: same routers), the React app, the MCP server (`deevoflow_mcp_server`) and the
`email` schema.
