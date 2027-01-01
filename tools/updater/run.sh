#!/usr/bin/env bash
# Love Journal updater sidecar 启停脚本。
#
# 用法：
#   ./tools/updater/run.sh install   # 生成令牌（若缺）+ 探测主栈网络 + 构建并启动
#   ./tools/updater/run.sh up        # 启动/重建
#   ./tools/updater/run.sh down      # 停止（不删卷）
#   ./tools/updater/run.sh status    # 状态与健康检查日志
#   ./tools/updater/run.sh logs      # 跟踪 updater 自身日志
#   ./tools/updater/run.sh tasklog <task_id>   # 看某次部署的真实输出（状态卷里的日志）
#   ./tools/updater/run.sh token     # 打印当前令牌（仅本机排障用）
#
# 为什么单独一个脚本：updater 挂 docker.sock，等价于宿主机 root，属主必须清楚它
# 何时在跑。它不属于主 compose 项目（详见 docker-compose.updater.yml 顶部说明），
# 所以主栈的 `./deploy.sh` 不会启动它，需要显式执行本脚本启用一键升级。

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
ENV_FILE="$REPO_DIR/.env.production"
COMPOSE_FILE="$REPO_DIR/docker-compose.updater.yml"
PROJECT="love-updater"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

die() { echo -e "${RED}❌ $1${NC}" >&2; exit 1; }
info() { echo -e "${YELLOW}$1${NC}"; }
ok() { echo -e "${GREEN}✅ $1${NC}"; }

if ! command -v docker &> /dev/null; then
    die "未安装 docker，updater 需要 docker CLI 与 compose 插件"
fi
if docker compose version &> /dev/null; then
    COMPOSE="docker compose"
elif command -v docker-compose &> /dev/null; then
    COMPOSE="docker-compose"
else
    die "未找到 docker compose（可用 install-docker.sh 补全）"
fi

# 读取 .env.production 里的一个键。语义与 compose --env-file / deploy.sh 一致：
# 同名键以**最后一次**出现为准，键两端空白裁剪，值原样保留（只去行尾 CR 与成对
# 引号），绝不为了整洁裁剪凭据。
read_env_value() {
    local key="$1" line value found=0 picked=""
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%$'\r'}"
        [[ "$line" =~ ^[[:space:]]*# ]] && continue
        [[ "$line" != *=* ]] && continue
        value="${line#*=}"
        line="${line%%=*}"
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line%"${line##*[![:space:]]}"}"
        [ "$line" = "$key" ] || continue
        if [[ "$value" == \"*\" && "$value" == *\" ]] || [[ "$value" == \'*\' && "$value" == *\' ]]; then
            value="${value:1:${#value}-2}"
        fi
        found=1
        picked="$value"
    done < "$ENV_FILE"
    [ "$found" = 1 ] || return 1
    printf '%s' "$picked"
}

# 就地写入/更新一个键：只替换首次出现、删掉重复项，其余行（含口令）原样保留。
# 必须就地改：追加会在文件里留下同名多行，读到的与 compose 用的可能不是同一份。
write_env_value() {
    local key="$1" value="$2" tmp owner
    # 同目录 + mktemp + umask 077：这个文件里存的是令牌，默认 umask 出来的 0644
    # 中间态对本机其它进程就是明文可读；同目录还保证 mv 是同文件系统内的原子替换。
    tmp="$(umask 077; mktemp "$ENV_FILE.tmp.XXXXXX" 2>/dev/null)" || die "无法创建临时文件"
    owner="$(stat -c '%u:%g' "$ENV_FILE" 2>/dev/null || true)"
    if ! awk -v key="$key" -v value="$value" '
        BEGIN { found = 0 }
        $0 ~ "^[[:space:]]*" key "[[:space:]]*=" {
            if (!found) { print key "=" value; found = 1 }
            next
        }
        { print }
        END { if (!found) print key "=" value }
    ' "$ENV_FILE" > "$tmp"; then
        rm -f -- "$tmp"
        die "写入 $key 失败"
    fi
    chmod 600 "$tmp" 2>/dev/null || true
    if ! mv -f "$tmp" "$ENV_FILE"; then
        rm -f -- "$tmp"
        die "写入 $key 失败（mv）"
    fi
    # mv 换 inode 会把属主换成执行者；还回原属主，免得普通用户以后写不动自己的配置。
    if [ -n "$owner" ]; then
        chown "$owner" "$ENV_FILE" 2>/dev/null || true
    fi
    chmod 600 "$ENV_FILE" 2>/dev/null || true
}

ensure_token() {
    local token
    if token="$(read_env_value UPDATER_TOKEN)" && [ -n "${token// }" ]; then
        printf '%s' "$token"
        return 0
    fi
    # 提示必须走 stderr：本函数的 stdout 就是要交给调用方的令牌本身。
    info "🔑 .env.production 中没有 UPDATER_TOKEN，生成一个 32 字节随机令牌并写入" >&2
    if command -v openssl &> /dev/null; then
        token="$(openssl rand -hex 32)"
    else
        token="$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')"
    fi
    [ -n "$token" ] || die "令牌生成失败（openssl 与 /dev/urandom 都不可用）"
    # 只追加新行会留下多行同名键；能就地替换就就地替换（含把空值补上）。
    if [ ! -f "$ENV_FILE" ]; then
        : > "$ENV_FILE"
    fi
    write_env_value UPDATER_TOKEN "$token"
    printf '%s' "$token"
}

# updater 在主栈网络里的固定地址。留空时后端只会显示手动命令、不显示升级按钮，
# 所以启用 sidecar 就应当把它填上——写回 .env.production 而不是只提示用户去改，
# 否则"一键升级"总卡在这一步。
UPDATER_URL="http://love-updater:8090"

ensure_base_url() {
    local current
    current="$(read_env_value UPDATER_BASE_URL || true)"
    if [ "${current// }" = "$UPDATER_URL" ]; then
        return 0
    fi
    info "🔧 将 UPDATER_BASE_URL 写入 .env.production（原值：${current:-空}）"
    write_env_value UPDATER_BASE_URL "$UPDATER_URL"
}

detect_network() {
    local found
    # 主栈网络名由主栈项目名决定（默认仓库目录名），实测比猜名字可靠。
    found="$(docker network ls --filter name=love-network --format '{{.Name}}' | head -n1 || true)"
    if [ -z "$found" ]; then
        die "找不到主栈网络（love-network）。请先用 ./deploy.sh 部署主栈，再启用一键升级"
    fi
    printf '%s' "$found"
}

# 主栈的 compose 项目名。deploy.sh 不传 -p，项目名取自"运行时所在目录名"，而
# updater 容器里仓库挂在别处（见 docker-compose.updater.yml 顶部说明）——项目名
# 错了，compose 会把主栈当成另一套栈：既重建不到原容器，--remove-orphans 还可能
# 把它们当孤儿删掉。因此必须显式测出来并传给容器环境。
detect_project() {
    local labeled net
    labeled="$(docker inspect --format '{{ index .Config.Labels "com.docker.compose.project" }}' \
        love-backend-prod 2>/dev/null || true)"
    case "$labeled" in
        "" | "<no value>") ;;
        *)
            printf '%s' "$labeled"
            return 0
            ;;
    esac
    # 主栈容器不在了（例如刚 down）：compose 给未命名网络生成的名字是
    # "<项目名>_love-network"，剥掉后缀即为项目名。
    net="${LOVE_NETWORK:-}"
    if [ "${net%_love-network}" != "$net" ] && [ -n "${net%_love-network}" ]; then
        printf '%s' "${net%_love-network}"
        return 0
    fi
    basename "$REPO_DIR"
}

