# Prompt — Dynamic navigation frontend (React) for `mtf/nav`

This is the **frontend contract** for the platform menu catalog built in
`deevo_mt_framework_backend` (`mtf/nav`). It is app-neutral: any host that mounts the `nav`
router can drive its shell from it.

**How to use it.** Copy this file into the **frontend** repo, then adapt the copy to that repo's
conventions — §0 lists app-specific names. Keep the API facts (§3–§5) unchanged; they describe
the backend exactly as built.

Paste this whole file into a chat whose workspace is the **frontend** repo. Do **not**
implement this from `deevo_mt_framework_backend`. Do **not** change the nav backend.

Backend source of truth:

- `../deevo_mt_framework_backend/mtf/nav/api/menu.py`
- `../deevo_mt_framework_backend/mtf/nav/schemas/menu.py`
- `../deevo_mt_framework_backend/sql/nav_menu_schema_v1.sql`
- `../deevo_mt_framework_backend/sql/nav_menu_seed_v1.sql`

The host mounts the router, for example:

```python
from mtf.nav.api import router as mtf_nav_router
app.include_router(mtf_nav_router, prefix="/api/v1")
```

If `{API_BASE}/nav/modules` is missing in OpenAPI, stop and ask for it to be mounted. Call only
the host's URL, never a separate framework port.

Examples below use the framework's own `ADMIN` module (Users, Stores) and a placeholder product
module `SALES` with a `customer_list` report. Real modules come from the host's seed.

---

## 0. Adapt before use

| Placeholder | Meaning | Example |
|---|---|---|
| `{ORIGIN}` | Host only | `http://localhost:8010` |
| `{API_BASE}` | Origin + prefix where `mtf.nav` is mounted | `http://localhost:8010/api/v1` |
| HTTP client | Authenticated client (Bearer + refresh) | `src/lib/api.ts` |
| `{FEATURE_DIR}` | Feature folder | `src/features/nav/` |
| Shell | Layout that renders the module strip and sidebar | `src/components/layout/` |
| Report runner | Existing generic report page | `/rpt/:reportKey` |
| `tenantId` | Auth-store tenant — **query keys only, never sent** | from the auth store |
| `userScope` | `tenant` \| `tenant_account` from the store — **never sent** | from the auth store |
| UI kit | App components | e.g. lucide-react + shadcn + TanStack Query + Zod |

If the app already has a reports UI, **reuse** `/rpt/:reportKey`. Do not build a second report
page for menu clicks.

---

## 1. Product rules (never violate)

1. **Menu comes from the API.** Do not hard-code module names, submenu labels or their paths.
   Adding a row in SQL must change the shell without a new React file.
2. **Never send `tenant_id`, `user_id`, `user_scope`, `T`, or `P`.** The JWT already has
   `user_scope` (tenant vs portal), `tenant_id`, and `user_id`. The backend reads them from the
   token. Query params and body for these two GETs must stay empty.
3. **Nav is convenience, not security.** The server already hides what the user may not open
   (§3), but opening a report still goes through `GET {API_BASE}/reports/{report_key}` (and
   run). If that returns 404, show the report not-found UI.
4. **Only two nav endpoints.** No POST/PATCH/DELETE. No combined tree endpoint.
5. **Branch on `item_type`.** `report` → report runner. `screen` → app route mapped from
   `screen_code` (not `/txn/{code}` unless your map says so). `group` → section with `children`.
   Any other `item_type` → skip (do not crash).
6. **Use `report_key` / `screen_code`, never ids.** The JSON has no `id`, `module_id`, `parent_id`,
   `report_id`, or `screen_id`.
7. **Do not invent routes from item `code`.** `SALES.CUSTOMERS` is a menu key, not a URL. A
   report URL is `/rpt/{report_key}`. A screen URL comes from a frontend map of `screen_code`
   (e.g. `admin_business_units` → `/settings/stores`). Never treat `screen_code` as
   `txn.screen.screen_key` (`customer` is a transaction screen, not a nav screen code).
