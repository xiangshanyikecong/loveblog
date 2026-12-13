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

import uuid
from datetime import datetime

from sqlalchemy import DateTime, ForeignKey, Integer, JSON, String, Text, UniqueConstraint, func
from sqlalchemy.orm import Mapped, mapped_column, relationship

from app.db.base import Base
from app.db.types import UTCDateTime


class CottageMeetup(Base):
    """A planned in-person meeting for long-distance partners (小屋·见面).

    Shared by both partners — either may create or edit. ``segments`` holds
    the trip legs (flight / train codes, cities, departure and arrival times)
    as JSON so itinerary shapes can evolve without migrations;
    ``linked_wish_ids`` references wish ``wid`` values ("见面愿望清单").

    All datetimes are stored UTC; clients render them in the viewer's local
    timezone and the partner-local clock is handled separately.
    """

    __tablename__ = "cottage_meetups"
    __table_args__ = (
        # Offline-replay dedup, mirroring wishes / reminders.
        UniqueConstraint(
            "creator_id", "client_idempotency_key", name="uq_cottage_meetup_creator_idempotency"
        ),
    )

    id: Mapped[int] = mapped_column(Integer, primary_key=True, index=True)
    rid: Mapped[str] = mapped_column(
        String(36), default=lambda: str(uuid.uuid4()), unique=True, nullable=False, index=True
    )
    creator_id: Mapped[int] = mapped_column(ForeignKey("users.id"), nullable=False, index=True)
    title: Mapped[str] = mapped_column(String(160), nullable=False)
    location: Mapped[str | None] = mapped_column(String(200), nullable=True)
    # When the couple actually meets (arrival / first moment together).
    # UTCDateTime keeps SQLite and PostgreSQL round-tripping the same instant.
    meet_at: Mapped[datetime] = mapped_column(UTCDateTime(), nullable=False, index=True)
    end_at: Mapped[datetime | None] = mapped_column(UTCDateTime(), nullable=True)
    note: Mapped[str | None] = mapped_column(Text, nullable=True)
    # List of {mode, code, from_city, to_city, depart_at, arrive_at, note}.
    segments: Mapped[list] = mapped_column(JSON, default=list, nullable=False)
    # Linked wish ``wid`` values shown as this meetup's checklist.
    linked_wish_ids: Mapped[list] = mapped_column(JSON, default=list, nullable=False)
    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), server_default=func.now(), nullable=False
    )
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True),
        server_default=func.now(),
        onupdate=func.now(),
        nullable=False,
    )
    deleted_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    version: Mapped[int] = mapped_column(Integer, default=1, nullable=False)
    client_idempotency_key: Mapped[str | None] = mapped_column(String(128), nullable=True)

    creator = relationship("User", foreign_keys=[creator_id])
