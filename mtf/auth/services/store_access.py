"""The stores a staff member may use — ``auth.tenant_user_business_unit`` (decisions 21–26).

The list is edited on the staff user form. Tenant admins reach every store without rows
(decision 22), so their list is kept but never limits them. Removing a store ends the
member's live sessions there at once (decision 26).
"""

from __future__ import annotations

from collections.abc import Iterable

from sqlalchemy import select
from sqlalchemy.orm import Session

from mtf.audit.service import (
    AuditSource,
    append_audit_log,
    audit_insert,
    audit_soft_delete,
    row_snapshot,
)
from mtf.auth.models.session import AuthSession
from mtf.auth.models.tenant_user import TenantUser
from mtf.auth.models.tenant_user_business_unit import TenantUserBusinessUnit
from mtf.shared.clock import utc_now
from mtf.shared.deps import CurrentUser
from mtf.shared.exceptions import conflict, not_found
from mtf.tenant.models.business_unit import BusinessUnit
from mtf.tenant.services.business_unit_service import BusinessUnitService

_PREFIX = "TENANT_BUSINESS_UNIT"
_ROOT_NOT_A_STORE = "All stores is not a store; tenant admins have every store automatically"
STORE_ACCESS_REMOVED = "store_access_removed"


class StoreAccessService:
    def __init__(self, session: Session) -> None:
        self._db = session

    def unit_ids(self, tenant_user_ids: Iterable[str]) -> dict[str, list[str]]:
        """Each membership's live stores, in store order (one query for a staff list)."""
        ids = list(tenant_user_ids)
        listed: dict[str, list[str]] = {tenant_user_id: [] for tenant_user_id in ids}
        if not ids:
            return listed
        rows = self._db.execute(
            select(TenantUserBusinessUnit.tenant_user_id, TenantUserBusinessUnit.business_unit_id)
            .join(BusinessUnit, BusinessUnit.id == TenantUserBusinessUnit.business_unit_id)
            .where(
                TenantUserBusinessUnit.tenant_user_id.in_(ids),
                TenantUserBusinessUnit.is_deleted == False,  # noqa: E712
            )
            .order_by(BusinessUnit.sort_order, BusinessUnit.code)
        )
        for tenant_user_id, unit_id in rows:
            listed[tenant_user_id].append(unit_id)
        return listed

    def validate(
        self,
        tenant_id: str,
        unit_ids: Iterable[str],
        default_id: str | None,
        *,
        tenant_admin: bool,
    ) -> list[str]:
        """``unit_ids`` without repeats, if each is an active store of the tenant (decision 25)."""
        wanted = list(dict.fromkeys(unit_ids))
        units = BusinessUnitService(self._db)
        for unit_id in wanted:
            unit = units.get_active(tenant_id, unit_id)
            if unit is None:
                not_found(_PREFIX, "Business unit not found")
            if unit.is_root:
                conflict(_PREFIX, _ROOT_NOT_A_STORE)
        if not wanted and not tenant_admin:
            conflict(_PREFIX, "A staff member needs at least one store")
        if wanted and default_id is not None and default_id not in wanted:
            conflict(_PREFIX, "The default store must be one of the staff member's stores")
        return wanted

    def replace(
        self,
        membership: TenantUser,
        unit_ids: list[str],
        *,
        changed_by: str | None,
        actor: CurrentUser | None,
        source: AuditSource | None,
    ) -> set[str]:
        """Make the membership's list exactly ``unit_ids``; return the stores removed."""
        current = {row.business_unit_id: row for row in self._live_rows(membership.id)}
        for unit_id in unit_ids:
            if unit_id not in current:
                self._add(membership, unit_id, changed_by=changed_by, actor=actor, source=source)
        removed = set(current) - set(unit_ids)
        for unit_id in removed:
            row = current[unit_id]
            before = row_snapshot(row)
            row.mark_deleted(changed_by or membership.user_id)
            self._db.add(row)
            audit_soft_delete(
                self._db,
                entity=row,
                schema_name="auth",
                table_name="tenant_user_business_unit",
                before=before,
                actor=actor,
                source=source,
                tenant_id=membership.tenant_id,
            )
        return removed

    def end_sessions_at(
        self,
        membership: TenantUser,
        unit_ids: set[str],
        *,
        revoked_by: str | None,
        source: AuditSource | None,
    ) -> int:
        """End the member's live sessions at ``unit_ids`` (decision 26); caller commits."""
        if not unit_ids:
            return 0
        sessions = list(
            self._db.scalars(
                select(AuthSession).where(
                    AuthSession.tenant_id == membership.tenant_id,
                    AuthSession.user_id == membership.user_id,
                    AuthSession.business_unit_id.in_(unit_ids),
                    AuthSession.is_active == True,  # noqa: E712
                    AuthSession.is_deleted == False,  # noqa: E712
                )
            )
        )
        now = utc_now()
        for session in sessions:
            session.is_active = False
            session.revoked_at = now
            session.revoke_reason = STORE_ACCESS_REMOVED
            session.revoked_by = revoked_by
            session.updated_at = now
            self._db.add(session)
            append_audit_log(
                self._db,
                action="logout",
                source=source,
                schema_name="auth",
                table_name="session",
                record_id=session.id,
                user_id=session.user_id,
                user_type="tenant",
                tenant_id=session.tenant_id,
                business_unit_id=session.business_unit_id,
                new_values={"event": STORE_ACCESS_REMOVED},
            )
        return len(sessions)

    def _live_rows(self, tenant_user_id: str) -> list[TenantUserBusinessUnit]:
        return list(
            self._db.scalars(
                select(TenantUserBusinessUnit).where(
                    TenantUserBusinessUnit.tenant_user_id == tenant_user_id,
                    TenantUserBusinessUnit.is_deleted == False,  # noqa: E712
                )
            )
        )

    def _add(
        self,
        membership: TenantUser,
        unit_id: str,
        *,
        changed_by: str | None,
        actor: CurrentUser | None,
        source: AuditSource | None,
    ) -> None:
        row = TenantUserBusinessUnit.new(
            by=changed_by,
            tenant_id=membership.tenant_id,
            business_unit_id=unit_id,
            tenant_user_id=membership.id,
        )
        self._db.add(row)
        audit_insert(
            self._db,
            entity=row,
            schema_name="auth",
            table_name="tenant_user_business_unit",
            actor=actor,
            source=source,
            tenant_id=membership.tenant_id,
        )
