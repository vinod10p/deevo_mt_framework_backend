"""Business units a staff user may work in — login store and store switch (decisions 6, 8, 21–22).

Access is an explicit list per staff member (``auth.tenant_user_business_unit``), apart from
their roles:

* a **tenant admin** (a live tenant-wide role held at the root) reaches every active store, and
  the root itself ("All stores"), with no list rows;
* everyone else reaches the active stores in their list, and never the root.

Store codes are matched trimmed and case-insensitive, within one tenant. Every failure is the
same :class:`StoreAccessError`, so a caller can't tell an unknown store from a forbidden one.
"""

from __future__ import annotations

from collections.abc import Iterable
from dataclasses import dataclass
from typing import Literal

from sqlalchemy import Select, func, select
from sqlalchemy.orm import Session

from mtf.auth.models.role import Role
from mtf.auth.models.tenant_user import TenantUser
from mtf.auth.models.tenant_user_business_unit import TenantUserBusinessUnit
from mtf.auth.models.user_role import UserRole
from mtf.shared.exceptions import conflict, not_found
from mtf.tenant.business_units import root_unit_id
from mtf.tenant.models.business_unit import BU_TYPE_ROOT, BusinessUnit

StoreFailure = Literal["store_required", "store_denied"]

_MESSAGES: dict[StoreFailure, str] = {
    "store_required": "Store is required",
    "store_denied": "You don't have access to this store",
}


class StoreAccessError(Exception):
    """The store is missing or not one the user may use; ``reason`` is the audit reason."""

    def __init__(self, reason: StoreFailure) -> None:
        super().__init__(_MESSAGES[reason])
        self.reason = reason


@dataclass(frozen=True)
class AllowedUnits:
    """The units one staff user may log in to or switch to."""

    root_id: str
    #: Tenant admin: every store and "All stores".
    all_units: bool
    store_ids: frozenset[str]

    @classmethod
    def for_admin(cls, root_id: str) -> AllowedUnits:
        return cls(root_id, True, frozenset())

    @classmethod
    def for_stores(cls, root_id: str, store_ids: Iterable[str]) -> AllowedUnits:
        """A member's list; the root is never in it."""
        return cls(root_id, False, frozenset(store_ids) - {root_id})

    def allows(self, unit: BusinessUnit) -> bool:
        """Whether ``unit`` (an active unit of the same tenant) is open to the user."""
        if unit.is_root:
            return self.all_units
        return self.all_units or unit.id in self.store_ids


