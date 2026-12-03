# Business units — pending tasks

Written Dec 2, 2026 (evening) for Dec 3. Design and history:
[`sql/business_unit_database_design.md`](../sql/business_unit_database_design.md).

**Where things stand:** every dev2 schema is in `deevo_app_dev3` with business units (checked
Dec 2: no dev2 table, view, procedure, function or trigger is missing). The store work is merged
into `main` and pushed in `deevo_mt_framework_backend`, `deevo_api`, `deevo_crm`, `deevo_wf`,
`deevo_integration` and `deevoflow_react` (checked Dec 2, 21:30: nothing uncommitted, local and
remote `main` equal, `migration/crm` and `dev/bu` fully merged). What is left is mostly code,
one cutover, and decisions.

---

## 1. Commit the rest (first thing)

✅ Done Dec 2: `deevo_mt_framework_backend` (`594fbfb` 1202b, with `dev3_20`, `dev3_21`, both
prompts, the design doc and this file), `deevo_api`, `deevo_crm`, `deevo_wf`,
`deevo_integration`, `deevoflow_react` — all on `main`, pushed. Also pushed Dec 2:
`deevoemail` (`86684fc` on `main`, same commit as `feature/business-unit`; the §2 work so far)
and `databbase_sql` (`c6677db` on `main`) and `deevoflow_backend` (`820e71a` on `main`, with its
three docs; `migration` and `feature/sms` merged into it). Nothing on this Mac is left outside
git, except the old `deevoflow_mcp_server` clone below.

**`deevoflow_mcp_server` is worked on from another PC.** The copy on this Mac is an old clone
(`main` at `e47b961`, Aug 16; 2 commits behind `origin/main`) — don't work in it. It holds a
leftover Claude worktree, `.claude/worktrees/vast-orbiting-naur` (branch
`worktree-vast-orbiting-naur`, commit on the remote), with **19 uncommitted changes from
August** (`main.py`, `app/tools/diamonds.py`, `app/shared/config.py`,
`database/views/vw_available_diamonds.sql`, …). They exist only here: compare them with the
other PC's copy before deciding they are not needed; this Mac is kept, so they are safe.

---

## 2. `deevoemail` — finish the prompt (in progress)

Prompt: [`prompts/email/BUSINESS_UNIT_DEEVOEMAIL_PROMPT.md`](../prompts/email/BUSINESS_UNIT_DEEVOEMAIL_PROMPT.md)
(copy in `deevoemail/prompt/`).

| Part | State |
|---|---|
| §2.2 `business_unit_id` on the eight models | Committed on `main` (`86684fc`) — check the default fixes too (`auth_mode`, `credential_status`, `graph_id_type`) |
| §4 Worker writes the mailbox's / message's unit | Committed on `main` (`86684fc`; `tests/test_worker_business_unit.py`) — not yet run against dev3 |
| §2.1 Rename `app` → `deevoemail`, depend on `mtf`, `module.routers()` | Not started |
| §3 Take over the six mailbox routes + Microsoft sign-in from `mtf`, store on create, one token refresh | Not started |
| §6 Tests on dev3, including the ported `mtf` mailbox tests | Not started |

Until the routes move, **mailbox create and the Microsoft sign-in callback fail on dev3**:
`mtf`'s mailbox code doesn't write `business_unit_id`, which is now required. Syncing works
once the worker part is in.

## 3. Mailbox cutover (after §2) — one release, two repos

FastAPI serves the first matching route, so these go together:

1. `deevo_api`: depend on `deevoemail`, mount `deevoemail.module.routers()`, point the
   `/api/v1/mailboxes/callback` alias (`main.py` line ~105) at `deevoemail`'s handler.
2. `deevo_mt_framework_backend`: remove `mtf/tenant/models/mailbox*.py`,
   `mtf/tenant/schemas/mailbox.py`, `mtf/tenant/services/mailbox_service.py`, the six mailbox
   routes in `mtf/tenant/api/tenant.py`, the Microsoft settings in `mtf/shared/config.py`,
   `tests/tenant/test_mailbox_oauth.py` and the mailbox cases in `test_mutation_audit.py` /
   `test_wired_writes.py`. Decide whether `create_mailbox_oauth_state` /
   `decode_mailbox_oauth_state` in `mtf/shared/security.py` stay (as generic signed-state
   helpers) or move.

