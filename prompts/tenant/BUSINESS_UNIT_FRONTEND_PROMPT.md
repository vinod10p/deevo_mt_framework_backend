# Prompt — Business units (stores) in the React app

Paste this whole file into a **chat whose workspace is the frontend repo** (the staff app).

A tenant (company) now has **business units**: one root unit, "All stores" (code `COMPANY` by
default), and one or more **stores** (the first is `MAIN`). Staff log in to one store, can switch
store inside the app, and their permissions follow the store. The backend is finished in
`deevo_mt_framework_backend` (branch `dev/bu`); this file is the frontend contract.

Do **not** implement this from `deevo_mt_framework_backend`. Do **not** change the backend.
Adapt §0 to this repo's folder names. Keep the API facts (§3–§9) unchanged.

> **Update — Nov 28, 2026 (later): store access separate from roles.** A staff member now has
> an explicit **list of stores** (where they can log in) and **tenant-level roles** (what they
> can do, the same in every one of their stores). If §1–§9 are already built, implement only:
> - **§8** (rewritten): roles without a store picker, and the **Stores** field on the user form;
> - the **§6 note**: removing a store from a user ends their session there at once;
> - the **new §10 acceptance items** (the last five).
>
> Tenant admins reach every store automatically, including new ones, and are the only users
> who can open "All stores". The login, switch, refresh and `/auth/me` fields are unchanged.

> **Update — Nov 28, 2026: stores admin** (earlier the same day). §9, the Settings → Stores
> screen, and its four §10 acceptance items. The default store on the staff user form and the
> store names in role assignment it introduced are now part of the rewritten §8 above.
>
> **Backend database note (no React change).** dev3 now grants the backend's database login
> the right to run report procedures (`dev3_15`). If reports or lookups returned a server
> error (`REPORT_EXECUTION_FAILED`) before, that was this; don't work around it in the app.

Backend source of truth:

- `../deevo_mt_framework_backend/mtf/auth/schemas/session.py` (`LoginRequest`,
  `AccessTokenResponse`, `BusinessUnitSwitchRequest`)
- `../deevo_mt_framework_backend/mtf/auth/api/session.py` (login, refresh, switch, `/me`)
- `../deevo_mt_framework_backend/mtf/auth/schemas/user.py` (`UserMeRead`, `MeBusinessUnitRead`)
- `../deevo_mt_framework_backend/mtf/auth/schemas/user_role.py` (`UserRoleCreate`)
- `../deevo_mt_framework_backend/mtf/tenant/api/tenant_business_unit.py` (stores admin routes)
- `../deevo_mt_framework_backend/mtf/tenant/schemas/business_unit.py` (`BusinessUnitCreate`,
  `BusinessUnitUpdate`, `BusinessUnitRead`)
- `../deevo_mt_framework_backend/mtf/tenant/schemas/tenant_user.py` (`TenantUserCreate` /
  `TenantUserUpdate` / `TenantUserRead`: `business_unit_ids`, `default_business_unit_id`,
  `all_business_units`)
- `../deevo_mt_framework_backend/mtf/auth/services/store_access.py` (store list rules and
  messages)
- `../deevo_mt_framework_backend/prompts/tenant/BUSINESS_UNIT_BACKEND_PROMPT.md` (decisions)

If OpenAPI does not show `business_unit_code` on the login body, stop: the backend is not
deployed yet. Do not mock it.

---

## 0. Adapt before use

| Placeholder | Meaning | Example |
|---|---|---|
| `{API_BASE}` | Origin + prefix where `mtf.auth` / `mtf.tenant` are mounted | `http://localhost:8010/api/v1` |
| HTTP client | Authenticated client (Bearer + refresh interceptor) | `src/lib/api.ts` |
| Auth store | Where tokens, user and tenant live | `useAuthStore()` |
| Login page | Existing Company / Email / Password screen | `src/features/auth/LoginPage.tsx` |
| App header | Top bar that shows the user menu | `src/components/AppHeader.tsx` |
| User page | Staff user detail with the role assignment block | the page that lists `/tenant/users/{id}/roles` |
| Stores page | New Settings child for the stores admin screen (§9) | `src/features/settings/stores/` at `/settings/stores` |
| UI kit | App components | lucide-react + shadcn + TanStack Query + Zod |