class BusinessUnitService:
    def __init__(self, session: Session) -> None:
        self._db = session

    def get_root(self, tenant_id: str) -> BusinessUnit:
        return self._db.get_one(BusinessUnit, root_unit_id(self._db, tenant_id))

    def get_active(self, tenant_id: str, unit_id: str) -> BusinessUnit | None:
        return self._db.scalars(self._active(tenant_id).where(BusinessUnit.id == unit_id)).first()

    def get_active_by_code(self, tenant_id: str, code: str) -> BusinessUnit | None:
        by_code = func.upper(BusinessUnit.code) == code.strip().upper()
        return self._db.scalars(self._active(tenant_id).where(by_code)).first()

    def list_active(self, tenant_id: str) -> list[BusinessUnit]:
        return list(self._db.scalars(self._active(tenant_id)))

    def list_open_to_staff(self, tenant_id: str, user_id: str) -> list[BusinessUnit]:
        """Active units the staff user may log in to or switch to, in ``sort_order``."""
        allowed = self.allowed_units_for_staff(tenant_id, user_id)
        return [unit for unit in self.list_active(tenant_id) if allowed.allows(unit)]

    def is_multi_store(self, tenant_id: str) -> bool:
        """Whether the tenant has more than one active store (the app then offers a switcher)."""
        stores = self._active(tenant_id).where(BusinessUnit.bu_type != BU_TYPE_ROOT).limit(2)
        return len(self._db.scalars(stores).all()) > 1

    def allowed_units_for_staff(self, tenant_id: str, user_id: str) -> AllowedUnits:
        root_id = root_unit_id(self._db, tenant_id)
        if self.is_tenant_admin(tenant_id, user_id):
            return AllowedUnits.for_admin(root_id)
        listed = self._db.scalars(self._listed_units(tenant_id, user_id))
        return AllowedUnits.for_stores(root_id, listed)

    def is_tenant_admin(self, tenant_id: str, user_id: str) -> bool:
        """Whether the user holds a live tenant-wide role at the root (decision 22)."""
        return bool(self.tenant_admin_ids(tenant_id, [user_id]))

    def tenant_admin_ids(self, tenant_id: str, user_ids: Iterable[str]) -> set[str]:
        """Which of ``user_ids`` are tenant admins (one query for a staff list)."""
        user_ids = list(user_ids)
        if not user_ids:
            return set()
        stmt = (
            select(UserRole.user_id)
            .distinct()
            .join(Role, Role.id == UserRole.role_id)
            .where(
                UserRole.tenant_id == tenant_id,
                UserRole.user_id.in_(user_ids),
                UserRole.business_unit_id == root_unit_id(self._db, tenant_id),
                UserRole.user_scope == "tenant",
                UserRole.account_id.is_(None),
                UserRole.is_active == True,  # noqa: E712
                UserRole.is_deleted == False,  # noqa: E712
                Role.is_tenant_wide == True,  # noqa: E712
                Role.is_active == True,  # noqa: E712
                Role.is_deleted == False,  # noqa: E712
            )
        )
        return set(self._db.scalars(stmt))

    def resolve_login_unit(self, tenant_id: str, user_id: str, code: str | None) -> BusinessUnit:
        """The active unit ``code`` names, if the user may use it; else ``StoreAccessError``."""
        if not code or not code.strip():
            raise StoreAccessError("store_required")
        return self._open_to(tenant_id, user_id, self.get_active_by_code(tenant_id, code))

    def recheck_session_unit(
        self, tenant_id: str, user_id: str, unit_id: str | None
    ) -> BusinessUnit:
        """The session's unit if still active and still open to the user (on refresh)."""
        unit = self.get_active(tenant_id, unit_id) if unit_id is not None else None
        return self._open_to(tenant_id, user_id, unit)

    def require_default_store(self, tenant_id: str, unit_id: str) -> str:
        """``unit_id`` if it can be a staff member's default store: an active store, not root."""
        unit = self.get_active(tenant_id, unit_id)
        if unit is None:
            not_found("TENANT_BUSINESS_UNIT", "Business unit not found")
        if unit.is_root:
            conflict("TENANT_BUSINESS_UNIT", "The default store must be a store, not All stores")
        return unit.id

    def _open_to(self, tenant_id: str, user_id: str, unit: BusinessUnit | None) -> BusinessUnit:
        if unit is None or not self.allowed_units_for_staff(tenant_id, user_id).allows(unit):
            raise StoreAccessError("store_denied")
        return unit

    def _active(self, tenant_id: str) -> Select[tuple[BusinessUnit]]:
        return (
            select(BusinessUnit)
            .where(
                BusinessUnit.tenant_id == tenant_id,
                BusinessUnit.is_active == True,  # noqa: E712
                BusinessUnit.is_deleted == False,  # noqa: E712
            )
            .order_by(BusinessUnit.sort_order, BusinessUnit.code)
        )

    def _listed_units(self, tenant_id: str, user_id: str) -> Select[tuple[str]]:
        """Stores in the member's access list."""
        return (
            select(TenantUserBusinessUnit.business_unit_id)
            .join(TenantUser, TenantUser.id == TenantUserBusinessUnit.tenant_user_id)
            .where(
                TenantUser.tenant_id == tenant_id,
                TenantUser.user_id == user_id,
                TenantUser.is_deleted == False,  # noqa: E712
                TenantUserBusinessUnit.is_active == True,  # noqa: E712
                TenantUserBusinessUnit.is_deleted == False,  # noqa: E712
            )
        )
