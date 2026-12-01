"""Pydantic schemas — `auth.tenant_user` (app user ↔ tenant membership)."""

from __future__ import annotations

from datetime import datetime
from typing import Annotated, Literal

from pydantic import BaseModel, ConfigDict, Field

# CK_tenant_user_role in database: admin | member
TenantUserRole = Literal["admin", "member"]
StoreId = Annotated[str, Field(min_length=26, max_length=26)]


class TenantMembershipCreate(BaseModel):
    """POST body — link an existing ``auth.app_user`` to a tenant (system admin API)."""

    tenant_id: Annotated[str, Field(max_length=26)]
    user_id: Annotated[str, Field(max_length=26)]
    role: TenantUserRole
    #: Store the member starts at (an active store). Omitted: the tenant's first store.
    default_business_unit_id: Annotated[str | None, Field(min_length=26, max_length=26)] = None
    #: Stores the member may use (active stores; the default among them). Omitted: the
    #: default store only. Ignored for access by tenant admins, who reach every store.
    business_unit_ids: list[StoreId] | None = None

    invited_at: datetime | None = None
    invited_by: Annotated[str | None, Field(max_length=26)] = None
    joined_at: datetime | None = None


class TenantMembershipUpdate(BaseModel):
    """PATCH body — optimistic concurrency via ``row_version`` (membership row only)."""

    model_config = ConfigDict(val_json_bytes="base64", ser_json_bytes="base64")

    row_version: bytes

    role: TenantUserRole | None = None
    default_business_unit_id: Annotated[str | None, Field(min_length=26, max_length=26)] = None
    #: Sent: replaces the member's stores. Omitted: unchanged.
    business_unit_ids: list[StoreId] | None = None

    invited_at: datetime | None = None
    invited_by: Annotated[str | None, Field(max_length=26)] = None
    joined_at: datetime | None = None

    is_active: bool | None = None
    is_deleted: bool | None = None
    deleted_by: Annotated[str | None, Field(max_length=26)] = None


class TenantMembershipRead(BaseModel):
    """API projection for ``auth.tenant_user`` — excludes ``invite_token_hash``."""

    model_config = ConfigDict(from_attributes=True, ser_json_bytes="base64")

    id: str
    tenant_id: str
    business_unit_id: str
    default_business_unit_id: str | None
    user_id: str
    role: str

    invited_at: datetime | None
    invited_by: str | None
    joined_at: datetime | None

    is_active: bool
    is_deleted: bool

    row_version: bytes
    created_at: datetime
    updated_at: datetime
    created_by: str | None
    updated_by: str | None
    deleted_by: str | None


TenantUserCreate = TenantMembershipCreate
TenantUserUpdate = TenantMembershipUpdate
TenantUserRead = TenantMembershipRead