Use the login / refresh family the app **already** uses: either the token endpoints
(`/auth/login`, `/auth/refresh`) or the browser endpoints (`/auth/browser/login`,
`/auth/browser/refresh`, refresh token in an HttpOnly cookie). Use the matching switch endpoint
in §5.

---

## 1. Product rules (never violate)

1. **Store is a typed text field.** Login shows Company, **Store**, Email, Password — all plain
   text inputs. No dropdown, no autocomplete, no lookup of stores before login.
2. **Remember the store per device and per company.** Prefill Store with the last store this
   device used for the typed Company. Save it only after a successful staff login or switch.
3. **The backend decides whether a store is needed.** Staff must send one; portal and system
   users don't (the backend ignores it). So do **not** block submit on an empty Store; show the
   server message instead (§4).
4. **The session's store comes from the server**, never from your own state: use the login /
   refresh / switch response and `GET /auth/me`. Never send `business_unit_id` or `tenant_id`
   to the switch endpoint.
5. **Permissions change with the store.** After a switch, refetch `/auth/me` and every query
   that depends on permissions or tenant data before showing the new store's screens.
6. **A refused switch is not an expired session.** The switch endpoint answers **401** with
   "You don't have access to this store". Show that message and stay logged in at the current
   store. The refresh-and-retry / logout interceptor must **not** handle a 401 from the switch
   endpoint that carries this message (an expired-token 401 there is handled as usual).
7. **Hide store UI for single-store companies.** When `multi_store` is `false`, hide the header
   store badge and the switcher. The login Store field stays (staff still type `MAIN`; the
   remembered value fills it in).
8. **Do not invent store codes.** Never default the Store field to `MAIN` in code; only the
   remembered value prefills it.

---

## 2. Screens and flows

| Where | What changes |
|---|---|
| Login page | New **Store** field between Company and Email; prefilled per device; field-level error messages |
| Auth store | Keeps `businessUnit` (`id`, `code`, `name`, `type`) and `multiStore` from login / refresh / switch |
| App header | Store badge (name; "All stores" for the root) + switcher menu when `multiStore` |
| User page → details | **Stores** multi-select and **Default store** (one of them); "All stores (admin)" for tenant admins (§8) |
| User page → roles | Assign roles once; they apply in every store the user has (§8) |
| Settings → **Stores** (admin) | List, add and edit the company's stores; deactivate / reactivate (§9) |

---

## 3. Login

`POST {API_BASE}/auth/login` (or `/auth/browser/login`). Body — today's fields plus one:

```json
{
  "email": "jane@london-jeweler.com",
  "password": "…",
  "tenant_id": "01J…",
  "created_from": "web",
  "business_unit_code": "MAYFAIR"
}
```

- `business_unit_code`: string, **max 30** chars. Send exactly what the user typed; the backend
  trims it and ignores case (`" mayfair "` works). Omit or send `""` when blank.
- Keep resolving Company → `tenant_id` the way the app does today.

New fields in the response (token **and** browser shapes):

| Field | Type | Notes |
|---|---|---|
| `business_unit_id` | `string \| null` | Session's unit. Portal users: the company root. System users: `null` |
| `business_unit_code` | `string \| null` | Canonical code (e.g. `MAYFAIR`) — save this one, not the typed text |
| `business_unit_name` | `string \| null` | Show in the header |
| `business_unit_type` | `"root" \| "store" \| null` | `root` = "All stores" mode |
| `multi_store` | `boolean` | Company has more than one active store |

The access token also carries a `business_unit_id` claim. Do not read it; use the fields above.

On success for a staff user (`user_scope === "tenant"`), save `business_unit_code` as the
remembered store for this Company on this device (§7).

---

## 4. Login errors

All are `401` with `detail.code === "AUTH_UNAUTHORIZED"`; branch on `detail.message`:

| `detail.message` | Show it on | Meaning |
|---|---|---|
| `Store is required` | Store field | Staff user left Store empty |
| `You don't have access to this store` | Store field | Unknown store, closed store, another company's store, or a store the user may not use — the backend deliberately does not say which |
| `Invalid email or password` | Form (as today) | Wrong credentials |
| anything else | Form (as today) | Existing handling |

A wrong store does **not** count toward the login lockout, so the user can simply retry.

---

## 5. Header store badge and switcher

Data: `GET {API_BASE}/auth/me` now also returns:

