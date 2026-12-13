# Love Journal - a private journal + blog + real-time interaction platform for couples.
# Copyright (C) 2026 Love Journal Contributors
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License as published
# by the Free Software Foundation, version 3 of the License.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU Affero General Public License for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

"""Schemas for the cottage meetup planner (见面倒计时 + 行程协作)."""
from __future__ import annotations

from datetime import datetime

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator

from app.db.types import utc_representable

SEGMENT_MODES = {"flight", "train", "bus", "car", "other"}
MAX_SEGMENTS = 6
MAX_LINKED_WISHES = 20


def _require_aware(value: datetime | None) -> datetime | None:
    if value is None:
        return value
    if value.tzinfo is None:
        raise ValueError("Datetime must include a timezone offset")
    if not utc_representable(value):
        # Shifting to UTC would overflow datetime and blow up at bind time.
        raise ValueError("Datetime is outside the storable UTC range")
    return value


def _clean_text(value: str | None, *, max_length: int) -> str | None:
    if value is None:
        return None
    normalized = value.strip()
    if not normalized:
        return None
    if len(normalized) > max_length:
        raise ValueError(f"Must be at most {max_length} characters")
    return normalized


def _clean_wish_ids(value: list[str]) -> list[str]:
    cleaned: list[str] = []
    for item in value:
        wid = str(item).strip()
        if not wid or len(wid) > 64:
            raise ValueError("Invalid wish id")
        if wid not in cleaned:
            cleaned.append(wid)
    return cleaned


class MeetupSegment(BaseModel):
    model_config = ConfigDict(extra="forbid")

    mode: str = Field(default="train", max_length=16)
    code: str | None = Field(default=None, max_length=32)
    from_city: str | None = Field(default=None, max_length=64)
    to_city: str | None = Field(default=None, max_length=64)
    depart_at: datetime | None = None
    arrive_at: datetime | None = None
    note: str | None = Field(default=None, max_length=200)

    @field_validator("mode")
    @classmethod
    def validate_mode(cls, value: str) -> str:
        normalized = value.strip().lower()
        if normalized not in SEGMENT_MODES:
            raise ValueError(f"mode must be one of {sorted(SEGMENT_MODES)}")
        return normalized

    @field_validator("code", "from_city", "to_city", "note")
    @classmethod
    def clean_optional_text(cls, value: str | None) -> str | None:
        return _clean_text(value, max_length=200)

    @field_validator("depart_at", "arrive_at")
    @classmethod
    def validate_aware_datetime(cls, value: datetime | None) -> datetime | None:
        return _require_aware(value)

    @model_validator(mode="after")
    def validate_times(self) -> "MeetupSegment":
        if self.depart_at and self.arrive_at and self.arrive_at < self.depart_at:
            raise ValueError("arrive_at must not be earlier than depart_at")
        return self


class MeetupCreateRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    title: str = Field(min_length=1, max_length=160)
    location: str | None = Field(default=None, max_length=200)
    meet_at: datetime
    end_at: datetime | None = None
    note: str | None = Field(default=None, max_length=2000)
    segments: list[MeetupSegment] = Field(default_factory=list, max_length=MAX_SEGMENTS)
    linked_wish_ids: list[str] = Field(default_factory=list, max_length=MAX_LINKED_WISHES)

    @field_validator("title")
    @classmethod
    def validate_title(cls, value: str) -> str:
        normalized = value.strip()
        if not normalized:
            raise ValueError("Title cannot be blank")
        return normalized

    @field_validator("location", "note")
    @classmethod
    def clean_optional_text(cls, value: str | None) -> str | None:
        return _clean_text(value, max_length=2000)

    @field_validator("meet_at", "end_at")
    @classmethod
    def validate_aware_datetime(cls, value: datetime | None) -> datetime | None:
        return _require_aware(value)

    @field_validator("linked_wish_ids")
    @classmethod
    def validate_wish_ids(cls, value: list[str]) -> list[str]:
        return _clean_wish_ids(value)

    @model_validator(mode="after")
    def validate_window(self) -> "MeetupCreateRequest":
        if self.end_at is not None and self.end_at < self.meet_at:
            raise ValueError("end_at must not be earlier than meet_at")
        return self


class MeetupUpdateRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    title: str | None = Field(default=None, min_length=1, max_length=160)
    location: str | None = Field(default=None, max_length=200)
    meet_at: datetime | None = None
    end_at: datetime | None = None
    note: str | None = Field(default=None, max_length=2000)
    segments: list[MeetupSegment] | None = Field(default=None, max_length=MAX_SEGMENTS)
    linked_wish_ids: list[str] | None = Field(default=None, max_length=MAX_LINKED_WISHES)
    # Optional optimistic-concurrency token: clients echo the version they
    # loaded; a mismatch is rejected so concurrent edits cannot bypass the
    # end_at >= meet_at invariant.
    version: int | None = Field(default=None, ge=1)

    @field_validator("title")
    @classmethod
    def validate_title(cls, value: str | None) -> str | None:
        if value is None:
            return None
        normalized = value.strip()
        if not normalized:
            raise ValueError("Title cannot be blank")
        return normalized

    @field_validator("location", "note")
    @classmethod
    def clean_optional_text(cls, value: str | None) -> str | None:
        return _clean_text(value, max_length=2000)

    @field_validator("meet_at", "end_at")
    @classmethod
    def validate_aware_datetime(cls, value: datetime | None) -> datetime | None:
        return _require_aware(value)

    @field_validator("linked_wish_ids")
    @classmethod
    def validate_wish_ids(cls, value: list[str] | None) -> list[str] | None:
        if value is None:
            return None
        return _clean_wish_ids(value)

    @model_validator(mode="after")
    def reject_null_required_fields(self) -> "MeetupUpdateRequest":
        for field in ("title", "meet_at"):
            if field in self.model_fields_set and getattr(self, field) is None:
                raise ValueError(f"{field} cannot be null")
        return self


class MeetupResponse(BaseModel):
    rid: str
    title: str
    location: str | None
    meet_at: datetime
    end_at: datetime | None
    note: str | None
    segments: list[MeetupSegment]
    linked_wish_ids: list[str]
    creator_uid: str
    creator_nickname: str
    is_past: bool
    created_at: datetime
    updated_at: datetime
    version: int


class MeetupListResponse(BaseModel):
    items: list[MeetupResponse]
    next: MeetupResponse | None = None
