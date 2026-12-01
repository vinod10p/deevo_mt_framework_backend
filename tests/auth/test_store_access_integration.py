"""Live SQL Server — store access separate from roles (decisions 21–26, step 11).

The ``staff`` tenant's admin creates a clerk with stores MAYFAIR and KNIGHTSBRIDGE and gives
them one custom role, assigned without a store. The role grants ``menu.admin_users.view``,
which the admin holds, so the no-escalation rule allows it.
"""

from __future__ import annotations

from collections.abc import Iterator

import pytest
from fastapi.testclient import TestClient
from sqlalchemy import select

from mtf.audit.models import AuditLog
from mtf.shared.database import SessionLocal
from mtf.tenant.business_units import root_unit_id
from tests.business_unit_fixtures import add_stores
from tests.cleanup import soft_delete_users
from tests.staff_login import PASSWORD, bearer, login_staff, staff_headers
from tests.tenant.rbac_fixtures import custom_role, unique

pytestmark = pytest.mark.integration

PERMISSION = "menu.admin_users.view"


def _create_user(client: TestClient, headers: dict, *, role: str = "member", **body) -> dict:
    email = f"{unique('acc')}@example.com"
    r = client.post(
        "/api/tenant/users",
        headers=headers,
        json={"email": email, "password": PASSWORD, "role": role, "first_name": "T", **body},
    )
    assert r.status_code == 201, r.text
    return r.json() | {"email": email}


@pytest.fixture
def world(client: TestClient, staff: dict) -> Iterator[dict]:
    tenant_id = staff["tenant_id"]
    headers = staff_headers(client, staff["email"], tenant_id)
    stores = add_stores(tenant_id, "MAYFAIR", "KNIGHTSBRIDGE")
    with SessionLocal() as db:
        stores["COMPANY"] = root_unit_id(db, tenant_id)
    clerk = _create_user(
        client,
        headers,
        business_unit_ids=[stores["MAYFAIR"], stores["KNIGHTSBRIDGE"]],
        default_business_unit_id=stores["MAYFAIR"],
    )
    role = custom_role(client, headers, "store_clerk", [PERMISSION])
    r = client.post(
        f"/api/tenant/users/{clerk['user_id']}/roles", json={"role_id": role["id"]}, headers=headers
    )
    assert r.status_code == 201, r.text
    created = [clerk["user_id"]]
    yield {
        "client": client,
        "headers": headers,
        "tenant_id": tenant_id,
        "admin": staff,
        "clerk": clerk,
        "role_id": role["id"],
        "stores": stores,
        "created": created,
    }
    soft_delete_users(*created)


def _login(world: dict, user: dict, store: str):
    return world["client"].post(
        "/api/auth/login",
        json={
            "email": user["email"],
            "password": PASSWORD,
            "tenant_id": world["tenant_id"],
            "business_unit_code": store,
        },
    )


def _user(world: dict, user_id: str) -> dict:
    r = world["client"].get(f"/api/tenant/users/{user_id}", headers=world["headers"])
    assert r.status_code == 200, r.text
    return r.json()


def _patch_user(world: dict, user_id: str, **body):
    row_version = _user(world, user_id)["row_version"]
    return world["client"].patch(
        f"/api/tenant/users/{user_id}",
        json={"row_version": row_version, **body},
        headers=world["headers"],
    )


def test_clerk_uses_both_stores_with_the_same_permissions(world: dict) -> None:
    client, clerk = world["client"], world["clerk"]
    for store in ("MAYFAIR", "KNIGHTSBRIDGE"):
        token = login_staff(client, clerk["email"], world["tenant_id"], store=store)
        me = client.get("/api/auth/me", headers=bearer(token["access_token"])).json()
        assert me["business_unit"]["code"] == store
        assert PERMISSION in me["permissions"]
        assert {unit["code"] for unit in me["business_units"]} == {"MAYFAIR", "KNIGHTSBRIDGE"}
    for store in ("MAIN", "COMPANY"):
        r = _login(world, clerk, store)
        assert r.status_code == 401, r.text
        assert r.json()["detail"]["message"] == "You don't have access to this store"


def test_user_row_returns_the_list(world: dict) -> None:
    row = _user(world, world["clerk"]["user_id"])
    stores = world["stores"]
    assert row["business_unit_ids"] == [stores["MAYFAIR"], stores["KNIGHTSBRIDGE"]]
    assert row["default_business_unit_id"] == stores["MAYFAIR"]
    assert row["all_business_units"] is False


def test_role_without_a_store_is_held_at_the_root(world: dict) -> None:
    client, clerk = world["client"], world["clerk"]
    r = client.get(f"/api/tenant/users/{clerk['user_id']}/roles", headers=world["headers"])
    [held] = [row for row in r.json() if row["role_id"] == world["role_id"]]
    assert held["business_unit_id"] == world["stores"]["COMPANY"]