8. **Do not replace the generic report catalog** (`/rpt`) or transaction screens (`/txn/...`).
   Those stay.

---

## 2. How the pieces fit

```mermaid
sequenceDiagram
    participant UI as Shell
    participant Nav as {API_BASE}/nav
    participant Rpt as {API_BASE}/reports
    UI->>Nav: GET /modules
    Nav-->>UI: modules plus version
    Note over UI: render module buttons from name plus icon
    UI->>Nav: GET /modules/SALES/items
    Nav-->>UI: nested groups and reports
    Note over UI: render sidebar from items
    UI->>UI: user clicks a report row
    UI->>Rpt: GET /customer_list
```

Typical sequence after login (login and `GET {API_BASE}/auth/me` already exist):

1. `GET {API_BASE}/nav/modules` → draw modules.
2. Select a module (or default to the first) → `GET {API_BASE}/nav/modules/{code}/items`.
3. Click a `report` row → existing runner at `/rpt/{report_key}`. Click a `screen` row → the
   route your app maps from `screen_code`.
4. Switch module → fetch that module's items. Do not prefetch every module unless it is cheap and
   still keyed separately.

---

## 3. Calling conventions

**Base URL:** `{API_BASE}/nav`. Use the app's authenticated HTTP client. `module_code` goes through
`encodeURIComponent`.

**Who can call:** any logged-in JWT (`system`, `tenant`, `tenant_account`). A tenant staff token
sees tenant modules; a portal token sees portal modules (often none → empty list, not 404).

**Parameters the frontend sends**

| Call | Path params | Query | Body | Headers |
|---|---|---|---|---|
| List modules | none | none | none | `Authorization: Bearer <access_token>` |
| Module items | `module_code` (from `modules[].code`) | none | none | same Bearer token |

`module_code` may be `sales` or `SALES`; the server uppercases it. Prefer the `code` value from
the list response.

**Error shape** (handled errors):

```json
{ "detail": { "code": "NAV_MODULE_NOT_FOUND", "message": "Module not found" } }
```

| Code | Status | When | UI |
|---|---|---|---|
| `AUTH_UNAUTHORIZED` | 401 | missing / bad / expired JWT | existing refresh / login redirect |
| `NAV_MODULE_NOT_FOUND` | 404 | unknown code, inactive, deleted, or other scope's module | stay on previous module; toast "Module not found" |

**The menu is per user.** The server returns only what the signed-in user may open, in the
session's store:

- a `report` item appears only if the user can view that report (a role report grant);
- a `screen` item appears only if the user holds that screen's permission (for example
  `menu.admin_users.view`, `menu.admin_business_units.view`);
- a `group` appears only with at least one visible child;
- a module is listed only if at least one of its items is visible.

So two users in the same tenant can get different modules and items, and a user whose roles
grant nothing menu-related gets **200** `{ "modules": [], "version": "1970-01-01T00:00:00.000Z" }`.
Render that as an empty sidebar. Do not filter the menu again in React, and do not hard-code
modules. Refetch `nav` after login, logout, a store switch, and any change to the signed-in
user's roles. A module that is not in the list returns **404 `NAV_MODULE_NOT_FOUND`** from its
items route, the same as an unknown module.

---

## 4. API 1 — list modules (module strip)

`GET {API_BASE}/nav/modules`

```json
{
  "version": "2026-11-16T08:44:31.000Z",
  "modules": [
    { "code": "SALES", "name": "Sales", "icon": "users", "sort_order": 10 },
    { "code": "ADMIN", "name": "Admin", "icon": "building", "sort_order": 90 }
  ]
}
```

