#!/usr/bin/env bash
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

# updater 容器的入口：只做一件与信任有关的最小配置，然后 exec 真正的服务。
#
# 仓库是宿主机用户的工作副本，容器里以 root 跑 git 会撞上「detected dubious
# ownership」。Git 只接受按路径逐个信任；写成 '*' 等于对任何目录放行，会把
# 这个持有 docker.sock 的容器变成任意路径下的 git 执行器。
set -euo pipefail

if [ -n "${REPO_DIR:-}" ]; then
    git config --global --add safe.directory "$REPO_DIR"
fi

exec "$@"
