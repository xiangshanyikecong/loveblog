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

"""Upstream release lookup for the "check for updates" feature.

Design notes live in ``docs/design/UPDATE_CHECK_AND_APPLY_DESIGN.md``. Three
properties matter more than anything else here:

* **Never blocks the app.** GitHub may be slow, rate-limited or unreachable
  (intranet installs). Every failure is recorded as ``check_status`` and the
  previously known release is kept — a flaky network must not erase the fact
  that an update exists.
* **Bounded outbound traffic.** A 6-hour cache plus a minimum interval between
  attempts keeps anonymous API usage (60/hour/IP) far below the ceiling.
* **Redis is optional.** Cache and throttle state live in Redis so it survives a
  restart, with an in-process fallback so a Redis blip degrades the feature
  instead of raising.
"""

from __future__ import annotations

import json
import logging
import re
import threading
import time
from datetime import datetime, timezone
from typing import Any

import httpx
from packaging.version import InvalidVersion, Version

from app.core.config import settings
from app.core.version import UNKNOWN_VERSION, resolve_version
from app.db.redis import get_redis

logger = logging.getLogger(__name__)

RELEASE_CACHE_KEY = "update:release"
# 最后一次「成功」看到的发布单独存一份，且不受失败条目的短 TTL 影响。
# 失败条目只活 ERROR_CACHE_TTL_SECONDS（好让下一轮尽快重试），如果最后已知的
# 发布跟着它一起过期，一次网络抖动就会把「上游有 1.0.5」这条事实抹干净，
# 后台反而显示"从未检查过"。
RELEASE_GOOD_KEY = "update:release:good"
GOOD_KNOWN_TTL_SECONDS = 7 * 24 * 3600
LAST_CHECK_KEY = "update:last_check_at"
# An error entry expires sooner than a successful one so a transient failure is
# retried on the next poll instead of pinning "unreachable" for six hours.
ERROR_CACHE_TTL_SECONDS = 600
LAST_CHECK_TTL_SECONDS = 7 * 24 * 3600

STATUS_OK = "ok"
STATUS_UNREACHABLE = "unreachable"
STATUS_DISABLED = "disabled"
STATUS_INVALID_REPO = "invalid_repo"
STATUS_THROTTLED = "throttled"

NOTES_LIMIT = 4000

_REPO_SLUG_RE = re.compile(r"^[A-Za-z0-9_.-]{1,100}/[A-Za-z0-9_.-]{1,100}$")
_TAG_SAFE_RE = re.compile(r"^v?[0-9][0-9A-Za-z.-]{0,39}$")

_mem_lock = threading.Lock()
_mem_cache: dict[str, tuple[float, Any]] = {}


# ── Best-effort state store (Redis with in-process fallback) ────────────────
def _mem_get(key: str) -> Any | None:
    with _mem_lock:
        entry = _mem_cache.get(key)
        if entry is None:
            return None
        expires_at, value = entry
        if expires_at < time.time():
            _mem_cache.pop(key, None)
            return None
        return value


def _mem_set(key: str, value: Any, ttl_seconds: int) -> None:
    with _mem_lock:
        _mem_cache[key] = (time.time() + max(1, ttl_seconds), value)


def _store_get(key: str) -> Any | None:
    try:
        raw = get_redis().get(key)
    except Exception:
        logger.debug("Update state store read failed for %s", key, exc_info=True)
        return _mem_get(key)
    if raw is None:
        return _mem_get(key)
    try:
        return json.loads(raw)
    except (TypeError, ValueError):
        logger.warning("Corrupted update state entry for %s; ignoring", key)
        return None


def _store_set(key: str, value: Any, ttl_seconds: int) -> None:
    try:
        get_redis().setex(key, ttl_seconds, json.dumps(value, ensure_ascii=False, default=str))
    except Exception:
        logger.debug("Update state store write failed for %s", key, exc_info=True)
    _mem_set(key, value, ttl_seconds)


def _store_delete(key: str) -> None:
    try:
        get_redis().delete(key)
    except Exception:
        logger.debug("Update state store delete failed for %s", key, exc_info=True)
    with _mem_lock:
        _mem_cache.pop(key, None)


# ── Version helpers ─────────────────────────────────────────────────────────
def parse_version(raw: str | None) -> Version | None:
    """Parse a semver-ish version, tolerating a leading ``v`` and bad input."""
    text = (raw or "").strip()
    if not text:
        return None
    if text[0] in "vV":
        text = text[1:]
    try:
        return Version(text)
    except InvalidVersion:
        return None


def normalize_repo_slug(raw: str) -> str | None:
    """Accept ``owner/repo`` or a full GitHub URL and return a validated slug."""
    candidate = (raw or "").strip().rstrip("/")
    if not candidate:
        return None
    candidate = re.sub(r"^https?://(?:www\.)?github\.com/", "", candidate, flags=re.IGNORECASE)
    candidate = candidate.removesuffix(".git").strip("/")
    return candidate if _REPO_SLUG_RE.match(candidate) else None