| Field | Use |
|---|---|
| `version` | Catalog version (newest menu row), **not** the user's permissions. Do not skip a refetch because it matches; role and report grants can change the list without changing it. Do not send it back. |
| `modules[].code` | Selected-module key and path for API 2. React key. |
| `modules[].name` | Button / tab label. **Never** hard-code it. |
| `modules[].icon` | Map to a lucide (or app) icon. Unknown or `null` → default (e.g. `LayoutGrid`). |
| `modules[].sort_order` | API already sorts. Keep the array order. |

Do not display `code` to the user unless you need it for debugging.

**Icons:** `icon` is a short name from the seed (`users`, `building`, `store`, `mail`, `list`,
`folder`, `user`, …). Keep one app-owned map from these names to icon components, and fall back
to a default for any unknown name.

---

## 5. API 2 — submenu and reports for one module

`GET {API_BASE}/nav/modules/{module_code}/items`

```json
{
  "version": "2026-11-16T08:44:31.000Z",
  "module": { "code": "SALES", "name": "Sales", "icon": "users", "sort_order": 10 },
  "items": [
    {
      "code": "SALES.CUSTOMERS",
      "item_type": "report",
      "label": "Customers",
      "icon": "users",
      "report_key": "customer_list",
      "screen_code": null,
      "sort_order": 10,
      "children": []
    },
    {
      "code": "SALES.SETUP",
      "item_type": "group",
      "label": "Setup",
      "icon": "folder",
      "report_key": null,
      "screen_code": null,
      "sort_order": 20,
      "children": [
        {
          "code": "SALES.SETUP.PRICE_LISTS",
          "item_type": "screen",
          "label": "Price lists",
          "icon": "list",
          "report_key": null,
          "screen_code": "price_lists",
          "sort_order": 10,
          "children": []
        }
      ]
    }
  ]
}
```

`items` is **level 1 only**. Nesting is `children` (max one extra level: group → report or screen).
Reports and screens always have `children: []`. Groups may have an empty `children` array — hide
empty groups in the UI if it looks better; do not fetch extra data.

| Field | Use |
|---|---|
| `module` | Echo of the list row. Safe to use if the list cache is stale. |
| `item_type` | `group`, `report`, or `screen`. Skip anything else. |
| `label` | Visible text. |
| `report_key` | Set on `report`; `null` otherwise. Navigate to `/rpt/{report_key}`. |
| `screen_code` | Set on `screen`; `null` otherwise. Map to an app route. Never `/txn/{screen_code}` by default. |
| `code` | React `key`. Do not parse it into a path. |
| `icon` | Same mapping as modules. |

**Click handlers:**

```ts
if (item.item_type === 'report' && item.report_key)
  navigate(`/rpt/${encodeURIComponent(item.report_key)}`)
if (item.item_type === 'screen' && item.screen_code)
  navigate(screenRoute(item.screen_code)) // app-owned map; unknown code → skip
```

Do **not** send `tenant_id`. Do **not** build a product URL from a report item.

**Active state:** report row when pathname is `/rpt/{report_key}`; screen row when pathname matches
the mapped route.

---

## 6. Shell layout

### Replace (must come from the API)

Every hard-coded module list, submenu array or sidebar block that the menu API now covers.
Old entity routes may stay in the router so bookmarks do not 404; stop linking them from the
shell.

### Keep (local chrome — not in `nav`)

Pages the menu catalog does not hold (for example a dashboard, the `/rpt` catalog index, user
settings) stay as local chrome. Do not pretend they came from the API, and do not mix them into
an API-driven module.

### Recommended layout

1. **Module strip** — render `modules[]` as tabs/buttons (top bar, or the top of the sidebar).
   Selecting one sets `selectedModuleCode`.
2. **Sidebar body** — for the selected module, render API `items` (groups, reports, screens).
3. **Then** the local chrome.

Default `selectedModuleCode` to `modules[0].code` when the list loads. Persist it in memory (or
sessionStorage) for the tab. Do not reverse-engineer the module from a `report_key` unless that
module's items are already cached.

Do **not** fetch items for every module up front unless the payload stays tiny; one items call
per selected module.