def test_role_at_a_store_the_user_lacks_is_refused(world: dict) -> None:
    other_role = custom_role(world["client"], world["headers"], "other", [PERMISSION])
    r = world["client"].post(
        f"/api/tenant/users/{world['clerk']['user_id']}/roles",
        json={"role_id": other_role["id"], "business_unit_id": world["stores"]["MAIN"]},
        headers=world["headers"],
    )
    assert r.status_code == 409, r.text
    assert r.json()["detail"] == {
        "code": "AUTH_USER_ROLE_CONFLICT",
        "message": "The staff member has no access to this store",
    }


def test_removing_a_store_ends_the_session_there(world: dict) -> None:
    client, clerk, stores = world["client"], world["clerk"], world["stores"]
    there = login_staff(client, clerk["email"], world["tenant_id"], store="KNIGHTSBRIDGE")
    elsewhere = login_staff(client, clerk["email"], world["tenant_id"], store="MAYFAIR")

    r = _patch_user(world, clerk["user_id"], business_unit_ids=[stores["MAYFAIR"]])
    assert r.status_code == 200, r.text
    assert r.json()["business_unit_ids"] == [stores["MAYFAIR"]]

    assert client.get("/api/auth/me", headers=bearer(there["access_token"])).status_code == 401
    refresh = client.post("/api/auth/refresh", json={"refresh_token": there["refresh_token"]})
    assert refresh.status_code == 401
    assert client.get("/api/auth/me", headers=bearer(elsewhere["access_token"])).status_code == 200
    assert _login(world, clerk, "KNIGHTSBRIDGE").status_code == 401


def test_omitted_list_is_kept_and_a_stale_version_is_refused(world: dict) -> None:
    clerk = world["clerk"]
    before = _user(world, clerk["user_id"])
    r = _patch_user(world, clerk["user_id"], first_name="Renamed")
    assert r.status_code == 200, r.text
    assert r.json()["business_unit_ids"] == before["business_unit_ids"]

    stale = world["client"].patch(
        f"/api/tenant/users/{clerk['user_id']}",
        json={"row_version": before["row_version"], "business_unit_ids": []},
        headers=world["headers"],
    )
    assert stale.status_code == 409
    assert stale.json()["detail"]["code"] == "TENANT_USER_CONFLICT"


@pytest.mark.parametrize(
    ("body", "message"),
    [
        ({"business_unit_ids": []}, "A staff member needs at least one store"),
        (
            {"default_business_unit_id": "MAIN"},
            "The default store must be one of the staff member's stores",
        ),
        (
            {"business_unit_ids": ["COMPANY"]},
            "All stores is not a store; tenant admins have every store automatically",
        ),
    ],
    ids=["empty-list", "default-outside-list", "all-stores"],
)
def test_invalid_lists_are_refused(world: dict, body: dict, message: str) -> None:
    stores = world["stores"]
    resolved = {
        key: [stores[code] for code in value] if isinstance(value, list) else stores[value]
        for key, value in body.items()
    }
    r = _patch_user(world, world["clerk"]["user_id"], **resolved)
    assert r.status_code == 409, r.text
    assert r.json()["detail"] == {"code": "TENANT_BUSINESS_UNIT_CONFLICT", "message": message}


def test_admin_reaches_a_new_store_and_all_stores(world: dict) -> None:
    soho = add_stores(world["tenant_id"], "SOHO")["SOHO"]
    admin = world["admin"]
    for store in ("SOHO", "COMPANY"):
        assert _login(world, admin, store).status_code == 200
    row = _user(world, admin["user_id"])
    assert row["all_business_units"] is True
    assert soho not in row["business_unit_ids"]


def test_admin_demoted_to_member_keeps_a_store(world: dict) -> None:
    second = _create_user(world["client"], world["headers"], role="admin")
    world["created"].append(second["user_id"])
    assert _user(world, second["user_id"])["all_business_units"] is True

    r = _patch_user(world, second["user_id"], role="member")
    assert r.status_code == 200, r.text
    row = r.json()
    assert row["all_business_units"] is False
    assert row["business_unit_ids"] == [row["default_business_unit_id"]]
    assert _login(world, second, "MAIN").status_code == 200
    assert _login(world, second, "COMPANY").status_code == 401


def test_list_changes_are_audited(world: dict) -> None:
    clerk = world["clerk"]
    _patch_user(world, clerk["user_id"], business_unit_ids=[world["stores"]["MAYFAIR"]])
    with SessionLocal() as db:
        actions = db.scalars(
            select(AuditLog.action).where(
                AuditLog.tenant_id == world["tenant_id"],
                AuditLog.table_name == "tenant_user_business_unit",
            )
        ).all()
    assert actions.count("insert") == 2  # both stores at create
    assert actions.count("delete") == 1  # KNIGHTSBRIDGE removed
