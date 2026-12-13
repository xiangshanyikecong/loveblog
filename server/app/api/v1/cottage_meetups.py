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

"""Cottage meetup planner (见面倒计时 + 行程协作) routes.

A shared list of the couple's upcoming in-person meetings. Each meetup can
carry itinerary segments (flight / train codes and times) and links to the
existing wishlist, so "见面愿望清单" reuses the wishlist module instead of
forking a second list.

Endpoints under ``/v1/cottage/meetups``:

- ``POST   /v1/cottage/meetups``          — plan a meetup
- ``GET    /v1/cottage/meetups``          — list meetups + the next upcoming one
- ``GET    /v1/cottage/meetups/{rid}``    — single meetup
- ``PATCH  /v1/cottage/meetups/{rid}``    — edit fields
- ``DELETE /v1/cottage/meetups/{rid}``    — soft delete
"""
from __future__ import annotations

from datetime import datetime, timezone

from fastapi import APIRouter, Depends, Header, HTTPException, status
from sqlalchemy import update
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session, joinedload

from app.api.deps import ensure_partner, get_current_user
from app.db.session import get_db
from app.models.cottage_meetup import CottageMeetup
from app.models.user import User
from app.schemas.cottage_meetup import (
    MeetupCreateRequest,
    MeetupListResponse,
    MeetupResponse,
    MeetupUpdateRequest,
)
from app.services.notifications import notify_partners


router = APIRouter(prefix="/cottage/meetups", tags=["cottage-meetups"])


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _ensure_utc(value: datetime) -> datetime:
    """Attach UTC to naive values read from plain DateTime columns (SQLite)."""
    if value.tzinfo is None:
        return value.replace(tzinfo=timezone.utc)
    return value


def _to_response(meetup: CottageMeetup, now: datetime | None = None) -> MeetupResponse:
    current_time = now or _now()
    return MeetupResponse(
        rid=meetup.rid,
        title=meetup.title,
        location=meetup.location,
        # UTCDateTime columns already return aware UTC datetimes.
        meet_at=meetup.meet_at,
        end_at=meetup.end_at,
        note=meetup.note,
        segments=meetup.segments or [],
        linked_wish_ids=meetup.linked_wish_ids or [],
        creator_uid=meetup.creator.uid if meetup.creator else "",
        creator_nickname=meetup.creator.nickname if meetup.creator else "",
        is_past=meetup.meet_at < current_time,
        created_at=_ensure_utc(meetup.created_at),
        updated_at=_ensure_utc(meetup.updated_at),
        version=meetup.version,
    )


def _load_meetup(db: Session, rid: str) -> CottageMeetup:
    meetup = (
        db.query(CottageMeetup)
        .options(joinedload(CottageMeetup.creator))
        .filter(CottageMeetup.rid == rid, CottageMeetup.deleted_at.is_(None))
        .first()
    )
    if meetup is None:
        raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="Meetup not found")
    return meetup


def _load_idempotent_meetup(db: Session, creator_id: int, key: str) -> CottageMeetup | None:
    """Find a create replay by key, including soft-deleted rows.

    The unique constraint still covers deleted rows, so filtering them out here
    would turn a replay into an unrecoverable 500 after the row was deleted.
    """
    return (
        db.query(CottageMeetup)
        .options(joinedload(CottageMeetup.creator))
        .filter(
            CottageMeetup.creator_id == creator_id,
            CottageMeetup.client_idempotency_key == key,
        )
        .first()
    )


def _replay_idempotent(db: Session, creator_id: int, key: str) -> MeetupResponse:
    existing = _load_idempotent_meetup(db, creator_id, key)
    if existing is None:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="Idempotency-Key conflicts with an existing record",
        )
    if existing.deleted_at is not None:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="Idempotency-Key was already used by a deleted meetup; use a new key",
        )
    return _to_response(existing)


def _segments_to_storage(value) -> list[dict]:
    return [segment.model_dump(mode="json") for segment in value]


