# Frontend security — what any frontend on `mtf` must handle

Updated: 2026-11-28 · Backend details: [security.md](security.md) · API contract:
[framework_guide.md](framework_guide.md) §5

This applies to every frontend that calls a host application built on `mtf` (admin app, staff
app, portal). Paths below are the framework's routes under the host's API prefix (`{API}`).

---

## 1. Responses the frontend must expect

| Situation | Response | What the frontend does |
|---|---|---|
| Access token issued before a backend release that changed tokens (no `sid` / `typ`) | **401** once | The normal refresh-on-401 flow recovers |
| Request after **logout**, or with an access token **replaced by a refresh** | **401** | Refresh once; if that fails, go to login |
| User **deactivated** or **removed from the tenant** | **401** (`"Membership inactive"` or `"Session expired or revoked"`) | Go to login |
| `POST {API}/auth/refresh` after removal from the tenant, a suspended tenant, or loss of access to the session's store | **401**, session ended | Go to login |
| `POST {API}/auth/login` after too many wrong passwords | **429** `AUTH_RATE_LIMITED` + `Retry-After: <seconds>` | Show "Too many sign-in attempts. Try again in N minutes", disable submit until then, never retry automatically |
| Staff login without a store, or with a store the user may not use | **401** `Store is required` / `You don't have access to this store` | Show the message on the login form |
| A screen or API the user has no permission for (e.g. audit logs for a tenant member) | **403** `AUTH_FORBIDDEN` | Show a "not permitted" state; hide the menu entry using `permissions` from `/auth/me` |
| `POST {API}/auth/refresh` with an **access** token | **401** | Never send the access token to refresh |

---

## 2. Rules

| # | Rule | Done when |
|---|---|---|
| R1 | **Second 401 after a refresh means access is gone.** Retry the original request once after a refresh; if it is 401 again, go to login instead of rejecting quietly | A removed staff user's next action lands on the login page |
| R2 | **Read `Retry-After` on a login 429.** It needs the host's CORS setup to expose the header (security.md §2.2, H4); until then fall back to "try again in 15 minutes" | Wrong password six times → message with a countdown |
| R3 | **Permissions come from `/auth/me`**, never from the token or the login response. Reload `/auth/me` after a store switch: permissions, menus and reports may differ per store | Menus match the user's grants in each store |
| R4 | **Clear cached data when the session's tenant or store changes** (logout, tenant mismatch, store switch): clear the query cache or reload | No data from the previous tenant or store is shown after a switch |
| R5 | **Production origins are exact `https://` origins** and listed in the backend's `DEEVO_ALLOWED_ORIGINS` (no path, no trailing `/`) | Production preflight succeeds |
| R6 | **Prefer the browser login routes** (`{API}/auth/browser/*`): the refresh token lives in an `HttpOnly`, `Secure`, `SameSite=Strict` cookie. If tokens are kept in `localStorage`, any XSS can steal the refresh token. Tell the backend team which mode you use (`DEEVO_CORS_ALLOW_CREDENTIALS`) | Decision confirmed in writing |
| R7 | **Security headers on the hosting platform**: Content-Security-Policy, `frame-ancestors 'none'` / `X-Frame-Options: DENY`, `X-Content-Type-Options: nosniff`, `Referrer-Policy`, `Strict-Transport-Security` (template below) | Headers present in staging; CSP tested first as report-only |
| R8 | **No developer tools or mocks in production builds**: query devtools only in development, mock service workers not deployed | Production bundle has neither |
| R9 | **No saved sessions or passwords in git**: end-to-end test logins read credentials from environment variables, and saved browser state (e.g. `playwright/.auth/`) is git-ignored | `git ls-files` shows no saved auth state |
| R10 | **Keep dependencies patched**: `npm audit --omit=dev` clean; CLIs in `devDependencies`; CI actions pinned to commit SHAs | Audit clean in CI |
| R11 | **Logout calls the API before clearing local state**: the backend really revokes the session | Logout works even if the API call fails |

Sketch for R1 and R2 (axios; adapt to the app):

```ts
// login — in onError / catch
if (axios.isAxiosError(err) && err.response?.status === 429) {
  const seconds = Number(err.response.headers['retry-after']) || 900
  setLockedUntil(Date.now() + seconds * 1000) // drive a countdown + disabled button
  return
}

// api client — response interceptor, before the refresh logic
if (error.response?.status === 401 && original._retry) {
  // Refreshed already and still unauthorized: access was revoked.
  redirectToLogin()
  return Promise.reject(error)
}
```

### Security headers — starting point

Replace `https://api.example.com` with the real API origin and test in staging; a too-strict
CSP breaks the app, so start with `Content-Security-Policy-Report-Only` if unsure.

```
Content-Security-Policy: default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; connect-src 'self' https://api.example.com; frame-ancestors 'none'; base-uri 'self'; form-action 'self'; object-src 'none'
X-Frame-Options: DENY
X-Content-Type-Options: nosniff
Referrer-Policy: strict-origin-when-cross-origin
Permissions-Policy: camera=(), microphone=(), geolocation=()
Strict-Transport-Security: max-age=31536000; includeSubDomains
```

---

## 3. Also check

- No `dangerouslySetInnerHTML`, `eval` or `innerHTML` with server data; user text renders as
  plain text.
- CSV / Excel exports neutralise spreadsheet formulas (cells starting with `=`, `+`, `-`, `@`).
- Refresh uses a separate HTTP client and a queue, so a 401 never loops.
- No open-redirect parameters (`returnTo`, `next`) that accept outside URLs.