def is_safe_tag(raw: str | None) -> bool:
    """Only versions matching this may ever reach the updater's argv."""
    text = (raw or "").strip()
    return bool(text) and bool(_TAG_SAFE_RE.match(text))


def _as_utc(value: datetime | None) -> datetime | None:
    if value is None:
        return None
    return value if value.tzinfo else value.replace(tzinfo=timezone.utc)


def _iso(value: datetime | None) -> str | None:
    normalized = _as_utc(value)
    return normalized.isoformat().replace("+00:00", "Z") if normalized else None


# ── GitHub Releases ─────────────────────────────────────────────────────────
def _release_item(raw: dict) -> dict | None:
    """Normalize one GitHub release payload; None when unusable (no tag/draft)."""
    tag = str(raw.get("tag_name") or "").strip()
    if not tag or raw.get("draft"):
        return None
    version = tag[1:] if tag[:1] in ("v", "V") else tag
    notes = str(raw.get("body") or "").strip()
    if len(notes) > NOTES_LIMIT:
        notes = notes[:NOTES_LIMIT].rstrip() + "\n…"
    assets = []
    for asset in (raw.get("assets") or [])[:20]:
        if not isinstance(asset, dict):
            continue
        assets.append(
            {
                "name": str(asset.get("name") or "")[:120],
                "size": int(asset.get("size") or 0),
            }
        )
    return {
        "tag": tag,
        "version": version,
        "prerelease": bool(raw.get("prerelease")),
        "name": str(raw.get("name") or tag)[:200],
        "published_at": raw.get("published_at"),
        "html_url": str(raw.get("html_url") or "")[:300],
        "notes": notes,
        "assets": assets,
    }


def select_release(items: list[dict], include_prereleases: bool) -> dict | None:
    """Newest acceptable release by version (published_at breaks ties)."""
    candidates = []
    for raw in items:
        if not isinstance(raw, dict):
            continue
        item = _release_item(raw)
        if item is None:
            continue
        parsed = parse_version(item["version"])
        if parsed is None:
            continue
        if item["prerelease"] and not include_prereleases:
            continue
        candidates.append((parsed, str(item.get("published_at") or ""), item))
    if not candidates:
        return None
    candidates.sort(key=lambda pair: (pair[0], pair[1]))
    return candidates[-1][2]


def _fetch_releases(slug: str) -> list[dict]:
    base = settings.update_github_api_base.strip().rstrip("/") or "https://api.github.com"
    url = f"{base}/repos/{slug}/releases"
    headers = {
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "lovejournal-update-check",
    }
    token = settings.update_github_token.strip()
    if token:
        headers["Authorization"] = f"Bearer {token}"
    with httpx.Client(timeout=settings.update_check_timeout_seconds) as client:
        response = client.get(url, params={"per_page": 10}, headers=headers)
        response.raise_for_status()
        payload = response.json()
    if not isinstance(payload, list):
        raise ValueError("unexpected releases payload")
    return payload


def update_available(current_version: str, latest: dict | None) -> bool:
    """True when the instance runs an older version than ``latest``."""
    if not latest:
        return False
    current = parse_version(current_version)
    candidate = parse_version(str(latest.get("version") or ""))
    if current is None or candidate is None:
        # An untagged image ("latest"/"unknown") cannot be compared safely.
        return False
    return candidate > current


# ── Public API ──────────────────────────────────────────────────────────────
def read_cache() -> dict:
    cached = _store_get(RELEASE_CACHE_KEY)
    return cached if isinstance(cached, dict) else {}


def seconds_until_next_check() -> int:
    last = _store_get(LAST_CHECK_KEY)
    try:
        last_ts = float(last) if last is not None else 0.0
    except (TypeError, ValueError):
        last_ts = 0.0
    remaining = settings.update_check_min_interval_seconds - (time.time() - last_ts)
    return int(remaining) if remaining > 0 else 0


def _write_cache(
    *,
    latest: dict | None,
    check_status: str,
    check_error: str | None,
    checked_at: float,
) -> dict:
    if check_status == STATUS_OK:
        if isinstance(latest, dict):
            _store_set(
                RELEASE_GOOD_KEY,
                {"latest": latest, "checked_at": checked_at},
                GOOD_KNOWN_TTL_SECONDS,
            )
        else:
            # A successful query that legitimately found no release must clear the
            # long-lived copy too. Otherwise a deleted upstream release keeps being
            # resurrected for a week: the panel offers an upgrade, and submitting it
            # fails with no_release_info.
            _store_delete(RELEASE_GOOD_KEY)
        ttl = settings.update_check_cache_ttl_seconds
    else:
        # Failure entries expire soon so the next poll retries, but they must not
        # be the reason "we know about v1.0.5" disappears: fall back to the
        # last-known-good release rather than reporting an empty upstream.
        if not isinstance(latest, dict):
            good = _read_good()
            latest = good.get("latest") if good else None
        ttl = min(settings.update_check_cache_ttl_seconds, ERROR_CACHE_TTL_SECONDS)
    payload = {
        "latest": latest,
        "check_status": check_status,
        "check_error": check_error,
        "checked_at": checked_at,
    }
    _store_set(RELEASE_CACHE_KEY, payload, ttl)
    return payload


