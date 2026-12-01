"""Live SQL Server — company admins manage their stores (prompt step 10).

Uses the ``staff`` fixture: a fresh tenant with COMPANY + MAIN and one admin, who holds
``api.tenant.business_unit.update`` through ``tenant_admin`` (``sql/dev3_14``).
"""

from __future__ import annotations

import pytest
from fastapi.testclient import TestClient
from sqlalchemy import select

from mtf.audit.models import AuditLog
from mtf.shared.database import SessionLocal
from mtf.tenant.business_units import FIRST_STORE_CODE, ROOT_UNIT_CODE
from tests.cleanup import soft_delete_users
from tests.staff_login import PASSWORD, login_staff, staff_headers

pytestmark = pytest.mark.integration

URL = "/api/tenant/business-units"


@pytest.fixture
def admin(client: TestClient, staff: dict) -> dict[str, str]:
    return staff_headers(client, staff["email"], staff["tenant_id"])


def _add(client: TestClient, headers: dict, code: str, **fields) -> dict:
    r = client.post(URL, json={"code": code, "name": code.title(), **fields}, headers=headers)
    assert r.status_code == 201, r.text
    return r.json()


def _patch(client: TestClient, headers: dict, unit: dict, **changes):
    return client.patch(
        f"{URL}/{unit['id']}", json={"row_version": unit["row_version"], **changes},
        headers=headers,
    )


def _codes(client: TestClient, headers: dict) -> list[str]:
    r = client.get(URL, headers=headers)
    assert r.status_code == 200, r.text
    return [unit["code"] for unit in r.json()]


def _login(client: TestClient, staff: dict, store: str):
    body = {
        "email": staff["email"], "password": PASSWORD, "tenant_id": staff["tenant_id"],
        "business_unit_code": store, "created_from": "web",
    }
    return client.post("/api/auth/login", json=body)


def test_admin_adds_stores_without_a_limit(client: TestClient, staff: dict, admin: dict) -> None:
    mayfair = _add(client, admin, " mayfair ", city="London", currency="gbp")
    assert (mayfair["code"], mayfair["bu_type"], mayfair["currency"]) == ("MAYFAIR", "store", "GBP")
    assert mayfair["parent_id"] is not None and mayfair["sort_order"] == 2
    _add(client, admin, "BOND")
    _add(client, admin, "KNIGHTSBRIDGE", bu_type="warehouse")
    assert _codes(client, admin) == [
        ROOT_UNIT_CODE, FIRST_STORE_CODE, "MAYFAIR", "BOND", "KNIGHTSBRIDGE",
    ]

    duplicate = client.post(URL, json={"code": "mayfair", "name": "Again"}, headers=admin)
    assert duplicate.status_code == 409
    assert duplicate.json()["detail"]["code"] == "TENANT_BUSINESS_UNIT_CONFLICT"

    assert _login(client, staff, "MAYFAIR").status_code == 200
    me = client.get("/api/auth/me", headers=admin).json()
    assert me["multi_store"] is True

    with SessionLocal() as db:
        audit = db.scalars(
            select(AuditLog).where(
                AuditLog.table_name == "business_unit", AuditLog.record_id == mayfair["id"]
            )
        ).one()
    assert (audit.action, audit.tenant_id) == ("insert", staff["tenant_id"])


def test_renamed_code_is_the_one_to_log_in_with(
    client: TestClient, staff: dict, admin: dict
) -> None:
    unit = _add(client, admin, "MAYFAIR")
    r = _patch(client, admin, unit, code="mayfair_w", name="Mayfair West")
    assert r.status_code == 200, r.text
    assert (r.json()["code"], r.json()["name"]) == ("MAYFAIR_W", "Mayfair West")
    assert _login(client, staff, "MAYFAIR_W").status_code == 200
    assert _login(client, staff, "MAYFAIR").json()["detail"]["message"] == (
        "You don't have access to this store"
    )


