# DeevoFlow — first transaction screen (Lead) frontend wiring

> Host-specific facts moved out of the generic
> [`TRANSACTION_FRONTEND_PROMPT.md`](../../txn/TRANSACTION_FRONTEND_PROMPT.md) on 2026-11-28. Use
> them with that contract in `deevoflow_react`; the renderer stays generic.

Routes: `/txn/lead` and `/txn/lead/:id`. Do **not** replace the existing CRM Leads **list** in
V1: add "New lead" / row "Open" links that navigate to these routes; the list can keep
`GET /api/v1/crm/leads`, and the old Lead form stays until this screen is accepted. Do not use
`/crm/lookups?category=` (management API) for screen dropdowns.

Errors use the `CRM_LEAD_*` family (`CRM_LEAD_INVALID`, `CRM_LEAD_CONFLICT`,
`CRM_LEAD_FORBIDDEN`). A converted Lead is read-only: GET works, edit and delete are refused.

## Wiring facts

Use these **only** to register the first route and list buttons. The renderer stays generic.

| Fact | Value |
|---|---|
| `screen_key` | `lead` |
| Metadata | `GET {API_BASE}/screens/lead` |
| `api_base_path` | `/api/v1/crm/lead-screen` |
| Lookups | `/lookups/tenant-users` (`id`,`name`,`email`); `/lookups/crm/{lead_source,industry,lead_group}` (`id`,`label`); `/lookups/lead-statuses` (`id`,`label`) |
| Converted | GET ok; `permissions.can_edit`/`can_delete` false; PATCH/DELETE → `403 CRM_LEAD_FORBIDDEN` |
| Old API | `/api/v1/crm/leads` list + old form **untouched** |

`return_field_key` is `id` on all current Lead lookups. `owner_id` in the record stores
**`tenant_user.id`**, not `app_user.id`. Status `id` is the status string (`new`, …).