def _read_good() -> dict:
    good = _store_get(RELEASE_GOOD_KEY)
    if not isinstance(good, dict) or not isinstance(good.get("latest"), dict):
        return {}
    return good


def refresh(force: bool = False) -> dict:
    """Return the release cache, hitting GitHub only when actually due.

    Fresh cache short-circuits the network; ``force`` bypasses the cache age but
    still honours the minimum interval, which the caller surfaces as HTTP 429.
    """
    cached = read_cache()
    checked_at = float(cached.get("checked_at") or 0.0)
    fresh = (time.time() - checked_at) < settings.update_check_cache_ttl_seconds

    if not force:
        if fresh:
            return cached
    elif seconds_until_next_check() > 0 and cached:
        return {**cached, "check_status": STATUS_THROTTLED}

    _store_set(LAST_CHECK_KEY, time.time(), LAST_CHECK_TTL_SECONDS)

    if not settings.update_check_enabled:
        return _write_cache(
            latest=cached.get("latest"),
            check_status=STATUS_DISABLED,
            check_error=None,
            checked_at=time.time(),
        )

    slug = normalize_repo_slug(settings.update_repo_slug)
    if slug is None:
        logger.warning("UPDATE_REPO_SLUG is not an owner/repo slug; update check skipped")
        return _write_cache(
            latest=cached.get("latest"),
            check_status=STATUS_INVALID_REPO,
            check_error="UPDATE_REPO_SLUG 不是合法的 owner/repo",
            checked_at=time.time(),
        )

    try:
        latest = select_release(
            _fetch_releases(slug), settings.update_include_prereleases
        )
    except Exception as exc:  # network/HTTP/JSON — never propagate to the caller
        logger.info("Update check failed: %s", exc)
        return _write_cache(
            latest=cached.get("latest"),
            check_status=STATUS_UNREACHABLE,
            check_error=str(exc)[:300],
            checked_at=time.time(),
        )

    return _write_cache(
        latest=latest,
        check_status=STATUS_OK,
        check_error=None,
        checked_at=time.time(),
    )


def invalidate_cache() -> None:
    """Drop the cached release (used after a successful upgrade)."""
    _store_delete(RELEASE_CACHE_KEY)
    _store_delete(RELEASE_GOOD_KEY)


def build_status(current_version: str | None = None) -> dict:
    """Snapshot of version + upstream state, for the admin panel response."""
    version, source = (current_version, "env") if current_version else resolve_version()
    # ``latest`` is what an image built on the server carries (IMAGE_TAG default).
    # It is not a precise version, so report it as unknown: the panel must not
    # claim "you are on latest" from a tag that literally says "latest".
    if version.lower() in {"latest", "unknown"}:
        version, source = UNKNOWN_VERSION, "unknown"
    cached = read_cache()
    latest = cached.get("latest") if isinstance(cached.get("latest"), dict) else None
    checked_at = float(cached.get("checked_at") or 0.0)
    # ``check_status == ok`` with no release is a *successful* answer of "the
    # upstream has no release", not a gap to paper over: resurrecting the
    # long-lived copy there would advertise an upgrade that fails on submit.
    # Everything else (never checked, failed entry that already expired) falls
    # back so the panel keeps showing what was last learned, and when.
    if latest is None and cached.get("check_status") != STATUS_OK:
        # A failure entry expires quickly so it gets retried; once it is gone the
        # panel must still show the release we last learned about (and when),
        # rather than degrading to "never checked, nothing known".
        good = _read_good()
        if good:
            latest = good["latest"]
            if not checked_at:
                try:
                    checked_at = float(good.get("checked_at") or 0.0)
                except (TypeError, ValueError):
                    checked_at = 0.0

    return {
        "current_version": version or UNKNOWN_VERSION,
        "version_source": source,
        "check_enabled": settings.update_check_enabled,
        "include_prereleases": settings.update_include_prereleases,
        "latest": latest,
        "update_available": update_available(version, latest),
        "check_status": cached.get("check_status") or STATUS_THROTTLED,
        "check_error": cached.get("check_error"),
        "last_checked_at": _iso(datetime.fromtimestamp(checked_at, tz=timezone.utc))
        if checked_at
        else None,
        "next_check_after_seconds": seconds_until_next_check(),
    }