```json
{
  "business_unit": { "id": "01J…", "code": "MAYFAIR", "name": "Mayfair", "bu_type": "store" },
  "multi_store": true,
  "business_units": [
    { "id": "01J…", "code": "COMPANY", "name": "Acme Retail", "bu_type": "root" },
    { "id": "01J…", "code": "MAIN", "name": "Main Store", "bu_type": "store" },
    { "id": "01J…", "code": "MAYFAIR", "name": "Mayfair", "bu_type": "store" }
  ]
}
```

- `business_units` is exactly the list the user may switch to, already sorted: the user's
  stores, or every active store for a tenant admin. The root (`bu_type === "root"`) appears
  only for tenant admins ("All stores"). Portal users get `[]`.
- Badge: `business_unit.name`; for `bu_type === "root"` show **"All stores"** with a read-only
  hint ("Viewing all stores — read-only for store data").
- Switcher: hidden when `multi_store` is false or `business_units.length < 2`. Mark the current
  one. Label the root item "All stores".

Switch request — send the **code** of the chosen item:

| App uses | Endpoint | Response |
|---|---|---|
| Token endpoints | `POST {API_BASE}/auth/session/business-unit` | Same body as `/auth/refresh`: new `access_token` **and** new `refresh_token` + the §3 fields |
| Browser endpoints | `POST {API_BASE}/auth/browser/session/business-unit` | Browser shape (`session_id`, `access_token`, §3 fields); new refresh token is set in the cookie |

```json
{ "business_unit_code": "MAYFAIR" }
```

Send it with the current Bearer access token (the browser variant also needs the app's
`Origin`, as the other browser endpoints do).

On **200**:
1. Replace the access token (and the refresh token for the token family). The old access token
   stops working immediately.
2. Update the auth store's `businessUnit` / `multiStore` from the response.
3. Save the new `business_unit_code` as the remembered store (§7).
4. Reset tenant data: `queryClient.invalidateQueries()` (or `resetQueries`) and refetch
   `/auth/me` — permissions, menus and reports may differ in the new store. Navigate to the
   app home if the current page is no longer allowed.

On **401 "You don't have access to this store"**: toast the message, keep everything as it is.
In the 401 refresh/logout interceptor, skip responses from the switch endpoint whose
`detail.message` is that text (match URL **and** message), so a refused switch never logs the
user out while an expired token there still refreshes as usual.

Only staff may call it: portal and system users get `403 AUTH_FORBIDDEN` — never show them the
switcher.

---

## 6. Refresh

`/auth/refresh` and `/auth/browser/refresh` return the same §3 fields; update the auth store
from them on every refresh.

If the store was closed, or the user was removed from it, refresh ends the session:
`401 "Invalid refresh token"`. Removing a store from a user's **Stores** (§8) ends their
session at that store at once, so their next request gets a `401` and the normal
refresh-then-login flow runs. Handle it like any refresh failure (go to login). The Store
field will be prefilled with the old store; the user types another one.

---

## 7. Remembered store

- Key: `deevo.store.{companyKey}` in `localStorage`, where `companyKey` is the Company value the
  login page resolves (subdomain), lower-cased. One entry per company.
- Value: the canonical `business_unit_code` from the last successful **staff** login or switch.
  Do not save on failure, for portal users, or for system users.
- Prefill: when the Company field changes to a known company, fill Store from this key if the
  user has not typed in Store yet.
- Never store tokens or ids here — only the code.

---

## 8. Stores and roles on the staff user page

A staff member's **stores** decide where they can log in and switch to. Their **roles** decide
what they can do, and apply the same in every one of their stores. The two are edited apart.

### Stores (user details form)

`POST {API_BASE}/tenant/users` and `PATCH {API_BASE}/tenant/users/{user_id}` accept:

| Field | Meaning |
|---|---|
| `business_unit_ids` | The user's stores (ids). **Create:** omitted → only the default store. **Edit:** omitted → unchanged; sent → replaces the list |
| `default_business_unit_id` | The store they start at; must be one of `business_unit_ids` |

Save both in the same `PATCH` as the other user fields, with the user row's `row_version`.

The user rows (`GET {API_BASE}/tenant/users[/{user_id}]`) return:
- `business_unit_ids`: the stored list, in store order;
- `all_business_units`: `true` for **tenant admins**, who reach every store (also new ones) and
  "All stores" regardless of the list.

