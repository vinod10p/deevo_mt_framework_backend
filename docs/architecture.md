# Architecture — how a platform is built on `mtf`

Status: **recommended pattern** · Updated: 2026-11-28 · Companion docs:
[framework_guide.md](framework_guide.md) (how to mount the framework), [security.md](security.md)

`mtf` is a generic framework package. It knows nothing about any product. This document
describes the shape a platform built on it should take: how product packages sit next to the
framework, how they are deployed, how the database is shared, and how releases are kept safe
when most code is written by AI tools.

Names below are placeholders: `orders` and `billing` stand for any two product modules, and
`host_api` for the one application that mounts them.

---

## 1. Goals

| Goal | What it means in practice |
|---|---|
| **Independent product modules** | Product modules do not depend on each other. Each depends only on platform packages (`mtf`, and any shared integration package) |
| **Independent release schedules** | A module can be released without releasing the others |
| **Frozen modules stay safe** | Once a module is in production, developing another one must not change it, and that must be provable |
| **AI-written code** | Line-by-line review cannot be the main safety net; automated, tamper-resistant checks are |
| **One deployment** | A single host application serves the frontends and mounts every package |

---

## 2. Decision summary

1. **One repo per package**, released as versioned Python packages.
2. **The host application is the only deployable**: a thin composition app that pins exact
   versions of every package and mounts their routers. It can also run a **worker** process
   (same image) for background and heavy jobs.
3. **Dependencies point down only:** product modules → shared platform packages → `mtf`.
   Product modules never import each other.
4. **One SQL Server database, one schema and one database login per module.**
5. **"Frozen" is enforced by CI**, not by convention.
6. **Critical rules are enforced in the database**, so even wrong code cannot break them.

---

## 3. Packages

| Package | Kind | Depends on |
|---|---|---|
| `mtf` (this repo) | Platform framework | — |
| Shared integration package (optional) | Platform package: messaging providers, credentials, retries | `mtf` |
| Product modules (`orders`, `billing`, …) | Domain packages | `mtf`, shared packages |
| `host_api` | **Deployable app** | all of the above, exact pins; `main.py`, worker entry point, lock file, almost no business logic |
| Frontends | One per user scope (admin, staff, portal) | `host_api` only |

Naming rule: the **package name, database schema, database login and settings prefix match**
(`orders` → schema `orders`, login `orders_app`, settings `ORDERS_*`), and names are spelled
out, not abbreviated.

Each package repo holds its `pyproject.toml`, its source package, its own tests (including a
protected critical suite, §8), the SQL scripts for its own schema, and an `AGENTS.md` /
`CLAUDE.md` describing its boundaries for AI tools.

---

## 4. Dependency rules

```
   orders     billing     …            ← independent product modules
        \       |       /
     shared platform packages          ← optional; publish events, offer send()
                |
               mtf                      ← auth, tenant, business units, RBAC, audit, reports, screens, menus
```

1. **Product modules never import each other.** A feature that needs two modules is wired in
   the host or through events.
2. **`mtf` and shared packages never know about products.** They publish events and offer
   services; products subscribe and call them.
3. **Events use an outbox table**, written in the same transaction as the change and consumed by
   the worker. Event payloads are a versioned, documented contract.