@router.post("", response_model=MeetupResponse, status_code=status.HTTP_201_CREATED)
def create_meetup(
    payload: MeetupCreateRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
    idempotency_key: str | None = Header(default=None, alias="Idempotency-Key"),
) -> MeetupResponse:
    ensure_partner(current_user)
    if idempotency_key is not None:
        idempotency_key = idempotency_key.strip()
        if not idempotency_key or len(idempotency_key) > 128:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="Invalid Idempotency-Key")
        existing = _load_idempotent_meetup(db, current_user.id, idempotency_key)
        if existing is not None:
            return _replay_idempotent(db, current_user.id, idempotency_key)
    meetup = CottageMeetup(
        creator_id=current_user.id,
        title=payload.title,
        location=payload.location,
        meet_at=payload.meet_at,
        end_at=payload.end_at,
        note=payload.note,
        segments=_segments_to_storage(payload.segments),
        linked_wish_ids=payload.linked_wish_ids,
        client_idempotency_key=idempotency_key,
    )
    db.add(meetup)
    try:
        # Flush to assign ``rid`` before the notification references it. The
        # plan and its in-app notification then commit atomically: a failed
        # notification write rolls the plan back too, and a replay can never
        # return a plan whose notification was silently dropped.
        db.flush()
    except IntegrityError:
        db.rollback()
        if idempotency_key is None:
            raise
        return _replay_idempotent(db, current_user.id, idempotency_key)

    notify_partners(
        db,
        type="meetup.created",
        title=f"{current_user.nickname} 安排了一次见面",
        body=meetup.title[:160],
        link="/cottage/meetups",
        source_type="meetup",
        source_id=meetup.rid,
        exclude_user_id=current_user.id,
    )
    db.commit()
    return _to_response(_load_meetup(db, meetup.rid))


@router.get("", response_model=MeetupListResponse)
def list_meetups(
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
) -> MeetupListResponse:
    ensure_partner(current_user)
    now = _now()
    items = (
        db.query(CottageMeetup)
        .options(joinedload(CottageMeetup.creator))
        .filter(CottageMeetup.deleted_at.is_(None))
        .order_by(CottageMeetup.meet_at.asc())
        .all()
    )
    next_meetup = next(
        (item for item in items if item.meet_at >= now),
        None,
    )
    return MeetupListResponse(
        items=[_to_response(item, now) for item in items],
        next=_to_response(next_meetup, now) if next_meetup else None,
    )


@router.get("/{rid}", response_model=MeetupResponse)
def get_meetup(
    rid: str,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
) -> MeetupResponse:
    ensure_partner(current_user)
    return _to_response(_load_meetup(db, rid))


@router.patch("/{rid}", response_model=MeetupResponse)
def update_meetup(
    rid: str,
    payload: MeetupUpdateRequest,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
) -> MeetupResponse:
    ensure_partner(current_user)
    meetup = _load_meetup(db, rid)

    data = payload.model_dump(exclude_unset=True)
    expected_version = data.pop("version", None)
    # A client that never loaded a version still edits against the row we just
    # read; that read is what the merged window below was validated against.
    base_version = meetup.version if expected_version is None else expected_version
    if base_version != meetup.version:
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail=(
                "Meetup was modified by your partner "
                f"(current version {meetup.version}, expected {base_version})"
            ),
        )
    if "segments" in data and data["segments"] is not None:
        data["segments"] = _segments_to_storage(payload.segments or [])

    meet_at = data.get("meet_at", meetup.meet_at)
    end_at = data.get("end_at", meetup.end_at)
    if end_at is not None and end_at < meet_at:
        raise HTTPException(
            status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
            detail="end_at must not be earlier than meet_at",
        )

    # Write conditionally on the version the validation above was computed from:
    # two partners editing different time fields concurrently would otherwise both
    # pass their own check and leave a record where end_at precedes meet_at.
    values = {
        field: data[field]
        for field in ("title", "location", "meet_at", "end_at", "note", "segments", "linked_wish_ids")
        if field in data
    }
    values["version"] = base_version + 1
    result = db.execute(
        update(CottageMeetup)
        .where(
            CottageMeetup.id == meetup.id,
            CottageMeetup.version == base_version,
            CottageMeetup.deleted_at.is_(None),
        )
        .values(**values)
    )
    if result.rowcount == 0:
        db.rollback()
        # Column-level select: the identity map still holds the version this
        # request validated against, so re-reading the object would not help.
        current_version = db.query(CottageMeetup.version).filter(CottageMeetup.rid == rid).scalar()
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail=(
                "Meetup was modified by your partner "
                f"(current version {current_version}, expected {base_version})"
            ),
        )
    db.commit()
    db.refresh(meetup)
    return _to_response(meetup)


@router.delete("/{rid}", status_code=status.HTTP_204_NO_CONTENT, response_model=None)
def delete_meetup(
    rid: str,
    db: Session = Depends(get_db),
    current_user: User = Depends(get_current_user),
) -> None:
    ensure_partner(current_user)
    meetup = _load_meetup(db, rid)
    meetup.deleted_at = _now()
    db.commit()
