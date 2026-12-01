"""prompts/tenant/BUSINESS_UNIT_FRONTEND_PROMPT.md — stays in step with the API (no database)."""

from __future__ import annotations

from pathlib import Path

import pytest

from main import app
from mtf.auth.schemas.session import AccessTokenResponse, BusinessUnitSwitchRequest
from mtf.auth.schemas.user import MeBusinessUnitRead, UserMeRead
from mtf.auth.schemas.user_role import UserRoleCreate
from mtf.auth.services import store_access, user_role
from mtf.tenant.api.tenant_business_unit import BUSINESS_UNIT_ADMIN_PERMISSION
from mtf.tenant.schemas.business_unit import BusinessUnitCreate, BusinessUnitRead
from mtf.tenant.schemas.tenant_user import TenantUserCreate, TenantUserRead, TenantUserUpdate
from mtf.tenant.services import business_unit_admin
from mtf.tenant.services.business_unit_service import _MESSAGES

ROOT = Path(__file__).resolve().parents[2]
PROMPT = ROOT / "prompts/tenant/BUSINESS_UNIT_FRONTEND_PROMPT.md"

#: Store-admin messages the React app branches on; each must exist in the service as well.
_ADMIN_MESSAGES = (
    "A business unit with this code already exists",
    "The company unit (All stores) cannot be changed, except its name",
    "The last active store cannot be deactivated",
    "staff use this store as their default store",
)


@pytest.fixture(scope="module")
def text() -> str:
    return " ".join(PROMPT.read_text(encoding="utf-8").split())


def _fields(model: type, prefix: str = "") -> set[str]:
    return {name for name in model.model_fields if name.startswith(prefix)}


def test_names_every_business_unit_field(text: str) -> None:
    names = (
        _fields(AccessTokenResponse, "business_unit")
        | {"multi_store"}
        | _fields(MeBusinessUnitRead)
        | {"business_unit", "business_units"} & _fields(UserMeRead)
        | _fields(BusinessUnitSwitchRequest)
        | {"business_unit_id"} & _fields(UserRoleCreate)
    )
    assert len(names) >= 11
    for name in names:
        assert f"`{name}`" in text or f'"{name}"' in text, name


def test_names_routes_that_exist(text: str) -> None:
    paths = app.openapi()["paths"]
    for path in ("/auth/session/business-unit", "/auth/browser/session/business-unit"):
        assert f"/api{path}" in paths
        assert f"{{API_BASE}}{path}" in text


def test_quotes_the_store_messages(text: str) -> None:
    for message in _MESSAGES.values():
        assert message in text


def test_keeps_the_repo_boundary(text: str) -> None:
    assert "workspace is the frontend repo" in text
    assert "Do **not** implement this from `deevo_mt_framework_backend`" in text
    assert "deevoflow" not in text.lower()


def test_names_the_store_admin_api(text: str) -> None:
    paths = app.openapi()["paths"]
    for path in ("/tenant/business-units", "/tenant/business-units/{unit_id}"):
        assert f"/api{path}" in paths
        assert f"{{API_BASE}}{path}" in text
    assert f"`{BUSINESS_UNIT_ADMIN_PERMISSION}`" in text
    assert "`menu.admin_business_units.view`" in text
    for name in _fields(BusinessUnitRead) | _fields(BusinessUnitCreate):
        assert f"`{name}`" in text, name
    assert "default_business_unit_id" in _fields(TenantUserCreate)


def test_quotes_the_store_admin_messages(text: str) -> None:
    source = Path(business_unit_admin.__file__).read_text(encoding="utf-8")
    for message in _ADMIN_MESSAGES:
        assert message in text, message
        assert message in source, message


#: Store-access messages (step 11) the user form branches on; each must exist in the service.
_STORE_ACCESS_MESSAGES = (
    "All stores is not a store; tenant admins have every store automatically",
    "A staff member needs at least one store",
    "The default store must be one of the staff member's stores",
)


def test_names_the_store_access_fields(text: str) -> None:
    for model in (TenantUserCreate, TenantUserUpdate, TenantUserRead):
        assert "business_unit_ids" in _fields(model), model
    assert "all_business_units" in _fields(TenantUserRead)
    for name in ("business_unit_ids", "default_business_unit_id", "all_business_units"):
        assert f"`{name}`" in text, name
    assert "No store picker" in text


def test_quotes_the_store_access_messages(text: str) -> None:
    source = Path(store_access.__file__).read_text(encoding="utf-8")
    for message in _STORE_ACCESS_MESSAGES:
        assert message in text, message
        assert message in source, message
    no_access = "The staff member has no access to this store"
    assert no_access in text
    assert no_access in Path(user_role.__file__).read_text(encoding="utf-8")
