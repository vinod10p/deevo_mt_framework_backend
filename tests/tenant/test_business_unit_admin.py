"""Business unit admin — schema and service rules (step 10, no database)."""

from __future__ import annotations

from collections.abc import Iterator
from unittest.mock import MagicMock, patch

import pytest
from fastapi import HTTPException
from pydantic import ValidationError

from mtf.shared.deps import CurrentUser
from mtf.tenant.models.business_unit import BU_TYPE_ROOT, BU_TYPE_STORE, BusinessUnit
from mtf.tenant.schemas.business_unit import BusinessUnitCreate, BusinessUnitUpdate
from mtf.tenant.services.business_unit_admin import BusinessUnitAdminService

TENANT_ID = "01HZYJZGXM0KV0K4T8Y9ABCDE0"
ADMIN = CurrentUser("01HZYJZGXM0KV0K4T8Y9ADMIN1", "app_user", "tenant", TENANT_ID)
VERSION = b"\x00\x00\x00\x00\x00\x00\x07\xd1"

# --- schemas -------------------------------------------------------------------------------


@pytest.mark.parametrize(
    ("typed", "stored"), [(" mayfair ", "MAYFAIR"), ("bond-st_2", "BOND-ST_2")]
)
def test_codes_are_trimmed_and_upper_cased(typed: str, stored: str) -> None:
    assert BusinessUnitCreate(code=typed, name="Mayfair").code == stored


@pytest.mark.parametrize("code", ["", "   ", "-MAYFAIR", "MAY FAIR", "MAYFAIR!", "M" * 31])
def test_bad_codes_are_rejected(code: str) -> None:
    with pytest.raises(ValidationError):
        BusinessUnitCreate(code=code, name="Mayfair")


def test_root_cannot_be_created() -> None:
    with pytest.raises(ValidationError):
        BusinessUnitCreate(bu_type="root", code="HQ", name="HQ")


def test_country_and_currency_are_upper_cased() -> None:
    unit = BusinessUnitCreate(code="MAYFAIR", name="Mayfair", country="gb", currency="gbp")
    assert (unit.country, unit.currency, unit.bu_type) == ("GB", "GBP", "store")


# --- update rules --------------------------------------------------------------------------


def _unit(**values: object) -> BusinessUnit:
    defaults: dict[str, object] = {
        "id": "01HZYJZGXM0KV0K4T8Y9MAYFR1", "tenant_id": TENANT_ID, "bu_type": BU_TYPE_STORE,
        "code": "MAYFAIR", "name": "Mayfair", "city": "London", "sort_order": 2,
        "is_active": True, "row_version": VERSION,
    }
    return BusinessUnit(**(defaults | values))


@pytest.fixture
def service() -> Iterator[BusinessUnitAdminService]:
    service = BusinessUnitAdminService(MagicMock())
    patch.object(service, "_require_code_free").start()
    patch.object(service, "_commit", side_effect=lambda unit: unit).start()
    patch("mtf.tenant.services.business_unit_admin.audit_update").start()
    yield service
    patch.stopall()


def _update(service: BusinessUnitAdminService, unit: BusinessUnit, **changes: object):
    patch.object(service, "get_unit", return_value=unit).start()
    return service.update_unit(
        TENANT_ID, unit.id, BusinessUnitUpdate(row_version=VERSION, **changes), actor=ADMIN
    )


def _assert_conflict(call, message: str) -> None:
    with pytest.raises(HTTPException) as raised:
        call()
    assert raised.value.status_code == 409
    assert raised.value.detail["message"] == message


def test_changes_keep_only_sent_and_different_values() -> None:
    unit = _unit()
    sent = BusinessUnitUpdate(row_version=VERSION, name="Mayfair", code=None, city=None)
    # name is unchanged, an explicit null code means "no change", a null city clears it
    assert BusinessUnitAdminService._changes(unit, sent) == {"city": None}


def test_update_applies_changes_and_records_the_editor(service) -> None:
    unit = _update(service, _unit(), name="Mayfair Arcade", sort_order=5)
    assert (unit.name, unit.sort_order, unit.updated_by) == ("Mayfair Arcade", 5, ADMIN.user_id)
    service._require_code_free.assert_not_called()


def test_code_change_checks_the_code_is_free(service) -> None:
    _update(service, _unit(), code="bond")
    service._require_code_free.assert_called_once_with(
        TENANT_ID, "BOND", except_id="01HZYJZGXM0KV0K4T8Y9MAYFR1"
    )


def test_stale_row_version_is_a_conflict(service) -> None:
    unit = _unit(row_version=b"\x00" * 8)
    with pytest.raises(HTTPException) as raised:
        _update(service, unit, name="New")
    assert raised.value.status_code == 409


def test_root_accepts_only_a_new_name(service) -> None:
    root = _unit(bu_type=BU_TYPE_ROOT, code="COMPANY", name="London Jeweler")
    assert _update(service, root, name="LJ Group").name == "LJ Group"
    for change in ({"code": "HQ"}, {"is_active": False}, {"city": "Paris"}):
        _assert_conflict(
            lambda change=change: _update(service, _unit(bu_type=BU_TYPE_ROOT), **change),
            "The company unit (All stores) cannot be changed, except its name",
        )


@pytest.mark.parametrize(
    ("other_active_stores", "default_store_staff", "message"),
    [
        (0, 0, "The last active store cannot be deactivated"),
        (1, 3, "3 staff use this store as their default store"),
    ],
)
def test_deactivation_guards(
    service, other_active_stores: int, default_store_staff: int, message: str
) -> None:
    service._db.scalar.side_effect = [other_active_stores, default_store_staff]
    _assert_conflict(lambda: _update(service, _unit(), is_active=False), message)


def test_deactivation_allowed_when_another_store_is_open(service) -> None:
    service._db.scalar.side_effect = [1, 0]
    assert _update(service, _unit(), is_active=False).is_active is False


def test_reactivation_has_no_limit(service) -> None:
    assert _update(service, _unit(is_active=False), is_active=True).is_active is True
    service._db.scalar.assert_not_called()
