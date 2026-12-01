"""Pydantic schemas — ``tenant.business_unit`` admin (stores and other units).

``tenant_id`` comes from the token (tenant staff) or the path (system users), never the body.
Codes are trimmed and stored upper-case; the root unit is never created through the API.
"""

from __future__ import annotations

import re
from datetime import datetime
from typing import Annotated, Literal

from pydantic import AfterValidator, BaseModel, ConfigDict, Field

#: Unit types an admin may create; ``root`` exists once per tenant, made at onboarding.
UnitType = Literal["store", "warehouse", "workshop", "online"]

_CODE_PATTERN = re.compile(r"[A-Z0-9][A-Z0-9_-]{0,29}")


def _normalize_code(value: str) -> str:
    code = value.strip().upper()
    if not _CODE_PATTERN.fullmatch(code):
        raise ValueError(
            "Use 1–30 letters, digits, '_' or '-', starting with a letter or digit"
        )
    return code


def _upper(value: str | None) -> str | None:
    return value.strip().upper() if value is not None else None


UnitCode = Annotated[str, AfterValidator(_normalize_code)]
CountryCode = Annotated[str, Field(min_length=2, max_length=2), AfterValidator(_upper)]
CurrencyCode = Annotated[str, Field(min_length=3, max_length=3), AfterValidator(_upper)]


class _UnitDetails(BaseModel):
    """Editable details shared by create and update (all optional)."""

    address_line1: Annotated[str | None, Field(max_length=255)] = None
    address_line2: Annotated[str | None, Field(max_length=255)] = None
    city: Annotated[str | None, Field(max_length=100)] = None
    state: Annotated[str | None, Field(max_length=100)] = None
    postal_code: Annotated[str | None, Field(max_length=20)] = None
    country: CountryCode | None = None
    #: ``None`` → the tenant's timezone / currency.
    timezone: Annotated[str | None, Field(max_length=50)] = None
    currency: CurrencyCode | None = None
    sort_order: Annotated[int | None, Field(ge=0)] = None


class BusinessUnitCreate(_UnitDetails):
    """POST body — the new unit always sits under the tenant's root."""

    bu_type: UnitType = "store"
    code: UnitCode
    name: Annotated[str, Field(min_length=1, max_length=255)]


class BusinessUnitUpdate(_UnitDetails):
    """PATCH body — optimistic concurrency via ``row_version``. The root accepts only ``name``."""

    model_config = ConfigDict(val_json_bytes="base64", ser_json_bytes="base64")

    row_version: bytes
    code: UnitCode | None = None
    name: Annotated[str | None, Field(min_length=1, max_length=255)] = None
    is_active: bool | None = None


class BusinessUnitRead(BaseModel):
    model_config = ConfigDict(from_attributes=True, ser_json_bytes="base64")

    id: str
    tenant_id: str
    parent_id: str | None
    bu_type: str
    code: str
    name: str
    address_line1: str | None
    address_line2: str | None
    city: str | None
    state: str | None
    postal_code: str | None
    country: str | None
    timezone: str | None
    currency: str | None
    sort_order: int
    is_active: bool
    row_version: bytes
    created_at: datetime
    updated_at: datetime
