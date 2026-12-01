"""Store access rules (decisions 21–22) and login-store errors (decision 6) — no database."""

from __future__ import annotations

from unittest.mock import MagicMock, patch

import pytest

from mtf.tenant.models.business_unit import BU_TYPE_ROOT, BU_TYPE_STORE, BusinessUnit
from mtf.tenant.services.business_unit_service import (
    AllowedUnits,
    BusinessUnitService,
    StoreAccessError,
)
from tests.conftest import TEST_BUSINESS_UNIT_ID

ROOT = BusinessUnit(id=TEST_BUSINESS_UNIT_ID, bu_type=BU_TYPE_ROOT, code="COMPANY")
MAIN = BusinessUnit(id="BU-MAIN", bu_type=BU_TYPE_STORE, code="MAIN")
MAYFAIR = BusinessUnit(id="BU-MAYFAIR", bu_type=BU_TYPE_STORE, code="MAYFAIR")
KNIGHTSBRIDGE = BusinessUnit(id="BU-KNIGHTSBRIDGE", bu_type=BU_TYPE_STORE, code="KNIGHTSBRIDGE")
ALL_UNITS = (ROOT, MAIN, MAYFAIR, KNIGHTSBRIDGE)
EVERY_CODE = {unit.code for unit in ALL_UNITS}


def _open_codes(allowed: AllowedUnits) -> set[str]:
    return {unit.code for unit in ALL_UNITS if allowed.allows(unit)}


def test_tenant_admin_reaches_every_store_and_all_stores() -> None:
    assert _open_codes(AllowedUnits.for_admin(ROOT.id)) == EVERY_CODE


@pytest.mark.parametrize(
    ("listed", "expected"),
    [
        pytest.param({MAYFAIR.id}, {"MAYFAIR"}, id="one-store"),
        pytest.param({MAYFAIR.id, KNIGHTSBRIDGE.id}, {"MAYFAIR", "KNIGHTSBRIDGE"}, id="two-stores"),
        pytest.param(set(), set(), id="no-stores"),
    ],
)
def test_member_reaches_only_listed_stores(listed: set[str], expected: set[str]) -> None:
    assert _open_codes(AllowedUnits.for_stores(ROOT.id, listed)) == expected


def test_root_in_a_member_list_never_opens_all_stores() -> None:
    allowed = AllowedUnits.for_stores(ROOT.id, {ROOT.id, MAIN.id})
    assert allowed.store_ids == {MAIN.id}
    assert allowed.allows(ROOT) is False


def _service(*, admin: bool, listed: list[str]) -> BusinessUnitService:
    db = MagicMock()
    db.scalars.return_value = listed
    service = BusinessUnitService(db)
    service.is_tenant_admin = MagicMock(return_value=admin)  # type: ignore[method-assign]
    return service


@patch("mtf.tenant.services.business_unit_service.root_unit_id", return_value=ROOT.id)
def test_admin_needs_no_list(_root: MagicMock) -> None:
    service = _service(admin=True, listed=[])
    assert service.allowed_units_for_staff("t", "u") == AllowedUnits.for_admin(ROOT.id)
    service._db.scalars.assert_not_called()  # type: ignore[attr-defined]


@patch("mtf.tenant.services.business_unit_service.root_unit_id", return_value=ROOT.id)
def test_member_gets_their_list_and_no_fallback(_root: MagicMock) -> None:
    assert _service(admin=False, listed=[MAYFAIR.id]).allowed_units_for_staff(
        "t", "u"
    ) == AllowedUnits.for_stores(ROOT.id, {MAYFAIR.id})
    assert _service(admin=False, listed=[]).allowed_units_for_staff(
        "t", "u"
    ) == AllowedUnits.for_stores(ROOT.id, set())


def test_no_users_means_no_admin_query() -> None:
    db = MagicMock()
    assert BusinessUnitService(db).tenant_admin_ids("t", []) == set()
    db.scalars.assert_not_called()


def _resolver(unit: BusinessUnit | None, allowed: AllowedUnits) -> BusinessUnitService:
    service = BusinessUnitService(MagicMock())
    service.get_active_by_code = MagicMock(return_value=unit)  # type: ignore[method-assign]
    service.allowed_units_for_staff = MagicMock(return_value=allowed)  # type: ignore[method-assign]
    return service


@pytest.mark.parametrize("code", [None, "", "   "])
def test_missing_store_is_required(code: str | None) -> None:
    with pytest.raises(StoreAccessError) as raised:
        _resolver(MAIN, AllowedUnits.for_admin(ROOT.id)).resolve_login_unit("t", "u", code)
    assert raised.value.reason == "store_required"
    assert str(raised.value) == "Store is required"


@pytest.mark.parametrize(
    ("unit", "allowed"),
    [
        pytest.param(
            None, AllowedUnits.for_admin(ROOT.id), id="unknown-inactive-deleted-or-other-tenant"
        ),
        pytest.param(
            MAYFAIR, AllowedUnits.for_stores(ROOT.id, {KNIGHTSBRIDGE.id}), id="store-not-listed"
        ),
        pytest.param(
            ROOT, AllowedUnits.for_stores(ROOT.id, {MAYFAIR.id}), id="all-stores-for-member"
        ),
    ],
)
def test_every_store_failure_is_the_same_error(
    unit: BusinessUnit | None, allowed: AllowedUnits
) -> None:
    with pytest.raises(StoreAccessError) as raised:
        _resolver(unit, allowed).resolve_login_unit("t", "u", "ANY")
    assert raised.value.reason == "store_denied"
    assert str(raised.value) == "You don't have access to this store"


def test_allowed_store_is_returned() -> None:
    service = _resolver(MAYFAIR, AllowedUnits.for_stores(ROOT.id, {MAYFAIR.id}))
    assert service.resolve_login_unit("t", "u", " mayfair ") is MAYFAIR
    service.get_active_by_code.assert_called_once_with("t", " mayfair ")  # type: ignore[attr-defined]
