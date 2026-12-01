"""SQLAlchemy model — ``auth.tenant_user_business_unit`` (a store a staff member may use)."""

from __future__ import annotations

from sqlalchemy.orm import Mapped

from mtf.shared.database import Base
from mtf.shared.model_columns import (
    TENANT_FK,
    StandardColumnsMixin,
    business_unit_fk,
    ulid,
    ulid_pk,
)


class TenantUserBusinessUnit(StandardColumnsMixin, Base):
    """One store a staff membership may log in to, switch to and refresh at.

    Tenant admins need no rows: they reach every store. Roles are separate
    (``auth.user_role``) and apply in every store the member can use.
    """

    __tablename__ = "tenant_user_business_unit"
    __table_args__ = (business_unit_fk("tenant_user_business_unit"), {"schema": "auth"})

    id: Mapped[str] = ulid_pk()
    tenant_id: Mapped[str] = ulid(TENANT_FK)
    business_unit_id: Mapped[str] = ulid()
    tenant_user_id: Mapped[str] = ulid("auth.tenant_user.id")

    def __repr__(self) -> str:
        return (
            f"<TenantUserBusinessUnit tenant_user_id={self.tenant_user_id!r} "
            f"business_unit_id={self.business_unit_id!r}>"
        )