Form:
- **Stores:** a multi-select of **active stores** (never "All stores"). For a user with
  `all_business_units: true` show a read-only **"All stores (admin)"** instead of the select.
- **Default store:** a single select limited to the chosen stores. If the admin removes the
  default from Stores, clear Default store and ask for a new one.
- Store names: `GET {API_BASE}/tenant/business-units` (admins with §9), which includes inactive
  stores; mark those "(inactive)". Otherwise `/auth/me` → `business_units`.
- Removing a store ends the user's live session at that store immediately (§6). A short note
  under the field is enough: "Removing a store signs the user out of it."

Example — move a clerk from MAIN to MAYFAIR and KNIGHTSBRIDGE:

```json
{ "row_version": "AAAAAAAAB9E=",
  "business_unit_ids": ["01J…MAYFAIR", "01J…KNIGHTSBRIDGE"],
  "default_business_unit_id": "01J…MAYFAIR" }
```

Errors:

| Status / `detail.code` | Message | Show |
|---|---|---|
| `404 TENANT_BUSINESS_UNIT_NOT_FOUND` | Business unit not found | Under Stores; refresh the store list (it was closed) |
| `409 TENANT_BUSINESS_UNIT_CONFLICT` | All stores is not a store; tenant admins have every store automatically | Should not happen: never offer the root |
| `409 TENANT_BUSINESS_UNIT_CONFLICT` | A staff member needs at least one store | Under Stores |
| `409 TENANT_BUSINESS_UNIT_CONFLICT` | The default store must be one of the staff member's stores | Under Default store |
| `409 TENANT_BUSINESS_UNIT_CONFLICT` | The default store must be a store, not All stores | Should not happen |
| `409 TENANT_USER_CONFLICT` | Record was modified by another request. Fetch the latest version and retry. | "Someone else changed this user" — reload the form |

### Roles (user roles block)

Existing: `GET/POST {API_BASE}/tenant/users/{user_id}/roles`,
`DELETE {API_BASE}/tenant/users/{user_id}/roles/{role_id}`.

- Assign with `{ "role_id": "01J…" }` only. The role is held at the company level and applies
  in every store the user has. **No store picker.**
- Each role appears once in the list. Revoke with `DELETE …/roles/{role_id}` (no query).
- `POST` still accepts an optional `business_unit_id` (a role for one store only), and
  `UserRoleRead` rows carry `business_unit_id`. Don't offer it in the UI yet; if a row's
  `business_unit_id` is a store (not the company unit), show that store's name next to the role
  and revoke it with `?business_unit_id={id}`.

Errors:

| Status / `detail.code` | Message | Show |
|---|---|---|
| `409 AUTH_USER_ROLE_CONFLICT` | User already holds this role | Under the role picker |
| `409 AUTH_USER_ROLE_CONFLICT` | The staff member has no access to this store | Only if you send `business_unit_id` |
| `409 AUTH_USER_ROLE_CONFLICT` | The user holds this role at more than one store; name the business unit | Send the row's `business_unit_id` |

---

## 9. Stores admin screen (Settings → Stores)

Show it only when `GET {API_BASE}/auth/me` → `permissions` contains
**`menu.admin_business_units.view`** (company admins have it by default). The API itself needs
`api.tenant.business_unit.update`; a `403 AUTH_FORBIDDEN` means hide the screen. The menu item
from `GET {API_BASE}/nav/modules/{code}/items` is `ADMIN.BUSINESS_UNITS`, labelled "Stores".

| Call | Use |
|---|---|
| `GET {API_BASE}/tenant/business-units` (`?include_inactive=false` for active only) | List: the company unit first, then stores by `sort_order` |
| `POST {API_BASE}/tenant/business-units` | Add a store |
| `GET {API_BASE}/tenant/business-units/{unit_id}` | Edit form data |
| `PATCH {API_BASE}/tenant/business-units/{unit_id}` | Save changes, deactivate, reactivate (send `row_version`) |

Each row (`BusinessUnitRead`) has:
- `id`, `tenant_id`, `parent_id`, `bu_type` (`root` / `store` / `warehouse` / `workshop` /
  `online`), `code`, `name`;
- `address_line1`, `address_line2`, `city`, `state`, `postal_code`, `country`;
- `timezone`, `currency`, `sort_order`, `is_active`, `row_version`, `created_at`, `updated_at`.

