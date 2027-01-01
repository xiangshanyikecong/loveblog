#!/usr/bin/env bash
# Love Journal updater sidecar 启停脚本。
#
# 用法：
#   ./tools/updater/run.sh install   # 生成令牌（若缺）+ 探测主栈网络 + 构建并启动
#   ./tools/updater/run.sh up        # 启动/重建
#   ./tools/updater/run.sh down      # 停止（不删卷）
#   ./tools/updater/run.sh status    # 状态与健康检查日志
#   ./tools/updater/run.sh logs      # 跟踪 updater 自身日志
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

# 读取 .env.production 里的一个键。语义与 deploy.sh 保持一致：键两端空白裁剪，
# 值原样保留（只去行尾 CR 与成对引号），绝不为了整洁裁剪凭据。
read_env_value() {
    local key="$1" line value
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
        printf '%s' "$value"
        return 0
    done < "$ENV_FILE"
    return 1
}

ensure_token() {
    local token
    if token="$(read_env_value UPDATER_TOKEN)" && [ -n "${token// }" ]; then
        printf '%s' "$token"
        return 0
    fi
    info "🔑 .env.production 中没有 UPDATER_TOKEN，生成一个 32 字节随机令牌并追加"
    if command -v openssl &> /dev/null; then
        token="$(openssl rand -hex 32)"
    else
        token="$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')"
    fi
    [ -n "$token" ] || die "令牌生成失败（openssl 与 /dev/urandom 都不可用）"
    # 只追加新行，不重写既有内容；文件缺尾换行时先补一个。
    if [ -s "$ENV_FILE" ] && [ -n "$(tail -c 1 "$ENV_FILE")" ]; then
        echo "" >> "$ENV_FILE"
    fi
    echo "UPDATER_TOKEN=$token" >> "$ENV_FILE"
    chmod 600 "$ENV_FILE" 2>/dev/null || true
    printf '%s' "$token"
}

# updater 在主栈网络里的固定地址。留空时后端只会显示手动命令、不显示升级按钮，
# 所以启用 sidecar 就应当把它填上——写回 .env.production 而不是只提示用户去改，
# 否则"一键升级"总卡在这一步。写法与 deploy.sh 定版部署一致：逐行复制，只动这一
# 个键，其余内容（含口令）原样保留。
UPDATER_URL="http://love-updater:8090"

ensure_base_url() {
    local current
    current="$(read_env_value UPDATER_BASE_URL || true)"
    if [ "${current// }" = "$UPDATER_URL" ]; then
        return 0
    fi
    info "🔧 将 UPDATER_BASE_URL 写入 .env.production（原值：${current:-空}）"
    if ! awk -v url="$UPDATER_URL" '
        BEGIN { found = 0 }
        /^[[:space:]]*UPDATER_BASE_URL[[:space:]]*=/ {
            if (!found) { print "UPDATER_BASE_URL=" url; found = 1 }
            next
        }
        { print }
        END { if (!found) print "UPDATER_BASE_URL=" url }
    ' "$ENV_FILE" > "$ENV_FILE.tmp"; then
        rm -f "$ENV_FILE.tmp"
        die "写入 UPDATER_BASE_URL 失败"
    fi
    mv "$ENV_FILE.tmp" "$ENV_FILE"
    chmod 600 "$ENV_FILE" 2>/dev/null || true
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

CMD="${1:-install}"

if [ "$CMD" = "token" ]; then
    [ -f "$ENV_FILE" ] || die "缺少 $ENV_FILE"
    read_env_value UPDATER_TOKEN || die "UPDATER_TOKEN 未配置"
    echo ""
    exit 0
fi

[ -f "$ENV_FILE" ] || die "缺少 $ENV_FILE（请先按部署指南完成主栈部署）"
[ -f "$COMPOSE_FILE" ] || die "缺少 $COMPOSE_FILE"

export UPDATER_TOKEN
UPDATER_TOKEN="$(ensure_token)"
export LOVE_NETWORK
LOVE_NETWORK="$(detect_network)"
export REPO_HOST_DIR="$REPO_DIR"

info "🌐 主栈网络: $LOVE_NETWORK"
info "📁 仓库目录: $REPO_DIR"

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
        echo "     UPDATER_TOKEN=<见 ./tools/updater/run.sh token>   （缺失时本脚本已生成并追加）"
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
    *)
        die "未知命令: $CMD（可用 install/up/down/status/logs/token）"
        ;;
esac