## 4. `deevo_integration` — confirm today's change

Committed Dec 2 20:45 (`1202`), including the per-store WhatsApp / SMS numbers (the resolver
returns the channel's store). Check against the updated prompt
([`prompts/integration/BUSINESS_UNIT_DEEVO_INTEGRATION_PROMPT.md`](../prompts/integration/BUSINESS_UNIT_DEEVO_INTEGRATION_PROMPT.md)):

- open-thread lookups (`_find_open_whatsapp_conversation`, `_find_open_sms_conversation`,
  and their legacy title fallback) filter by the number's store;
- the per-store test (§6 item 4: one phone, a `MAIN` number and a `NYSTORE` number → two threads);
- `deevo_integration/sql/*.sql` updated or pointing at `dev3_20`.

---

## 5. `mtf` (this repo)

| Task | Notes |
|---|---|
| `TenantBUMixin` read filter | §7 of the design doc: `__bu_kind__ = "shared" \| "owned"`; base repository applies the read filter and stamps `tenant_id` / `business_unit_id` on insert. Only real consumer today is product code in other repos — decide whether it is still worth building, since `deevo_crm` / `deevo_wf` filter by hand |
| Store filters on the non-CRM report procedures | `dev3_18` did the 12 `crm` procedures. The other 26 `rpt.usp_*` filter by tenant only. List which read owned tables (`wf`, `flow`, `email`, `txn`?) and give them the same rule: own store, every store at the root |
| Store column in CRM reports | `dev3_18` left output columns unchanged; a Store column needs `rpt.report_column` rows |
| Mailbox removal | §3 step 2 |
| Small fix | `dev3_19` validation uses `SUM(IIF(...))`, which is NULL for an empty table; `dev3_20` / `dev3_21` use `COUNT(*) - COUNT(u.tenant_id)`. Harmless today (every `wf` table has rows) |
| Merge `migration/crm` → `main` | ✅ Done Dec 2 in all six repos. Work on `main` from now on; `deevo_api`'s prompt and the design doc still name `migration/crm` as the branch to install from — read that as `main` |

## 6. Apps and other services

| Repo | Task |
|---|---|
| `deevo_admin` (branch `260824`) | No business unit code yet: business unit (store) admin screen (`/tenant/{tenant_id}/business-units`), and the optional **Store** on the mailbox form (email prompt §8) |
| `deevoflow_react` (`main`; the checkout is still on `migration/crm`, same commit) | Store work present (17 files). Re-check against [`BUSINESS_UNIT_FRONTEND_PROMPT.md`](../prompts/tenant/BUSINESS_UNIT_FRONTEND_PROMPT.md) and the frontend notes from the crm / wf / integration reports (`business_unit_id` on responses; two WhatsApp threads per customer when two stores' numbers are used) |
| `deevoflow_mcp_server` (on the other PC) | Own database `deevo_mcp_server`, but reads the app database via `DEEVO_APP_DATABASE` (`tenant.tenant_account.account_code`); the old copy on this Mac points at `deevo_app_dev2`. On the other PC: check its `.env`, repoint to `deevo_app_dev3` at cutover, check its queries still work (no store change expected: customers are at the root) |
| `deevoflow_backend` (`main`) | `.env` still on `deevo_app_dev2`, no store code. Decide: retire (replaced by `deevo_api`) or repoint and update — see `prompts/hosts/deevoflow/deevoflow_backend_migration.md` |

## 7. Cutover to dev3 everywhere

- Every service that still points at `deevo_app_dev2`: `deevoflow_backend`, `deevoflow_mcp_server`
  (`DEEVO_APP_DATABASE`), and `deevoemail` if its `.env` does.
- Any deployment connecting as `deevo_app` needs `dev3_15` (already applied on dev3).
- Keep dev2 read-only until dev3 is accepted; it is the rollback.

---

## 8. Decisions waiting for you

Each prompt runs with the default shown until you decide.

| Where | Question | Default |
|---|---|---|
| Design O6 / Role Admin | Can tenants mark custom roles tenant-wide (`is_tenant_wide`)? | No (platform `tenant_admin` only) |
| Design O3 | Do definition child tables (`report_column`, `screen_field`, …) get `tenant_id` + `business_unit_id`? | Not for the first cut |
| Design O4 | Can store managers create store-only products or customers? | No; shared master data at the root |
| Design O7 | Allowed `auth_provider` values | `local`, `google`, `microsoft` |
| Design O8 | When do `tenant_user.role` / `tenant_account_user.role` go? | After `session.py` and `tenant_account_portal.py` read `user_role` |
| CRM Q1 | Should a store see other stores' accounts when searching (avoid duplicates)? | No — own store only |
| CRM Q2 | Move an account (and everything under it) to another store? | Not supported |
| CRM Q3 | Store-only lookup values? | No — root only |
| CRM Q4 / WF Q5 | "All stores" mode read-only for CRM and workflow runs? | Yes |
| WF Q1 | Must a run on a CRM record start in that record's store? | Not checked; session's store |
| WF Q2 | Check customer / vendor assignees are in the run's store? | Not checked |
| WF Q3 / Q4 | Store-only templates? Who may edit templates? | No; unchanged permission |
| Integration Q1 | Portal conversation in the customer's "home" store instead of the first store? | First store (`MAIN`) |
| Integration Q2 | WhatsApp / SMS thread title include the store (a customer can now have one per store)? | Unchanged title |
| Integration Q3 | Limit portal creates to `channel = 'portal'`? | Unchanged |
| Integration Q4 | Staff conversation inbox per store? | Yes, when built |
| Email Q1 | Tenant admins (not only system admins) manage their store's mailboxes? | No |
| Email Q2 | Move a mailbox (and its mail) to another store? | No |
| Email Q3 | Same mailbox address in two stores? | No (unique per tenant) |
| Email Q4 | Tenant admin at the root sees every store's mail in a future inbox? | Yes |
| Inventory | `inventory.*` (stock per store, transfers, serialised items with `current_bu_id`) | Not started; no schema yet |

---

## 9. Moving to the new Mac mini

Plan (Dec 2): set up the new Mac fresh (no Migration Assistant). Keep the old Mac as an
always-on box for testing and long-running jobs, reached by Screen Sharing / SSH. Nothing on
the old Mac is deleted.

### 9.1 Before switching (old Mac)

Every commit is already on a remote. Still only on this Mac (checked Dec 2):

- **Not in git:** nothing. Everything is pushed (checked Dec 2, 21:55).
- **Branch names with no remote copy** (their commits are on the remote, so nothing is lost):
  `deevoemail` `260812`; `deevoflow_backend` `feature/sms`, `migration` (merged into `main`). `dev/bu` in
  `deevo_crm` / `deevo_wf` and `migration/crm` in `deevoflow_react` are merged into `main`.
- **`deevoflow_mcp_server`:** not part of this move — the working copy is on the other PC. The
  old clone here (with the August worktree changes, §1) stays on this Mac.
- **Copy to the new Mac** (encrypted USB or AirDrop; not email or a plain cloud folder):

| What | Where |
|---|---|
| `.env` files (database passwords, Microsoft keys) | 10 repos + `deevoflow_react/.env.local` |
| SSH keys | `~/.ssh` (`id_ed25519`, `vinodj2-Bitbucket`, `config`) |
| API keys in the shell | `~/.zshrc`: `OPENAI_API_KEY`, `LANGSMITH_*`, `TAVILY_API_KEY` |
| Git extras | `~/.gitignore_global`, `~/.stCommitMsg` |
| Claude memory | `~/.claude/projects/*/memory/` |
| ngrok, Twilio CLI | `~/Library/Application Support/ngrok/ngrok.yml`, `~/.twilio-cli/` |
| VPN profiles | FortiClient, OpenVPN Connect (export, or get them reissued) |
| Loose files | `~/deevoprojects2/*.pages`, `rpt_schema_v4_claude.sql` |
| Docker data | Only if a local database lives in a volume (`docker volume ls`) |

### 9.2 New Mac: install

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
```

```bash
brew tap microsoft/mssql-release https://github.com/Microsoft/homebrew-mssql-release
```

```bash
HOMEBREW_ACCEPT_EULA=Y brew install msodbcsql17 mssql-tools unixodbc python@3.11 python@3.12 uv node@22 gh wget twilio/brew/twilio
```

```bash
brew install --cask docker visual-studio-code cursor postman ngrok chromedriver
```

Then: Claude, Codex, FortiClient, OpenVPN Connect, Microsoft Teams, Sourcetree.

- Keep **ODBC Driver 17**: every `.env` names it (Driver 18 means changing `DB_DRIVER`).
- `uv` installs Python 3.13 itself where a project needs it.

### 9.3 New Mac: restore

- Same username and path: `vinod`, `~/deevoprojects2` (Claude files its memory by folder path).
- Clone each repo onto its working branch: `main` for `deevo_mt_framework_backend`,
  `deevo_api`, `deevo_crm`, `deevo_wf`, `deevo_integration`, `deevoflow_react`;
  `deevoemail` `feature/business-unit`; `deevo_admin` `260824`; `deevoflow_backend` `main`.
- Put back `.env` files, `~/.ssh` (`chmod 600` the private keys), the `~/.zshrc` exports, and
  git config (`user.name vinod`, `user.email`, `core.autocrlf input`).
- Claude memory into the matching `~/.claude/projects/` folder.
- Sign in again: `gh auth login`, `claude`, ngrok, Twilio CLI, both VPNs.

### 9.4 New Mac: check

1. VPN on, then one `sqlcmd` query to dev3. If the SQL server allows only known IPs, add the
   new Mac. (The Dec 2 outage may have been VPN-related, so test this first.)
2. `uv sync` in each Python repo, `npm install` in each React app.
3. `deevo_mt_framework_backend` tests against dev3, `deevoemail` unit tests, one login through
   `deevo_api`.

### 9.5 Old Mac as an always-on box

- **Reachable:** System Settings → General → Sharing: Screen Sharing and Remote Login (SSH).
  Energy: prevent automatic sleeping; start up after a power failure. Reserve its IP in the
  router, or Tailscale on both Macs (stable name, works away from home, no open ports).
- **FileVault:** after a power cut the Mac waits at the unlock screen and remote access
  returns only after an unlock in person. Accept that or decide otherwise.
- **Long jobs:** run in `tmux` (`brew install tmux`) so they survive a closed session. Jobs
  that must always run (e.g. the `deevoemail` worker): a launchd agent or
  `docker compose up -d` with a restart policy. Log to files and watch the disk.
- **Two copies of every repo:** commit and push before switching Macs, pull when starting.
  Never leave uncommitted work on the same branch on both. Rule: develop on the new Mac; the
  old Mac pulls and runs.
- **`.env` files:** kept in sync by hand; a changed password goes to both Macs.
- **Database access:** if the SQL server allows only known IPs, both Macs need to be listed
  (same entry only behind the same home connection). If it needs the VPN, the old Mac stays
  connected; check long jobs reconnect after a VPN drop.
- **Claude memory is per Mac:** do most Claude work on the new Mac, or copy `memory/` across
  when it matters.
- **Security:** keep macOS updates on while Apple supports the model; after that, Tailscale
  only, no port forwarding. Strong login password (Screen Sharing and SSH use it), or SSH keys
  with password login off.

---

## Suggested order for Dec 3

1. Commit and push the rest (§1, and the branches in §9.1 before moving Macs).
2. Finish `deevoemail` (§2), then the mailbox cutover (§3) — it unblocks mailbox setup on dev3.
3. Confirm `deevo_integration` (§4).
4. Decide `deevoflow_backend` and repoint `deevoflow_mcp_server` (§6, §7).
5. Report store filters (§5), then `deevo_admin` screens (§6).
6. Go through the decisions (§8) and update the prompts' defaults where you choose differently.
