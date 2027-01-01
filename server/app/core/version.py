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

"""Single source of truth for the running application version.

The repository root ``VERSION`` file is authoritative, but it cannot be read
at runtime from a production image (the server image is built from the
``server/`` context and runs on a read-only root filesystem), so the value is
injected as ``APP_VERSION`` at image build time. Resolution order:

1. ``APP_VERSION`` env — set by ``.github/workflows/docker-publish.yml`` from
   the release tag, so GHCR images report their real version.
2. The repository ``VERSION`` file, found by walking up from this module —
   covers local development where the tree is checked out.
3. ``unknown`` — e.g. an image built on the server with ``IMAGE_TAG=latest``.

Keeping the fallback here (rather than a hard-coded constant) is deliberate: a
second literal would drift exactly like ``web/package.json`` and ``README.md``
already did against ``VERSION``.
"""

from __future__ import annotations

import os
from pathlib import Path

UNKNOWN_VERSION = "unknown"

_VERSION_ENV = "APP_VERSION"
# How many parent directories to probe for VERSION/ before giving up. Enough to
# cover <root>/server/app/core/version.py without scanning the filesystem.
_MAX_PARENTS = 6


def _read_version_file() -> str | None:
    """Return the trimmed contents of the nearest ``VERSION`` file, if any."""
    directory = Path(__file__).resolve().parent
    for _ in range(_MAX_PARENTS):
        candidate = directory / "VERSION"
        try:
            if candidate.is_file():
                value = candidate.read_text(encoding="utf-8").strip()
                return value or None
        except OSError:
            # Unreadable (permissions/odd mount): treat as "not found" rather
            # than failing app import.
            return None
        parent = directory.parent
        if parent == directory:
            break
        directory = parent
    return None


def resolve_version() -> tuple[str, str]:
    """Return ``(version, source)`` where source is ``env``/``file``/``unknown``."""
    env_value = os.environ.get(_VERSION_ENV, "").strip()
    if env_value:
        return env_value, "env"

    file_value = _read_version_file()
    if file_value:
        return file_value, "file"

    return UNKNOWN_VERSION, "unknown"


def app_version() -> str:
    """Version string only — use :func:`resolve_version` when provenance matters."""
    return resolve_version()[0]


def has_known_version(version: str | None = None) -> bool:
    """True when the instance can state its own version precisely."""
    current = app_version() if version is None else version
    return bool(current) and current != UNKNOWN_VERSION