def test_deactivate_ends_sessions_there_and_reactivate_reopens(
    client: TestClient, staff: dict, admin: dict
) -> None:
    unit = _add(client, admin, "MAYFAIR")
    there = login_staff(client, staff["email"], staff["tenant_id"], store="MAYFAIR")

    closed = _patch(client, admin, unit, is_active=False)
    assert closed.status_code == 200, closed.text
    refresh = client.post("/api/auth/refresh", json={"refresh_token": there["refresh_token"]})
    assert refresh.status_code == 401
    assert _login(client, staff, "MAYFAIR").status_code == 401
    assert "MAYFAIR" in _codes(client, admin)  # still listed, inactive
    active = client.get(URL, params={"include_inactive": False}, headers=admin).json()
    assert "MAYFAIR" not in [u["code"] for u in active]

    reopened = _patch(client, admin, closed.json(), is_active=True)
    assert reopened.status_code == 200, reopened.text
    assert _login(client, staff, "MAYFAIR").status_code == 200


def test_guards_for_the_root_and_the_last_store(
    client: TestClient, staff: dict, admin: dict
) -> None:
    units = {u["code"]: u for u in client.get(URL, headers=admin).json()}
    root, main = units[ROOT_UNIT_CODE], units[FIRST_STORE_CODE]

    renamed = _patch(client, admin, root, name="Renamed Company")
    assert renamed.status_code == 200, renamed.text
    for change in ({"code": "HQ"}, {"is_active": False}):
        r = _patch(client, admin, renamed.json(), **change)
        assert r.status_code == 409, r.text
        assert r.json()["detail"]["message"] == (
            "The company unit (All stores) cannot be changed, except its name"
        )

    last = _patch(client, admin, main, is_active=False)
    assert last.status_code == 409
    assert last.json()["detail"]["message"] == "The last active store cannot be deactivated"

    _add(client, admin, "MAYFAIR")
    in_use = _patch(client, admin, main, is_active=False)  # MAIN is the admin's default store
    assert in_use.status_code == 409
    assert in_use.json()["detail"]["message"] == "1 staff use this store as their default store"

    stale = _patch(client, admin, {**main, "row_version": renamed.json()["row_version"]}, name="X")
    assert stale.status_code == 409

    missing = client.get(f"{URL}/01HZYJZGXM0KV0K4T8Y9NOSUCH", headers=admin)
    assert missing.status_code == 404
    assert missing.json()["detail"]["code"] == "TENANT_BUSINESS_UNIT_NOT_FOUND"


def test_default_store_on_the_staff_form_and_access(
    client: TestClient, staff: dict, admin: dict, system_auth_headers: dict[str, str]
) -> None:
    mayfair = _add(client, admin, "MAYFAIR")
    units = {u["code"]: u for u in client.get(URL, headers=admin).json()}
    email = f"clerk-{staff['email']}"
    user_ids: list[str] = []
    try:
        root_default = client.post(
            "/api/tenant/users", headers=admin,
            json={"email": email, "password": PASSWORD, "role": "member",
                  "default_business_unit_id": units[ROOT_UNIT_CODE]["id"]},
        )
        assert root_default.status_code == 409, root_default.text

        created = client.post(
            "/api/tenant/users", headers=admin,
            json={"email": email, "password": PASSWORD, "role": "member",
                  "default_business_unit_id": mayfair["id"]},
        )
        assert created.status_code == 201, created.text
        user_ids.append(created.json()["user_id"])
        assert created.json()["default_business_unit_id"] == mayfair["id"]
        clerk = login_staff(client, email, staff["tenant_id"], store="MAYFAIR")
        assert clerk["business_unit_code"] == "MAYFAIR"

        # A member without the permission is refused; a system user may manage any tenant.
        denied = client.get(URL, headers={"Authorization": f"Bearer {clerk['access_token']}"})
        assert denied.status_code == 403
        system = client.get(
            f"/api/tenant/{staff['tenant_id']}/business-units", headers=system_auth_headers
        )
        assert system.status_code == 200, system.text
        assert "MAYFAIR" in [u["code"] for u in system.json()]
    finally:
        soft_delete_users(*user_ids)