Example add:

```json
{ "code": "mayfair", "name": "Mayfair", "bu_type": "store",
  "city": "London", "country": "GB", "currency": "GBP" }
```

→ `201` with the row; `code` comes back as `"MAYFAIR"`. Example deactivate:

```json
{ "row_version": "AAAAAAAAB9E=", "is_active": false }
```

`row_version` is the base64 string from the last read; send it back as is.

**Add form** (`POST`):
- `code` (required): 1–30 letters, digits, `_` or `-`. The server trims it and upper-cases it, so
  show the saved value.
- `name` (required).
- `bu_type`: default `store`; also `warehouse`, `workshop`, `online`.
- Optional: address fields, `country` (2 letters), `timezone`, `currency` (3 letters), `sort_order`.
  Leaving `timezone` / `currency` empty means "use the company's".

**Edit form** (`PATCH`):
- Send `row_version` and only the fields that changed. Sending `null` clears an optional field.
- The **company unit** (`bu_type === "root"`, shown as "All stores"): only `name` is editable.
  Disable every other field and hide deactivate.
- Changing a **code**: warn first — "Staff will log in with the new code. Devices that remember
  the old code will need it typed once." After saving, if the code was the remembered store
  (§7) on this device, update it.
- **Deactivate / Reactivate**: `PATCH` with `is_active: false` / `true`. Confirm first:
  "Nobody can log in to this store while it is inactive; people working there are signed out
  of it." Show inactive stores greyed, with a Reactivate button.

**Errors** (`409` unless noted; show `detail.message` as is):

| `detail.message` | Where |
|---|---|
| A business unit with this code already exists | Under `code` |
| The company unit (All stores) cannot be changed, except its name | Form level (should not happen if the fields are disabled) |
| The last active store cannot be deactivated | Toast; keep the store active |
| *n* staff use this store as their default store | Toast with a link to the staff list; they need another default store first |
| Record was modified by another request. Fetch the latest version and retry. | "Someone else changed this store" — reload the form |
| `404` Business unit not found | Back to the list, refreshed |

After any add / edit / deactivate / reactivate, refetch `/auth/me`: `multi_store` and
`business_units` (the switcher) may change.

The **Stores** and **Default store** fields on the staff user form are in §8.

## 10. Acceptance checks

- [ ] Login with Store `mayfair` succeeds; header shows "Mayfair"; reload keeps it (from refresh).
- [ ] Next visit, Store is prefilled with `MAYFAIR` for that Company, and not for another Company.
- [ ] Empty Store (staff) → "Store is required" under Store; wrong Store → "You don't have
      access to this store" under Store; neither clears Email/Password.
- [ ] A portal user logs in with Store empty.
- [ ] Single-store company: no badge, no switcher.
- [ ] Switch to another store: new token in use, `/auth/me` refetched, menus updated, old token
      no longer sent.
- [ ] Refused switch: toast, still logged in, same store, no refresh loop.
- [ ] "All stores" shows as such, with the read-only hint.
- [ ] No request to the switch endpoint includes `tenant_id` or `business_unit_id`.
- [ ] Stores screen visible only with `menu.admin_business_units.view`; add `mayfair` → listed as
      `MAYFAIR`; the switcher shows it after `/auth/me` is refetched.
- [ ] Company unit: only the name is editable; the last active store can't be deactivated; a store
      that is someone's default store shows the staff message.
- [ ] Deactivated store: greyed, login with its code fails, Reactivate brings it back.
- [ ] New staff user created with default store MAYFAIR logs in at MAYFAIR.
- [ ] A user with Stores MAYFAIR + KNIGHTSBRIDGE logs in to both, sees both in the switcher, and
      gets the same menus in each; another store and "All stores" are refused.
- [ ] A role is assigned once (no store picker) and listed once; revoke removes it everywhere.
- [ ] Removing KNIGHTSBRIDGE from a user signed in there sends them to login on their next action.
- [ ] Default store can only be one of the chosen stores; saving without a store shows the message.
- [ ] A tenant admin's form shows "All stores (admin)"; a store added later is in their switcher.

## 11. Out of scope

A store limit (not enforced yet), deleting stores (only deactivation exists), store filters on
reports and transaction screens, store-owned data rules, portal store UI, and different roles
per store (the API keeps `business_unit_id` on role assignment for that; backend open item Q6).
