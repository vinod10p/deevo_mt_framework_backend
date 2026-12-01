# Cursor AI Skills for MTF

Reference document — rationale and setup for Cursor rules and skills in this repo.
**Implementation:** completed (see [.cursor/rules/](../.cursor/rules/) and [.cursor/skills/](../.cursor/skills/)). Last updated 2026-11-28 for business units, store-aware permissions and app-login grants.

---

## Are Cursor AI Skills Applicable Here?

**Short answer: Yes.** Skills are a good fit for `deevo_mt_framework_backend`, especially because this repo has **repo-specific workflows** that generic AI knowledge does not cover (SSMS-only DDL, no Alembic, per-schema grants for the app login, MTF layering, error-code shape, store-aware auth, integration-test gating).

You do **not** need skills to start developing—the app already runs and tests pass. Skills pay off when you want the agent to **reliably repeat multi-step procedures** without re-explaining context each session.

---

## What Skills Are (vs What You Already Have)

```mermaid
flowchart LR
  subgraph alwaysOn [Always-on context]
    Rules[".cursor/rules/*.mdc"]
    UserRules["User rules in Cursor settings"]
  end
  subgraph onDemand [On-demand context]
    Skills[".cursor/skills/*/SKILL.md"]
    Prompts["prompts/*.md"]
  end
  subgraph sourceOfTruth [Human docs]
    Conventions["docs/CONVENTIONS.md"]
    ProjectCtx["docs/PROJECT_CONTEXT.md"]
    DDL["sql/ scripts and DDL files"]
  end
  Agent[Cursor Agent]
  alwaysOn --> Agent
  onDemand -->|"loaded when task matches description"| Agent
  sourceOfTruth -->|"referenced by skills/rules"| Agent
```

| Mechanism | Purpose | This repo |
|-----------|---------|-----------|
| [CONVENTIONS.md](CONVENTIONS.md) | Authoritative coding rules (~800 lines) | Exists |
| [PROJECT_CONTEXT.md](PROJECT_CONTEXT.md) | Scope, current step, API mounts | Exists |
| **Cursor Rules** (`.cursor/rules/`) | Always-on or file-scoped conventions | **Set up** — `mtf-python.mdc` |
| **Cursor Skills** (`.cursor/skills/`) | Task-specific step-by-step workflows | **Set up** — 3 skills (see below) |

**Key distinction:**

- **Docs** = source of truth for humans and AI (keep these).
- **Rules** = “when editing `mtf/**/*.py`, always follow X” (thin pointer to CONVENTIONS).
- **Skills** = “when adding a tenant API endpoint, do steps 1–7 in order” (executable checklist + commands).

Skills should **not duplicate** CONVENTIONS.md. They should be **short workflows** that link to it.

---

## Why Skills Fit This Project

These are recurring, error-prone workflows where skills help:

1. **Schema change workflow** — numbered `sql/dev3_NN_*.sql` script run as `deevo_ddl` → **grants for `deevo_app`** → DDL files → SQLAlchemy models → Pydantic schemas → services → tests. Easy to skip a step (model↔DDL gaps are tracked in PROJECT_CONTEXT). The grant step is the easiest to miss: `deevo_app` already has `EXECUTE` on `rpt` ([../sql/dev3_15_app_login_grants.sql](../sql/dev3_15_app_login_grants.sql)), but a procedure in another schema or a new schema needs a grant script. Local runs connect as the owner, where nothing fails, so the skill checks the grant as `deevo_app` (`HAS_PERMS_BY_NAME`).

2. **Add a new MTF feature** — Fixed layering: `api/` → `services/` → models; flat `audit/` vs split domains; `Model.new(by=…)` for ids and standard columns; an audit row on every insert and update; soft-delete filters; error codes via `mtf/shared/exceptions.py`; `require_permission` and the tenant and store from the token. The stores admin code is the worked example.

