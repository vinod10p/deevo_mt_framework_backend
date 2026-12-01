"""Company admins manage their business units — prompt step 10, decisions 17–20.

Units are added under the tenant's root and edited, deactivated or reactivated; never
hard-deleted. The root ("All stores") keeps its type, code and status and only its name may
change. A deactivation is refused when it would leave the tenant without an active store or
strand staff whose default store it is. There is no store limit yet (decision 18).
"""

from __future__ import annotations

from typing import Any

from sqlalchemy import case, func, select
from sqlalchemy.orm import Session

from mtf.audit.service import AuditSource, audit_insert, audit_update, row_snapshot
from mtf.auth.models.tenant_user import TenantUser
from mtf.auth.services.rbac_catalog import commit_or_conflict
from mtf.shared.clock import utc_now
from mtf.shared.deps import CurrentUser
from mtf.shared.exceptions import conflict, not_found, row_version_conflict
from mtf.tenant.business_units import root_unit_id
from mtf.tenant.models.business_unit import BU_TYPE_ROOT, BusinessUnit
from mtf.tenant.schemas.business_unit import BusinessUnitCreate, BusinessUnitUpdate
from mtf.tenant.services.tenant_service import TenantService

_PREFIX = "TENANT_BUSINESS_UNIT"
_CODE_TAKEN = "A business unit with this code already exists"
#: Columns a PATCH may not set to NULL; an explicit ``null`` for them means "no change".
_NOT_NULL = frozenset({"code", "name", "sort_order", "is_active"})


class BusinessUnitAdminService:
    def __init__(self, session: Session) -> None:
        self._db = session

    def list_units(self, tenant_id: str, *, include_inactive: bool = True) -> list[BusinessUnit]:
        """Every live unit of the tenant: the root first, then by ``sort_order`` and code."""
        TenantService(self._db).require_tenant(tenant_id)
        stmt = select(BusinessUnit).where(
            BusinessUnit.tenant_id == tenant_id,
            BusinessUnit.is_deleted == False,  # noqa: E712
        )
        if not include_inactive:
            stmt = stmt.where(BusinessUnit.is_active == True)  # noqa: E712
        root_first = case((BusinessUnit.bu_type == BU_TYPE_ROOT, 0), else_=1)
        return list(
            self._db.scalars(stmt.order_by(root_first, BusinessUnit.sort_order, BusinessUnit.code))
        )

    def get_unit(self, tenant_id: str, unit_id: str) -> BusinessUnit:
        unit = self._db.scalars(
            select(BusinessUnit).where(
                BusinessUnit.id == unit_id,
                BusinessUnit.tenant_id == tenant_id,
                BusinessUnit.is_deleted == False,  # noqa: E712
            )
        ).first()
        if unit is None:
            not_found(_PREFIX, "Business unit not found")
        return unit

    def create_unit(
        self,
        tenant_id: str,
        data: BusinessUnitCreate,
        *,
        actor: CurrentUser,
        source: AuditSource | None = None,
    ) -> BusinessUnit:
        TenantService(self._db).require_tenant(tenant_id)
        self._require_code_free(tenant_id, data.code)
        values = data.model_dump(exclude_none=True)
        values.setdefault("sort_order", self._next_sort_order(tenant_id))
        unit = BusinessUnit.new(
            by=actor.user_id,
            tenant_id=tenant_id,
            parent_id=root_unit_id(self._db, tenant_id),
            **values,
        )
        self._db.add(unit)
        audit_insert(
            self._db, entity=unit, schema_name="tenant", table_name="business_unit",
            actor=actor, source=source, tenant_id=tenant_id,
        )
        return self._commit(unit)

    def update_unit(
        self,
        tenant_id: str,
        unit_id: str,
        data: BusinessUnitUpdate,
        *,
        actor: CurrentUser,
        source: AuditSource | None = None,
    ) -> BusinessUnit:
        unit = self.get_unit(tenant_id, unit_id)
        if unit.row_version != data.row_version:
            row_version_conflict(_PREFIX)
        changes = self._changes(unit, data)
        if unit.is_root and set(changes) - {"name"}:
            conflict(_PREFIX, "The company unit (All stores) cannot be changed, except its name")
        if "code" in changes:
            self._require_code_free(tenant_id, changes["code"], except_id=unit.id)
        if changes.get("is_active") is False:
            self._require_can_deactivate(unit)

        before = row_snapshot(unit)
        for key, value in changes.items():
            setattr(unit, key, value)
        unit.updated_at = utc_now()
        unit.updated_by = actor.user_id
        audit_update(
            self._db, entity=unit, schema_name="tenant", table_name="business_unit",
            before=before, actor=actor, source=source, tenant_id=tenant_id,
        )
        return self._commit(unit)

    @staticmethod
    def _changes(unit: BusinessUnit, data: BusinessUnitUpdate) -> dict[str, Any]:
        """Fields the PATCH actually changes (sent, allowed, and different)."""
        sent = data.model_dump(exclude_unset=True, exclude={"row_version"})
        return {
            key: value
            for key, value in sent.items()
            if (value is not None or key not in _NOT_NULL) and getattr(unit, key) != value
        }

    def _require_code_free(
        self, tenant_id: str, code: str, *, except_id: str | None = None
    ) -> None:
        taken = self._db.scalars(
            select(BusinessUnit.id).where(
                BusinessUnit.tenant_id == tenant_id,
                func.upper(BusinessUnit.code) == code,
                BusinessUnit.is_deleted == False,  # noqa: E712
            )
        ).first()
        if taken is not None and taken != except_id:
            conflict(_PREFIX, _CODE_TAKEN)

    def _next_sort_order(self, tenant_id: str) -> int:
        highest = self._db.scalar(
            select(func.max(BusinessUnit.sort_order)).where(
                BusinessUnit.tenant_id == tenant_id,
                BusinessUnit.is_deleted == False,  # noqa: E712
            )
        )
        return (highest or 0) + 1

    def _require_can_deactivate(self, unit: BusinessUnit) -> None:
        other_active = self._db.scalar(
            select(func.count()).where(
                BusinessUnit.tenant_id == unit.tenant_id,
                BusinessUnit.id != unit.id,
                BusinessUnit.bu_type != BU_TYPE_ROOT,
                BusinessUnit.is_active == True,  # noqa: E712
                BusinessUnit.is_deleted == False,  # noqa: E712
            )
        )
        if not other_active:
            conflict(_PREFIX, "The last active store cannot be deactivated")
        staff = self._db.scalar(
            select(func.count()).where(
                TenantUser.tenant_id == unit.tenant_id,
                TenantUser.default_business_unit_id == unit.id,
                TenantUser.is_deleted == False,  # noqa: E712
            )
        )
        if staff:
            conflict(_PREFIX, f"{staff} staff use this store as their default store")

    def _commit(self, unit: BusinessUnit) -> BusinessUnit:
        commit_or_conflict(self._db, code_prefix=_PREFIX, message=_CODE_TAKEN)
        self._db.refresh(unit)
        return unit
