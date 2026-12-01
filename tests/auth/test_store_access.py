"""Store access lists (decisions 21–26, step 11) — rules and writes, no database."""

from __future__ import annotations

from unittest.mock import MagicMock, patch

import pytest
from fastapi import HTTPException

from mtf.audit.models import AuditLog
from mtf.auth.models.session import AuthSession
from mtf.auth.models.tenant_user import TenantUser
from mtf.auth.models.tenant_user_business_unit import TenantUserBusinessUnit
from mtf.auth.services.store_access import STORE_ACCESS_REMOVED, StoreAccessService
from mtf.auth.services.tenant_user import TenantUserService
from mtf.tenant.models.business_unit import BU_TYPE_ROOT, BU_TYPE_STORE, BusinessUnit
from mtf.tenant.services.business_unit_service import BusinessUnitService
from tests.conftest import TEST_BUSINESS_UNIT_ID as ROOT_ID
from tests.tenant.conftest import TEST_TENANT_ID, TEST_USER_ID

MAIN_ID = "01HZYJZGXM0KV0K4T8Y9MAIN01"
MAYFAIR_ID = "01HZYJZGXM0KV0K4T8Y9MAYFR1"
MEMBERSHIP_ID = "01HZYJZGXM0KV0K4T8Y9MEMBR1"
UNITS = {
    ROOT_ID: BusinessUnit(id=ROOT_ID, bu_type=BU_TYPE_ROOT, code="COMPANY"),
    MAIN_ID: BusinessUnit(id=MAIN_ID, bu_type=BU_TYPE_STORE, code="MAIN"),
    MAYFAIR_ID: BusinessUnit(id=MAYFAIR_ID, bu_type=BU_TYPE_STORE, code="MAYFAIR"),
}


def _membership() -> TenantUser:
    return TenantUser(
        id=MEMBERSHIP_ID,
        tenant_id=TEST_TENANT_ID,
        user_id=TEST_USER_ID,
        role="member",
        default_business_unit_id=MAIN_ID,
    )


def _validate(unit_ids: list[str], default_id: str | None = MAIN_ID, *, admin: bool = False):
    with patch.object(
        BusinessUnitService, "get_active", side_effect=lambda _tenant, unit_id: UNITS.get(unit_id)
    ):
        return StoreAccessService(MagicMock()).validate(
            TEST_TENANT_ID, unit_ids, default_id, tenant_admin=admin
        )


def _conflict_message(unit_ids: list[str], default_id: str | None = MAIN_ID) -> str:
    with pytest.raises(HTTPException) as raised:
        _validate(unit_ids, default_id)
    assert raised.value.status_code == 409
    assert raised.value.detail["code"] == "TENANT_BUSINESS_UNIT_CONFLICT"
    return raised.value.detail["message"]


def test_valid_list_is_returned_without_repeats() -> None:
    assert _validate([MAIN_ID, MAYFAIR_ID, MAIN_ID]) == [MAIN_ID, MAYFAIR_ID]


def test_unknown_inactive_or_other_tenant_store_is_not_found() -> None:
    with pytest.raises(HTTPException) as raised:
        _validate([MAIN_ID, "01HZYJZGXM0KV0K4T8Y9OTHER1"])
    assert raised.value.status_code == 404
    assert raised.value.detail["code"] == "TENANT_BUSINESS_UNIT_NOT_FOUND"


def test_all_stores_is_not_a_store() -> None:
    assert _conflict_message([MAIN_ID, ROOT_ID]) == (
        "All stores is not a store; tenant admins have every store automatically"
    )


def test_member_needs_a_store() -> None:
    assert _conflict_message([]) == "A staff member needs at least one store"


def test_admin_may_have_an_empty_list() -> None:
    assert _validate([], admin=True) == []


def test_default_store_must_be_in_the_list() -> None:
    assert _conflict_message([MAYFAIR_ID]) == (
        "The default store must be one of the staff member's stores"
    )


def _row(unit_id: str) -> TenantUserBusinessUnit:
    return TenantUserBusinessUnit(
        id=f"ROW-{unit_id}",
        tenant_id=TEST_TENANT_ID,
        business_unit_id=unit_id,
        tenant_user_id=MEMBERSHIP_ID,
        is_deleted=False,
    )


def _added(db: MagicMock, kind: type) -> list:
    return [call.args[0] for call in db.add.call_args_list if isinstance(call.args[0], kind)]