4. **Enforced in CI** with [import-linter](https://github.com/seddonym/import-linter) in the
   host (and each package):

```toml
[tool.importlinter]
root_packages = ["orders", "billing", "mtf"]

[[tool.importlinter.contracts]]
name = "Product modules are independent"
type = "independence"
modules = ["orders", "billing"]

[[tool.importlinter.contracts]]
name = "Layers point down"
type = "layers"
layers = ["orders | billing", "mtf"]
```

---

## 5. Runtime

```
                    one public URL
                          │
                 host_api  (API process)
   mounts: /auth, /tenant, /audit, /reports, /screens, /nav (mtf) · /orders · /billing · …
                          │
                 host_api  (worker process, same image)
          outbox consumers, scheduled jobs, heavy or long-running work
```

Rules for packages mounted into the host:

1. A package contributes **only** its routers (and worker tasks): no global middleware, no
   settings changes, no monkeypatching, no startup hooks that touch shared state. Middleware
   lives only in the host (see [framework_guide.md](framework_guide.md) §4).
2. The host has a **composed-app snapshot test**: the full list of routes and the middleware
   stack must match an approved snapshot.
3. **Heavy or long-running work never runs in the API process**; it goes to the worker.
4. Enabled modules are configurable, which keeps the split in §10 possible.

---

## 6. Data

| Rule | Detail |
|---|---|
| One database, one schema per module | `mtf` owns `auth`, `tenant`, `audit`, `rpt`, `txn`, `nav` (and `email` for the optional mailbox connection). Every other schema belongs to one product module |
| One database login per module | Each package builds its own SQLAlchemy engine from its own credentials, even inside one process |
| Write only your own schema | A module's login writes only its own schema. A bug elsewhere cannot write to it |
| Read others only through views | Modules publish read views; other modules get **read-only** grants on those views, never on raw tables |
| mtf's own login | `deevo_app`: table rights on mtf's schemas and `EXECUTE` on schema `rpt` only (reports and lookups are procedures there; `sql/dev3_15_app_login_grants.sql`). Never database-wide EXECUTE; the audit log is append-only for it |
| Procedures are granted per schema | A module grants its own login `EXECUTE` on its own schema (`GRANT EXECUTE ON SCHEMA::orders TO orders_app`). Test as that login: an owner login hides a missing grant (error 229) |
| Everyone reads auth / tenant | Every login can read `auth.session`, `auth.tenant_user`, `tenant.*`, as required by `mtf.get_current_user` |
| No foreign keys between modules | Product tables reference only `mtf`'s tenant, business unit, account and user keys |
| Scripts per package | A package changes only its own schema; DDL runs with the DDL login, never the app login |
| Expand / contract changes | Add → migrate → remove in a later release, so code can always be rolled back without a database rollback |

---

## 7. Versioning and releases

1. **Semantic versioning** for every package; breaking changes only in a major version, after a
   deprecation period.
2. **Packages declare ranges; the host pins exact versions** with hashes in its lock file.
3. **Distribution:** git tags first (`uv.lock` pins the commit); a private index later.
4. **Signed release tags**, protected `main` in every repo, required reviews.
5. **Automated bump PRs** (Renovate or Dependabot) in the host, each a normal, gated PR.

---

## 8. Freeze policy and quality gates

A module is **frozen** when its repo accepts only deliberate, reviewed releases and the host
keeps it on a fixed version. Unfreezing means a new version of the module itself, or any change
in its dependency tree (`mtf`, shared packages, third-party libraries).

**Checks in the host's CI — a release fails if any fails:**

| # | Check | Proves |
|---|---|---|
| F1 | **Lock-file check:** each frozen module's dependency tree is unchanged in the lock file | Changing another module did not change what the frozen one runs on |
| F2 | **Frozen suites:** each frozen module's tests run from its release tag against the exact lock file | Its behaviour is unchanged in the composed app |
| F3 | **Composed-app snapshot** (§5) | No package changed routes or middleware it does not own |
| F4 | **Database grants check:** each module login has exactly its approved grants | Nothing gained write access to a frozen schema |
| F5 | **Deploy record:** image digest + lock-file hash + package versions per release | "This module has not changed since v1.0.0" is checkable |
| F6 | **Smoke tests per frozen module** in staging | It works end to end before traffic moves |

**Quality gates for AI-written code (every repo):**

| Gate | Why |
|---|---|
| **Small PRs, one concern each** | A focused diff can be reviewed |
| **Protected critical tests** (`tests/critical/` under CODEOWNERS): auth, permissions, tenant and store isolation, money calculations. AI may add tests, not edit these | The typical AI failure is weakening a test so wrong code passes |
| **"Fails before, passes after" evidence** for every fix | Proves the test tests the change |
| **Independent AI review** by a different model or tool | Does not share the author's blind spots |
| **Risk-based human review** for auth / permissions, database scripts, money math, settings defaults and any deleted or loosened test | Human attention goes where it matters |

**CI pipeline:** lint and type check, import-linter; secret scan, dependency audit, static
analysis; unit and critical tests; an **authorization matrix** (every endpoint × every role ×
expected status); an **API contract diff** (saved `openapi.json` vs new); the live-database
integration suite, which must be green.

---

## 9. Release and operations

| Area | Practice |
|---|---|
| Staging | Production-like (anonymised) data |
| Deploy | Deploy to a staging slot → smoke tests (F6) → swap |
| Rollback | Swap back; redeploying a previous release is exact because versions are pinned |
| Feature flags | New behaviour for one internal tenant first, then everyone |
| Monitoring | Alerts on 5xx and on 401 / 403 / 429 spikes after a release; unusual audit-log activity (mass updates, permission changes) |
| Production settings | The checklist in [security.md](security.md) §1; the app refuses to start if they are unsafe |

---

## 10. Splitting a module out later

One host deployment shares one process and one set of library versions between modules. If a
module needs **process isolation** (load, failures, different library versions), run the
**same image twice** with different enabled modules, and route that module's URL prefix to the
second instance; the frontend still sees one URL.

This works because packages contribute only routers (§5) and each module has its own database
login (§6). Split a module into its own service when it needs separate library versions, its
own scaling, failure isolation the worker does not give, a separate team, or compliance
isolation.