3. **Integration testing** — `DEEVO_SKIP_DB_TESTS=1` for unit-only; `pytest -m integration` on `deevo_app_dev3` with six data-changing tests excluded; staff logins through `tests/staff_login.py` with a store; clean-up with `soft_delete_tenants`; `REVERT` after impersonating `deevo_app`.

4. **MTF vs product boundary** — Agent should not add product entity CRUD or product schemas here; `txn` is framework-owned screen metadata. Skills enforce scope checks from [PROJECT_CONTEXT.md](PROJECT_CONTEXT.md).

5. **Local dev ops** — Port 8000 conflicts, `uv sync --group dev`, suspended processes (Ctrl+Z vs Ctrl+C)—covered by `mtf-dev-and-test` skill.

---

## What to Put in Skills vs Rules vs Docs

| Content | Best home |
|---------|-----------|
| Full error-code catalog, JWT rules, table naming | [CONVENTIONS.md](CONVENTIONS.md) (unchanged) |
| “Always use `mtf.*` imports, never `app.*`” | `.cursor/rules/mtf-python.mdc` with `globs: mtf/**/*.py` |
| “How to add `POST /api/tenant/{id}/users`-style endpoint” | `.cursor/skills/mtf-add-api-endpoint/SKILL.md` |
| “After a DDL change, grant `deevo_app` and update these artifact types” | `.cursor/skills/mtf-schema-change/SKILL.md` |
| “How to run the dev3 integration suite and log in as staff in a test” | `.cursor/skills/mtf-dev-and-test/SKILL.md` |
| Current milestone / step status | [PROJECT_CONTEXT.md](PROJECT_CONTEXT.md) (human updates) |

**Anti-pattern:** A 500-line skill that copies CONVENTIONS.md—wastes context and goes stale.

---

## Implemented Skills

Project skills live in [`.cursor/skills/`](../.cursor/skills/) and travel with the repo.

| Skill | Trigger | Location |
|-------|---------|----------|
| **mtf-schema-change** | SSMS, DDL, new column or procedure, grants, alter table, model mismatch | [.cursor/skills/mtf-schema-change/](../.cursor/skills/mtf-schema-change/) |
| **mtf-add-api-endpoint** | New route, CRUD, framework feature (auth, tenant, audit, rpt, txn, nav) | [.cursor/skills/mtf-add-api-endpoint/](../.cursor/skills/mtf-add-api-endpoint/) |
| **mtf-dev-and-test** | Run server, tests, dev3 integration run, port in use | [.cursor/skills/mtf-dev-and-test/](../.cursor/skills/mtf-dev-and-test/) |

**Rule:** [.cursor/rules/mtf-python.mdc](../.cursor/rules/mtf-python.mdc) — applies when editing `mtf/**/*.py`: layering, ids, errors, framework schemas only, tenant and store from the token, `Model.new` and audit rows, no DDL or grants from Python.

### Optional (not yet implemented)

- **`mtf-audit-module`** — flat layout rules for completing audit module work
- **Personal skill** (`~/.cursor/skills/`) — generic FastAPI/uv workflows reused across repos

---

## Suggested Setup Order (for new repos or extensions)

1. **Add one thin Cursor Rule** pointing agents at CONVENTIONS + PROJECT_CONTEXT for all Python work (low effort, high baseline).
2. **Add one skill** for the workflow you do most (likely `mtf-schema-change` or `mtf-add-api-endpoint`).
3. **Expand only when a workflow fails twice**—avoid creating skills preemptively for every task.

Each skill: `SKILL.md` under 500 lines, third-person `description` with trigger terms, `disable-model-invocation: true` unless you want auto-load on every chat.

---

## Bottom Line

| Question | Answer |
|----------|--------|
| Applicable for MTF development? | **Yes** |
| Required to develop? | **No** — docs already work |
| Best use case here? | **Repeatable multi-step workflows** (DDL sync, new endpoints, integration tests) |
| Replace CONVENTIONS.md? | **No** — skills reference it |
| Share with team? | **Yes** — `.cursor/` is in the repo |

See also [README.md](../README.md) — "Cursor rules and skills" section for quick links.