---

## 7. Types, client, hooks

Suggested layout:

```
src/features/nav/
  api/navApi.ts
  schemas/navApiSchema.ts
  types/nav.types.ts
  hooks/useNavModules.ts
  hooks/useNavModuleItems.ts
  components/ModuleStrip.tsx
  components/ModuleSidebar.tsx
```

Zod (must match the JSON; extra keys ignored):

```ts
const navModuleSummarySchema = z.object({
  code: z.string().min(1),
  name: z.string(),
  icon: z.string().nullable(),
  sort_order: z.number().int(),
})

const navMenuItemSchema: z.ZodType<NavMenuItem> = z.lazy(() =>
  z.object({
    code: z.string().min(1),
    item_type: z.string(), // do not enum-reject unknown types; skip in the UI
    label: z.string(),
    icon: z.string().nullable(),
    report_key: z.string().nullable(),
    screen_code: z.string().nullable(),
    sort_order: z.number().int(),
    children: z.array(navMenuItemSchema),
  }),
)

const navModuleListSchema = z.object({
  version: z.string(),
  modules: z.array(navModuleSummarySchema),
})

const navModuleItemsSchema = z.object({
  version: z.string(),
  module: navModuleSummarySchema,
  items: z.array(navMenuItemSchema),
})
```

Client:

```ts
const base = '/api/v1/nav'

export async function listNavModules(signal?: AbortSignal) {
  const response = await api.get(`${base}/modules`, { signal })
  return navModuleListSchema.parse(response.data)
}

export async function getNavModuleItems(moduleCode: string, signal?: AbortSignal) {
  const response = await api.get(
    `${base}/modules/${encodeURIComponent(moduleCode)}/items`,
    { signal },
  )
  return navModuleItemsSchema.parse(response.data)
}
```

React Query keys must include `tenantId`, the session's store and `userScope` **only as cache
identity**, never as request params:

```ts
queryKey: ['nav', 'modules', tenantId, businessUnitId, userScope]
queryKey: ['nav', 'items', tenantId, businessUnitId, userScope, moduleCode]
```

`staleTime` can be 60s; `retry: false` on 404. Enabled for items only when `moduleCode` is set.

---

## 8. Not in the API / not this work

- Sending `tenant_id`, `user_id`, `T`/`P`, or `user_scope`
- Filtering the menu with `GET /auth/me` `reports[]` / `permissions[]` (the server already does)
- Admin CRUD for menu rows
- A single `GET /nav/menu` tree
- New report pages, new entity pages, or host backend routes
- Changing `mtf/nav` or the SQL seed

---

## 9. Tests

Follow the app's existing mock-server + unit test style.

- List modules: labels come from the fixture JSON, not literals in the component (assert
  `getByRole('button', { name: fixture.modules[0].name })`).
- Clicking a module calls `GET {API_BASE}/nav/modules/{code}/items` (path only; no query).
- Clicking a report item navigates to `/rpt/{report_key}` from the fixture.
- Unknown `item_type` is not rendered and does not throw.
- Group with children renders nested links; a group is not a link.
- 404 on items shows a toast / inline error and does not blank the whole app.
- Request spy: query string empty; body empty; `Authorization` present (or asserted via the shared
  client mock).
- Portal fixture with `{ modules: [] }` does not crash.

---

## 10. Done when

- No hard-coded module or submenu entries are left in the shell.
- After login, the shell shows whatever `GET {API_BASE}/nav/modules` returns.
- Selecting a module shows its items, and each report item opens `/rpt/{report_key}`.
- After a store switch, the menu is refetched.
- Network tab: only the Bearer token + `module_code` on the items URL; no `tenant_id`.
- Local chrome is still reachable.
- Unit / mock-server tests above pass.

The menu seed (`sql/nav_menu_seed_v1.sql` and the later `nav_menu_fix_*` / `dev3_14` scripts)
must already be applied on the database the host uses.
