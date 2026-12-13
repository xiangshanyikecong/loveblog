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

"""Shared SQLAlchemy column types."""
from __future__ import annotations

from datetime import datetime, timezone

from sqlalchemy import DateTime
from sqlalchemy.types import TypeDecorator


def utc_representable(value: datetime) -> bool:
    """Whether ``value`` still fits ``datetime`` once shifted to UTC.

    ``astimezone`` raises ``OverflowError`` for an aware value hugging either
    bound (``0001-01-01T00:00+01:00``), which would abort a write at bind time.
    Callers that ingest untrusted datetimes check this first so a single bad
    record can be skipped instead of rolling back everything around it.
    """
    if value.tzinfo is None:
        return True
    try:
        value.astimezone(timezone.utc)
    except (OverflowError, OSError, ValueError):
        return False
    return True


class UTCDateTime(TypeDecorator):
    """Timezone-aware datetime normalized to UTC at the storage boundary.

    SQLite's ``DateTime`` formatter silently drops ``tzinfo``, so an aware
    value such as ``2027-01-20T10:00+08:00`` would be persisted as the wall
    time ``10:00`` and later misread as UTC (an 8-hour shift). Converting to
    UTC on bind and re-attaching UTC on result keeps both SQLite and
    PostgreSQL round-tripping the same instant.
    """

    impl = DateTime(timezone=True)
    cache_ok = True

    def process_bind_param(self, value: datetime | None, dialect) -> datetime | None:
        if value is None:
            return None
        if value.tzinfo is None:
            return value.replace(tzinfo=timezone.utc)
        return value.astimezone(timezone.utc)

    def process_result_value(self, value: datetime | None, dialect) -> datetime | None:
        if value is None:
            return None
        if value.tzinfo is None:
            return value.replace(tzinfo=timezone.utc)
        return value