CMD="${1:-install}"

if [ "$CMD" = "token" ]; then
    [ -f "$ENV_FILE" ] || die "缺少 $ENV_FILE"
    current_token="$(read_env_value UPDATER_TOKEN || true)"
    [ -n "${current_token// }" ] || die "UPDATER_TOKEN 未配置（先跑 ./tools/updater/run.sh install 生成）"
    printf '%s\n' "$current_token"
    exit 0
fi

[ -f "$ENV_FILE" ] || die "缺少 $ENV_FILE（请先按部署指南完成主栈部署）"
[ -f "$COMPOSE_FILE" ] || die "缺少 $COMPOSE_FILE"

export UPDATER_TOKEN
UPDATER_TOKEN="$(ensure_token)"
# 允许运维显式覆盖（例如主栈跑在别的机器/项目名下）；没给才实测。
if [ -z "${LOVE_NETWORK:-}" ]; then
    LOVE_NETWORK="$(detect_network)"
fi
export LOVE_NETWORK
if [ -z "${MAIN_COMPOSE_PROJECT:-}" ]; then
    MAIN_COMPOSE_PROJECT="$(detect_project)"
fi
export MAIN_COMPOSE_PROJECT
# 关键：把宿主机仓库目录原样挂进容器的**同一路径**。主栈的 bind mount 写的是
# ./server/uploads 这类相对路径，由 dockerd 在宿主机上解析；容器里换成 /repo
# 就会让主栈挂到宿主机不存在的目录上（数据"看起来空了"）。
REPO_HOST_DIR="$REPO_DIR"
export REPO_HOST_DIR

info "🌐 主栈网络: $LOVE_NETWORK"
info "🏷️  主栈项目名: $MAIN_COMPOSE_PROJECT"
info "📁 仓库目录: $REPO_HOST_DIR"

run_compose() {
    (cd "$REPO_DIR" && $COMPOSE -p "$PROJECT" --env-file .env.production -f docker-compose.updater.yml "$@")
}

case "$CMD" in
    install|up)
        ensure_base_url
        run_compose up -d --build
        ok "updater 已启动（内网地址 $UPDATER_URL，未发布任何宿主端口）"
        echo "   主栈 backend 需要下面两个环境变量，后台才会出现「立即升级」按钮："
        echo "     UPDATER_BASE_URL=$UPDATER_URL   （已由本脚本写入 .env.production）"
        echo "     UPDATER_TOKEN=<见 ./tools/updater/run.sh token>   （缺失时本脚本已生成并写入 .env.production）"
        echo "   之后执行一次 ./deploy.sh 让后端读到它们（会重建 backend 容器）。"
        ;;
    down)
        run_compose down
        ok "updater 已停止（状态卷保留）"
        ;;
    status)
        run_compose ps
        run_compose logs --tail 20 updater || true
        ;;
    logs)
        run_compose logs -f updater
        ;;
    tasklog)
        # 部署过程的输出不在 updater 容器日志里：updater.py 把 deploy.sh 的
        # stdout/stderr 重定向到状态卷的 /state/<task_id>.log。status/logs 只能看到
        # sidecar 自己的动静，"任务卡在 running"要读的是这份文件。
        task_id="${2:-}"
        case "$task_id" in
            "") die "用法：./tools/updater/run.sh tasklog <task_id>（task_id 见后台「系统更新」页的任务卡片）" ;;
        esac
        # 只允许安全字符再拼进容器内路径：task_id 来自用户输入，不能带 / 或 ..
        case "$task_id" in
            *[!A-Za-z0-9_-]*) die "task_id 只允许字母/数字/下划线/短横线" ;;
        esac
        run_compose exec -T updater cat "/state/$task_id.log"
        ;;
    *)
        die "未知命令: $CMD（可用 install/up/down/status/logs/tasklog/token）"
        ;;
esac