def test_replace_adds_new_stores_and_soft_deletes_removed_ones() -> None:
    db = MagicMock()
    db.scalars.return_value = [_row(MAIN_ID), _row(MAYFAIR_ID)]
    kept_and_new = [MAIN_ID, "01HZYJZGXM0KV0K4T8Y9KNIGH1"]

    removed = StoreAccessService(db).replace(
        _membership(), kept_and_new, changed_by=TEST_USER_ID, actor=None, source=None
    )

    assert removed == {MAYFAIR_ID}
    rows = _added(db, TenantUserBusinessUnit)
    [new] = [row for row in rows if not row.is_deleted]
    assert new.business_unit_id == "01HZYJZGXM0KV0K4T8Y9KNIGH1"
    assert new.tenant_id == TEST_TENANT_ID and new.tenant_user_id == MEMBERSHIP_ID
    [gone] = [row for row in rows if row.is_deleted]
    assert gone.business_unit_id == MAYFAIR_ID and gone.deleted_by == TEST_USER_ID
    actions = sorted(log.action for log in _added(db, AuditLog))
    assert actions == ["delete", "insert"]  # audit_soft_delete logs action "delete"


def test_replace_with_the_same_list_writes_nothing() -> None:
    db = MagicMock()
    db.scalars.return_value = [_row(MAIN_ID)]
    removed = StoreAccessService(db).replace(
        _membership(), [MAIN_ID], changed_by=TEST_USER_ID, actor=None, source=None
    )
    assert removed == set()
    db.add.assert_not_called()


def test_sessions_at_removed_stores_end_at_once() -> None:
    db = MagicMock()
    session = AuthSession(
        id="01HZYJZGXM0KV0K4T8Y9SESSN1",
        tenant_id=TEST_TENANT_ID,
        user_id=TEST_USER_ID,
        business_unit_id=MAYFAIR_ID,
        is_active=True,
    )
    db.scalars.return_value = [session]

    ended = StoreAccessService(db).end_sessions_at(
        _membership(), {MAYFAIR_ID}, revoked_by="01HZYJZGXM0KV0K4T8Y9ADMIN1", source=None
    )

    assert ended == 1
    assert session.is_active is False
    assert session.revoke_reason == STORE_ACCESS_REMOVED
    assert session.revoked_by == "01HZYJZGXM0KV0K4T8Y9ADMIN1"
    [log] = _added(db, AuditLog)
    assert (log.action, log.table_name) == ("logout", "session")


def test_no_removed_stores_means_no_session_query() -> None:
    db = MagicMock()
    assert (
        StoreAccessService(db).end_sessions_at(_membership(), set(), revoked_by=None, source=None)
        == 0
    )
    db.scalars.assert_not_called()


# --- the staff service: which list is saved -------------------------------------------


def _save(requested: list[str] | None, *, current: list[str], admin: bool = False) -> MagicMock:
    access = MagicMock(spec=StoreAccessService)
    access.unit_ids.return_value = {MEMBERSHIP_ID: current}
    access.validate.side_effect = lambda _tenant, wanted, _default, **_: wanted
    access.replace.return_value = set(current) - set(requested or current)
    with (
        patch("mtf.auth.services.tenant_user.StoreAccessService", return_value=access),
        patch.object(BusinessUnitService, "is_tenant_admin", return_value=admin),
    ):
        TenantUserService(MagicMock())._save_store_access(
            _membership(), requested, changed_by=TEST_USER_ID, actor=None, source=None
        )
    return access


def test_new_member_without_a_list_gets_the_default_store() -> None:
    access = _save(None, current=[])
    assert access.replace.call_args.args[1] == [MAIN_ID]


def test_omitted_list_keeps_the_current_one() -> None:
    access = _save(None, current=[MAIN_ID, MAYFAIR_ID])
    assert access.replace.call_args.args[1] == [MAIN_ID, MAYFAIR_ID]


def test_sent_list_replaces_it_and_ends_sessions_at_removed_stores() -> None:
    access = _save([MAIN_ID], current=[MAIN_ID, MAYFAIR_ID])
    assert access.replace.call_args.args[1] == [MAIN_ID]
    assert access.end_sessions_at.call_args.args[1] == {MAYFAIR_ID}


def test_admin_flag_reaches_validation() -> None:
    access = _save([], current=[], admin=True)
    assert access.validate.call_args.kwargs == {"tenant_admin": True}
