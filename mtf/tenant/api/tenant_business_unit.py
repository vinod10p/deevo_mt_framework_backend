"""HTTP routes — manage business units (stores): prompt step 10.

The same four routes are mounted twice:

* ``/business-units`` — tenant staff holding ``api.tenant.business_unit.update``; the tenant
  comes from the token;
* ``/{tenant_id}/business-units`` — system users, for any tenant.

Staff without the permission still see their own stores in ``GET /auth/me``.
"""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass

from fastapi import APIRouter, Depends, status
from sqlalchemy.orm import Session

from mtf.audit.api.deps import get_audit_source
from mtf.audit.service import AuditSource
from mtf.shared.deps import CurrentUser, get_db, get_tenant_id, require_permission, require_scope
from mtf.tenant.schemas.business_unit import (
    BusinessUnitCreate,
    BusinessUnitRead,
    BusinessUnitUpdate,
)
from mtf.tenant.services.business_unit_admin import BusinessUnitAdminService

#: Granted to platform ``tenant_admin`` by ``sql/dev3_14_business_unit_admin.sql``.
BUSINESS_UNIT_ADMIN_PERMISSION = "api.tenant.business_unit.update"

router = APIRouter(tags=["tenant-business-units"])


@dataclass(frozen=True)
class _Caller:
    tenant_id: str
    user: CurrentUser


def _staff_caller(
    tenant_id: str = Depends(get_tenant_id),
    user: CurrentUser = Depends(require_permission(BUSINESS_UNIT_ADMIN_PERMISSION)),
) -> _Caller:
    return _Caller(tenant_id, user)


def _system_caller(
    tenant_id: str, user: CurrentUser = Depends(require_scope("system"))
) -> _Caller:
    return _Caller(tenant_id, user)


def _service(db: Session = Depends(get_db)) -> BusinessUnitAdminService:
    return BusinessUnitAdminService(db)


def _add_routes(path: str, caller: Callable[..., _Caller]) -> None:
    @router.get(path, response_model=list[BusinessUnitRead])
    def list_business_units(
        include_inactive: bool = True,
        who: _Caller = Depends(caller),
        service: BusinessUnitAdminService = Depends(_service),
    ):
        return service.list_units(who.tenant_id, include_inactive=include_inactive)

    @router.post(path, response_model=BusinessUnitRead, status_code=status.HTTP_201_CREATED)
    def create_business_unit(
        payload: BusinessUnitCreate,
        who: _Caller = Depends(caller),
        source: AuditSource = Depends(get_audit_source),
        service: BusinessUnitAdminService = Depends(_service),
    ):
        return service.create_unit(who.tenant_id, payload, actor=who.user, source=source)

    @router.get(f"{path}/{{unit_id}}", response_model=BusinessUnitRead)
    def get_business_unit(
        unit_id: str,
        who: _Caller = Depends(caller),
        service: BusinessUnitAdminService = Depends(_service),
    ):
        return service.get_unit(who.tenant_id, unit_id)

    @router.patch(f"{path}/{{unit_id}}", response_model=BusinessUnitRead)
    def update_business_unit(
        unit_id: str,
        payload: BusinessUnitUpdate,
        who: _Caller = Depends(caller),
        source: AuditSource = Depends(get_audit_source),
        service: BusinessUnitAdminService = Depends(_service),
    ):
        return service.update_unit(
            who.tenant_id, unit_id, payload, actor=who.user, source=source
        )


_add_routes("/business-units", _staff_caller)
_add_routes("/{tenant_id}/business-units", _system_caller)
