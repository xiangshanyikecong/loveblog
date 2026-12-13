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

"""Partner timezone + quiet-hours helpers.

Times are stored in UTC everywhere; these helpers only translate a user's
IANA timezone into local time for the partner clock and decide whether a
push should be suppressed by the user's quiet window.
"""
from __future__ import annotations

import re
from datetime import datetime, timezone
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from app.models.user import User

HHMM_RE = re.compile(r"^([01]\d|2[0-3]):([0-5]\d)$")


def is_valid_timezone(value: str) -> bool:
    try:
        ZoneInfo(value)
    except (ZoneInfoNotFoundError, ValueError):
        return False
    return True


def normalize_timezone(value: str | None) -> str | None:
    """Trim and validate an IANA timezone name; ``None``/blank clears it."""
    if value is None:
        return None
    normalized = value.strip()
    if not normalized:
        return None
    if not is_valid_timezone(normalized):
        raise ValueError("Unknown IANA timezone")
    return normalized


def normalize_hhmm(value: str | None) -> str | None:
    """Trim and validate a ``HH:MM`` wall-clock value; blank clears it."""
    if value is None:
        return None
    normalized = value.strip()
    if not normalized:
        return None
    if not HHMM_RE.match(normalized):
        raise ValueError("Expected HH:MM between 00:00 and 23:59")
    return normalized


def _minutes_of_day(value: str) -> int | None:
    """Parse ``HH:MM`` defensively; stored values may predate validation."""
    try:
        hour, minute = value.split(":")
        hour_value = int(hour)
        minute_value = int(minute)
    except (AttributeError, TypeError, ValueError):
        return None
    if not (0 <= hour_value <= 23 and 0 <= minute_value <= 59):
        return None
    return hour_value * 60 + minute_value


def local_now(user: User, at: datetime | None = None) -> datetime | None:
    """Return ``at`` (default: now) converted to the user's timezone."""
    name = getattr(user, "timezone", None)
    if not name:
        return None
    moment = at or datetime.now(timezone.utc)
    if moment.tzinfo is None:
        moment = moment.replace(tzinfo=timezone.utc)
    try:
        return moment.astimezone(ZoneInfo(name))
    except (ZoneInfoNotFoundError, ValueError):
        return None


def in_quiet_hours(user: User, at: datetime | None = None) -> bool:
    """True when the user's local wall clock falls inside their quiet window.

    Windows may cross midnight (e.g. ``22:30``..``08:00``). A missing
    timezone or a start equal to the end disables the feature.
    """
    start = getattr(user, "quiet_hours_start", None)
    end = getattr(user, "quiet_hours_end", None)
    if not start or not end or start == end:
        return False
    local = local_now(user, at)
    if local is None:
        return False
    minutes = local.hour * 60 + local.minute
    start_minutes = _minutes_of_day(start)
    end_minutes = _minutes_of_day(end)
    if start_minutes is None or end_minutes is None:
        return False
    if start_minutes < end_minutes:
        return start_minutes <= minutes < end_minutes
    return minutes >= start_minutes or minutes < end_minutes
