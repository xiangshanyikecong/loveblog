#!/bin/bash
# ============================================
# Love Journal Docker 版一键安装脚本
#（预构建镜像：免 Git、免源码、不在服务器上编译）
#
# 用法（在全新的 Linux 服务器上执行，一条命令）：
#   curl -fsSL https://raw.githubusercontent.com/xiangshanyikecong/loveblog/main/install-docker.sh | sudo bash
#
# 已下载到本地后执行：
#   sudo bash install-docker.sh
#
# 非交互安装（提前用环境变量传入，避免交互提问）：
#   curl -fsSL https://raw.githubusercontent.com/xiangshanyikecong/loveblog/main/install-docker.sh | sudo DOMAIN=love.example.com ACME_EMAIL=me@example.com bash
#
# 可选环境变量：
#   INSTALL_DIR=/opt/love-journal   指定安装目录（默认 ~/love-journal）
#   BRANCH=main                     指定代码分支（默认依次尝试 main / master）
#   GIT_REPO_URL=https://.../x.git  指定仓库地址（镜像 / fork）
#
# 与 install.sh（源码克隆版）的区别：
#   本脚本只下载运行所需文件（docker-compose.prod.yml、deploy.sh、nginx
#   配置、配置模板），应用镜像直接从 ghcr.io 拉取（GitHub Actions 预构建，
#   支持 x86_64/ARM64），全程无需 Git，也不在服务器上编译。
#   需要在服务器上本地构建（./deploy.sh --build）时，请改用源码版：
#   git clone https://github.com/xiangshanyikecong/loveblog.git
#
# 已安装过的情况下重复执行 = 更新运行文件并重新部署
#（.env.production 与全部数据均保留）。
#
# 数据保存位置（升级/重装均保留）：
#   server/uploads/    上传的媒体文件
#   server/backups/    应用自动备份 zip
#   postgres_data 卷   PostgreSQL 数据
#   redis_data 卷      Redis 数据（AOF 持久化）
# ============================================

# 兼容 `sh install-docker.sh` 调用：自动切换到 bash 重新执行
if [ -z "${BASH_VERSION:-}" ]; then
    if [ -f "${0:-}" ]; then exec bash "$0" "$@"; fi
    echo "❌ 请使用 bash 执行本脚本：curl -fsSL https://raw.githubusercontent.com/xiangshanyikecong/loveblog/main/install-docker.sh | sudo bash" >&2
    exit 1
fi

set -euo pipefail

GIT_REPO_URL="${GIT_REPO_URL:-https://github.com/xiangshanyikecong/loveblog.git}"
INSTALL_DIR="${INSTALL_DIR:-$HOME/love-journal}"
if [ -n "${BRANCH:-}" ]; then
    BRANCHES="$BRANCH"
else
    BRANCHES="main master"
fi

# 颜色
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

echo -e "${GREEN}🚀 Love Journal Docker 版一键安装开始${NC}"

# ---- 通用辅助函数 ----
as_root() {
    if [ "$(id -u)" = "0" ]; then
        "$@"
    elif command -v sudo &>/dev/null; then
        sudo "$@"
    else
        echo "❌ 需要 root 或 sudo 权限执行：$*" >&2
        return 1
    fi
}

download() {
    local url="$1" dest="$2"
    if command -v curl &>/dev/null; then
        curl -fsSL --connect-timeout 15 --retry 3 --retry-delay 2 "$url" -o "$dest"
    elif command -v wget &>/dev/null; then
        wget -q -T 20 -t 2 "$url" -O "$dest"
    else
        return 127
    fi
}

# ---- 1. 前置依赖检查（不需要 Git）----
MISSING=()
MISSING_NOTE=""
if ! command -v curl &>/dev/null && ! command -v wget &>/dev/null; then
    MISSING+=(curl)
    MISSING_NOTE="curl 与 wget 安装任意一个即可"
fi
command -v tar &>/dev/null || MISSING+=(tar)
command -v gzip &>/dev/null || MISSING+=(gzip)
command -v openssl &>/dev/null || MISSING+=(openssl)

if [ "${#MISSING[@]}" -gt 0 ]; then
    echo -e "${RED}❌ 缺少必要命令：${MISSING[*]}${NC}"
    if [ -n "$MISSING_NOTE" ]; then
        echo "  说明：$MISSING_NOTE"
    fi
    echo "  请先安装："
    if command -v apt-get &>/dev/null; then
        echo "    sudo apt-get update && sudo apt-get install -y ${MISSING[*]}"
    elif command -v dnf &>/dev/null; then
        echo "    sudo dnf install -y ${MISSING[*]}"
    elif command -v yum &>/dev/null; then
        echo "    sudo yum install -y ${MISSING[*]}"
    elif command -v apk &>/dev/null; then
        echo "    sudo apk add --no-cache ${MISSING[*]}"
    elif command -v zypper &>/dev/null; then
        echo "    sudo zypper install -y ${MISSING[*]}"
    elif command -v pacman &>/dev/null; then
        echo "    sudo pacman -S --noconfirm ${MISSING[*]}"
    else
        echo "    请安装 ${MISSING[*]} 后重试"
    fi
    exit 1
fi

# ---- Docker 安装（缺失时自动安装，需 root/sudo）----
# get.docker.com 不支持部分发行版（Alpine / openSUSE / Arch 以及华为 HCE /
# openEuler 等），这些系统改用发行版包管理器或官方镜像源安装。
install_docker_hce() {
    local major arch
    major="$(grep -E '^VERSION_ID=' /etc/os-release 2>/dev/null | head -n1 | cut -d= -f2 | tr -d '"')"
    case "$major" in
        2.0|22.03*) major=8 ;;
        *)          major=9 ;;
    esac
    case "$(uname -m)" in
        x86_64|amd64)   arch=x86_64 ;;
        aarch64|arm64)  arch=aarch64 ;;
        *) echo "❌ 不支持的 CPU 架构：$(uname -m)"; return 1 ;;
    esac
    mkdir -p /etc/yum.repos.d
    cat > /etc/yum.repos.d/docker-ce.repo <<EOF
[docker-ce-stable]
name=Docker CE Stable
baseurl=https://repo.huaweicloud.com/docker-ce/linux/centos/${major}/${arch}/stable
enabled=1
gpgcheck=1
gpgkey=https://repo.huaweicloud.com/docker-ce/linux/centos/gpg
EOF
    dnf -y install docker-ce docker-ce-cli containerd.io docker-compose-plugin
}

install_docker_alt() {
    if command -v apk &>/dev/null; then
        apk add --no-cache docker docker-cli-compose || return 1
    elif command -v zypper &>/dev/null; then
        zypper --non-interactive --gpg-auto-import-keys refresh >/dev/null 2>&1 || true
        zypper --non-interactive install docker || return 1
        zypper --non-interactive install docker-compose >/dev/null 2>&1 || true
    elif command -v pacman &>/dev/null; then
        pacman -Sy --noconfirm --needed docker docker-compose || return 1
    elif command -v apt-get &>/dev/null; then
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -y || true
        apt-get install -y docker.io || return 1
        apt-get install -y docker-compose-v2 >/dev/null 2>&1 \
            || apt-get install -y docker-compose >/dev/null 2>&1 || true
    elif command -v dnf &>/dev/null; then
        dnf -y install docker || return 1
        dnf -y install docker-compose-plugin >/dev/null 2>&1 \
            || dnf -y install docker-compose >/dev/null 2>&1 || true
    elif command -v yum &>/dev/null; then
        yum -y install docker || return 1
        yum -y install docker-compose-plugin >/dev/null 2>&1 \
            || yum -y install docker-compose >/dev/null 2>&1 || true
    else
        return 1
    fi
    return 0
}

install_docker() {
    if grep -qE '^ID="?(hce|openEuler)"?' /etc/os-release 2>/dev/null && command -v dnf &>/dev/null; then
        install_docker_hce
        return $?
    fi
    if grep -qE '^ID="?(alpine|opensuse|opensuse-leap|opensuse-tumbleweed|sles|arch|manjaro)"?' /etc/os-release 2>/dev/null; then
        install_docker_alt
        return $?
    fi
    echo "   正在通过 get.docker.com 官方脚本安装..."
    if download https://get.docker.com /tmp/get-docker.sh && sh /tmp/get-docker.sh; then
        rm -f /tmp/get-docker.sh
        return 0
    fi
    echo "   ⚠️  get.docker.com 安装失败，改用系统包管理器安装..."
    install_docker_alt
}

start_docker_service() {
    # 依次尝试 systemd / SysV service / OpenRC，尽力而为；是否就绪由 wait_for_docker 判定
    if command -v systemctl &>/dev/null; then
        as_root systemctl enable --now docker &>/dev/null || true
    fi
    if command -v service &>/dev/null; then
        as_root service docker start &>/dev/null || true
    fi
    if command -v rc-update &>/dev/null; then
        as_root rc-update add docker default &>/dev/null || true
    fi
    if command -v rc-service &>/dev/null; then
        as_root rc-service docker start &>/dev/null || true
    fi
}

# 返回 0 就绪 / 2 权限不足（非 docker 组）/ 1 超时未就绪
wait_for_docker() {
    local i=0 out=""
    while [ "$i" -lt 30 ]; do
        if out="$(docker info 2>&1)"; then
            return 0
        fi
        case "$out" in
            *"permission denied"*|*"Permission denied"*) return 2 ;;
        esac
        i=$((i + 1))
        sleep 1
    done
    return 1
}

# ---- 2. Docker（缺失时自动安装，需 root/sudo）----
if ! command -v docker &>/dev/null; then
    echo -e "${YELLOW}🐳 未检测到 Docker，尝试自动安装...${NC}"
    if [ "$(id -u)" = "0" ]; then
        if ! install_docker; then
            echo -e "${RED}❌ Docker 自动安装失败，请手动安装后重试：https://docs.docker.com/engine/install/${NC}"
            exit 1
        fi
    elif command -v sudo &>/dev/null; then
        if ! sudo bash -c "$(declare -f install_docker install_docker_hce install_docker_alt download); install_docker"; then
            echo -e "${RED}❌ Docker 自动安装失败，请手动安装后重试：https://docs.docker.com/engine/install/${NC}"
            exit 1
        fi
    else
        echo -e "${RED}❌ 未检测到 Docker 且无 root/sudo 权限，请先手动安装 Docker${NC}"
        echo "   参考：https://docs.docker.com/engine/install/"
        exit 1
    fi
    echo -e "${GREEN}✅ Docker 安装完成${NC}"
fi

# 老内核提示：CentOS 7（3.10 内核，2024-06 已 EOL）上，Docker 内置 seccomp 规则
# 不含新版 Alpine 镜像使用的较新系统调用，nginx 会启动即崩
# （pwrite() "Operation not permitted"）。deploy.sh 会自动探测并叠加
# docker-compose.legacy-docker.yml 缓解；根治需升级操作系统。
KERNEL_MAJOR="$(uname -r | cut -d. -f1)"
if [ -n "$KERNEL_MAJOR" ] && [ "$KERNEL_MAJOR" -lt 4 ] 2>/dev/null; then
    echo -e "${YELLOW}⚠️  检测到 ${KERNEL_MAJOR}.x 老内核（如 CentOS 7）。${NC}"
    echo "   新版镜像需对 nginx 容器关闭 seccomp 才能运行（deploy.sh 将自动探测并处理）。"
    echo "   该系统已停止维护，建议尽快迁移到受支持的系统（如 Debian 12 / Rocky 9）。"
fi

# 无论 Docker 当前是否已在运行，都尝试启用开机自启（幂等）；守护进程已就绪
# 时也不能跳过 enable，否则重启服务器后不会自动恢复。随后再单独判断是否需要
# 启动并等待守护进程就绪（HCE/openEuler 的 dnf 路径与 Alpine/openSUSE 等无
# systemd 的系统需要手动启动，未启动会导致后续 docker info 全部失败）。
start_docker_service || true
if ! docker info &>/dev/null; then
    echo "🔄 正在启动 Docker 服务..."
    DOCKER_WAIT_STATUS=0
    wait_for_docker || DOCKER_WAIT_STATUS=$?
    if [ "$DOCKER_WAIT_STATUS" -eq 2 ]; then
        echo -e "${RED}❌ 当前用户无权访问 Docker（需要 docker 组权限）${NC}"
        echo "  请执行：sudo usermod -aG docker \$USER，然后重新登录（或执行 newgrp docker）"
        exit 1
    elif [ "$DOCKER_WAIT_STATUS" -ne 0 ]; then
        echo -e "${RED}❌ Docker 守护进程未能启动${NC}"
        echo "  排查：systemctl status docker / service docker status / rc-service docker status"
        echo "  日志：journalctl -u docker --no-pager -n 50"
        exit 1
    fi
fi

# 通过 sudo 安装时，把真实用户加入 docker 组，方便后续免 sudo 执行 deploy.sh
if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ] && command -v usermod &>/dev/null; then
    case " $(id -nG "$SUDO_USER" 2>/dev/null || true) " in
        *" docker "*) ;;
        *)
            if as_root usermod -aG docker "$SUDO_USER" 2>/dev/null; then
                echo -e "${GREEN}✅ 已将 $SUDO_USER 加入 docker 组（重新登录后生效）${NC}"
            fi
            ;;
    esac
fi

# ---- 3. 确定安装目录（在本项目目录内运行则直接用当前目录）----
if [ -f "$(pwd)/docker-compose.prod.yml" ] && [ -f "$(pwd)/deploy.sh" ]; then
    INSTALL_DIR="$(pwd)"
    echo "📂 检测到已在本项目目录内，直接使用当前目录：$INSTALL_DIR"
fi

# ---- 4. 下载运行文件（从源码包中仅提取运行所需部分）----
# 仓库 tarball 仅含源码，不含任何用户数据，可安全覆盖以下运行文件；
# .env.production、nginx/ssl、nginx/certbot、server/uploads、server/backups
# 均不在复制范围内，绝不会被触碰。
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

SRC_DIR=""
for branch in $BRANCHES; do
    work="$TMP_DIR/${branch//\//_}"
    mkdir -p "$work"
    TARBALL_URL="${GIT_REPO_URL%.git}/archive/refs/heads/${branch}.tar.gz"
    echo "📥 下载运行文件（${branch} 分支）..."
    if download "$TARBALL_URL" "$work/loveblog.tar.gz" 2>/dev/null \
        && [ -s "$work/loveblog.tar.gz" ] \
        && tar -xzf "$work/loveblog.tar.gz" -C "$work" 2>/dev/null; then
        for d in "$work"/*/; do
            [ -d "$d" ] || continue
            if [ -f "${d}docker-compose.prod.yml" ] && [ -f "${d}deploy.sh" ]; then
                SRC_DIR="${d%/}"
                break
            fi
        done
    fi
    [ -n "$SRC_DIR" ] && break
done

# 运行所需文件清单（用于源码包校验与本地降级检查）
RUNTIME_FILES=(
    "docker-compose.prod.yml"
    "deploy.sh"
    ".env.production.example"
    "nginx/nginx.conf"
    "nginx/conf.d/love-journal.conf"
    "nginx/snippets/security-headers.conf"
)

# 一键升级 sidecar（可选功能，见部署指南「版本升级」一节）。不并入 RUNTIME_FILES：
# 不含该功能的旧分支源码包里没有这些文件，主栈安装不该因此失败（与
# docker-compose.legacy-docker.yml 同样的处理）；RUNTIME_FILES 校验的是必需文件。
UPDATER_FILES=(
    "docker-compose.updater.yml"
    "tools/updater/run.sh"
    "tools/updater/entrypoint.sh"
    "tools/updater/updater.py"
    "tools/updater/Dockerfile"
)
# 可选诊断脚本：updater 镜像只 COPY updater.py，缺它不影响构建与升级
UPDATER_OPTIONAL_FILES=("tools/updater/selfcheck.py")

have_local_runtime_files() {
    local f
    for f in "${RUNTIME_FILES[@]}"; do
        [ -f "$INSTALL_DIR/$f" ] || return 1
    done
    return 0
}

if [ -z "$SRC_DIR" ]; then
    # 下载失败：本地已有全套运行文件时降级继续（例如手动放置了文件、或
    # 仓库暂不可匿名访问的服务器环境），否则确实无法继续
    if have_local_runtime_files; then
        echo -e "${YELLOW}⚠️  下载运行文件失败（网络问题或仓库访问受限），继续使用本地已有文件${NC}"
    else
        echo -e "${RED}❌ 下载运行文件失败，且本地缺少运行文件，无法继续${NC}"
        echo "   可手动下载运行文件后重试，或检查网络后重新执行本脚本"
        exit 1
    fi
else
    # 校验源码包内运行文件齐全
    for f in "${RUNTIME_FILES[@]}"; do
        if [ ! -f "$SRC_DIR/$f" ]; then
            echo -e "${RED}❌ 源码包缺少运行文件：$f${NC}"
            exit 1
        fi
    done

    mkdir -p "$INSTALL_DIR/nginx/conf.d" "$INSTALL_DIR/nginx/snippets"
    cp -f "$SRC_DIR/docker-compose.prod.yml" "$INSTALL_DIR/"
    cp -f "$SRC_DIR/deploy.sh" "$INSTALL_DIR/"
    cp -f "$SRC_DIR/.env.production.example" "$INSTALL_DIR/"
    cp -f "$SRC_DIR/nginx/nginx.conf" "$INSTALL_DIR/nginx/"
    cp -f "$SRC_DIR/nginx/conf.d/love-journal.conf" "$INSTALL_DIR/nginx/conf.d/"
    cp -f "$SRC_DIR/nginx/snippets/security-headers.conf" "$INSTALL_DIR/nginx/snippets/"
    # 旧内核（CentOS 7 / 3.10）seccomp 兼容覆写：deploy.sh 探测到问题时自动叠加。
    # 旧版本的源码包可能不含此文件，缺失时跳过（deploy.sh 会提示但不阻断）。
    if [ -f "$SRC_DIR/docker-compose.legacy-docker.yml" ]; then
        cp -f "$SRC_DIR/docker-compose.legacy-docker.yml" "$INSTALL_DIR/"
    fi
    chmod +x "$INSTALL_DIR/deploy.sh"

    # 一键升级 sidecar：源码包里有就一并分发，重复执行本脚本即可为旧安装补齐
    # （cp -f 只覆盖这些仓库源码，不触碰 .env.production 与任何用户数据）。
    if [ -f "$SRC_DIR/docker-compose.updater.yml" ] && [ -f "$SRC_DIR/tools/updater/run.sh" ]; then
        mkdir -p "$INSTALL_DIR/tools/updater"
        for f in "${UPDATER_FILES[@]}"; do
            cp -f "$SRC_DIR/$f" "$INSTALL_DIR/$f"
        done
        for f in "${UPDATER_OPTIONAL_FILES[@]}"; do
            if [ -f "$SRC_DIR/$f" ]; then
                cp -f "$SRC_DIR/$f" "$INSTALL_DIR/$f"
            fi
        done
        # 与 deploy.sh 一致补上可执行位（源码包里的权限位不一定带 x）
        chmod +x "$INSTALL_DIR/tools/updater/run.sh"
    else
        echo -e "${YELLOW}⚠️  源码包不含一键升级文件（tools/updater/、docker-compose.updater.yml），已跳过${NC}"
        echo "   主栈不受影响；要启用后台「一键升级」请改用包含该功能的分支（BRANCH=<分支>）"
    fi
fi
cd "$INSTALL_DIR"
echo -e "${GREEN}✅ 运行文件已就绪：$INSTALL_DIR${NC}"

# ---- 5. 生成生产配置（已存在则保留，不覆盖用户数据）----
normalize_domain() {
    local d="${1:-}"
    d="${d//[[:space:]]/}"
    d="${d#http://}"
    d="${d#https://}"
    d="${d%%/*}"
    d="${d%.}"
    printf '%s' "$d" | tr '[:upper:]' '[:lower:]'
}

valid_domain() {
    case "${1:-}" in
        ""|*[!a-z0-9.-]*|.*|*.|-*|*-) return 1 ;;
        *.*) return 0 ;;
        *) return 1 ;;
    esac
}

valid_email() {
    case "${1:-}" in
        ""|*@|@*|*[[:space:]]*) return 1 ;;
        *@*.*) return 0 ;;
        *) return 1 ;;
    esac
}

is_placeholder_email() {
    case "${1:-}" in
        *@example.com|*@example.org|*@example.net) return 0 ;;
        *) return 1 ;;
    esac
}

if [ -f .env.production ]; then
    echo -e "${GREEN}✅ 检测到已有 .env.production，保留现有配置（本次为更新部署）${NC}"
else
    echo "🔧 首次安装，正在生成 .env.production（随机密码/密钥自动生成）..."

    # 从 /dev/tty 读取输入，兼容 curl | sudo bash 的一键安装方式
    ask() {
        local prompt="$1" var="$2" answer=""
        if ! { exec 3<>/dev/tty; } 2>/dev/null; then
            echo -e "${RED}❌ 无法读取输入（非交互环境），请改用环境变量安装：${NC}"
            echo "   curl -fsSL <install-docker.sh 地址> | sudo DOMAIN=love.example.com ACME_EMAIL=me@example.com bash"
            exit 1
        fi
        while [ -z "$answer" ]; do
            printf '%s: ' "$prompt" >&3
            if ! read -r answer <&3; then
                exec 3>&-
                echo -e "${RED}❌ 无法读取输入（非交互环境），请改用环境变量安装：${NC}"
                echo "   curl -fsSL <install-docker.sh 地址> | sudo DOMAIN=love.example.com ACME_EMAIL=me@example.com bash"
                exit 1
            fi
            answer="${answer//[[:space:]]/}"
            if [ -z "$answer" ]; then
                printf '%s\n' "   ⚠️  该值不能为空，请重新输入" >&3
            fi
        done
        exec 3>&-
        printf -v "$var" '%s' "$answer"
    }

    # 环境变量优先（支持非交互一键安装）
    DOMAIN="${DOMAIN:-}"
    ACME_EMAIL="${ACME_EMAIL:-}"
    DOMAIN="$(normalize_domain "$DOMAIN")"
    if [ -n "$DOMAIN" ] && ! valid_domain "$DOMAIN"; then
        echo "   ⚠️  环境变量 DOMAIN 格式无效（需形如 love.example.com，不带 https:// 或路径）：$DOMAIN"
        DOMAIN=""
    fi
    while [ -z "$DOMAIN" ]; do
        ask "请输入你的域名（例如 love.example.com）" DOMAIN
        DOMAIN="$(normalize_domain "$DOMAIN")"
        if ! valid_domain "$DOMAIN"; then
            echo "   ⚠️  域名格式无效，请输入形如 love.example.com 的域名"
            DOMAIN=""
        fi
    done

    ACME_EMAIL="${ACME_EMAIL//[[:space:]]/}"
    if [ -n "$ACME_EMAIL" ] && { ! valid_email "$ACME_EMAIL" || is_placeholder_email "$ACME_EMAIL"; }; then
        echo "   ⚠️  环境变量 ACME_EMAIL 无效（请填真实邮箱）：$ACME_EMAIL"
        ACME_EMAIL=""
    fi
    while [ -z "$ACME_EMAIL" ]; do
        ask "请输入用于 Let's Encrypt 证书的邮箱" ACME_EMAIL
        if ! valid_email "$ACME_EMAIL" || is_placeholder_email "$ACME_EMAIL"; then
            echo "   ⚠️  邮箱格式无效（且不能使用 example.com 占位邮箱），请重新输入"
            ACME_EMAIL=""
        fi
    done

    cp .env.production.example .env.production

    rand_hex() { openssl rand -hex "$1"; }
    rand_b64() { openssl rand -base64 "$1" | tr -d '\n'; }

    # 幂等地写入 key=value（替换模板占位行或追加），避免生成值中的特殊字符触发 sed 转义问题
    set_env() {
        local key="$1" value="$2"
        if grep -qE "^${key}=" .env.production; then
            awk -F= -v k="$key" -v v="$value" 'BEGIN{OFS="="} $1==k {$0=k OFS v} {print}' .env.production > .env.production.tmp && mv .env.production.tmp .env.production
        else
            printf '%s=%s\n' "$key" "$value" >> .env.production
        fi
    }

    set_env POSTGRES_PASSWORD      "$(rand_hex 24)"
    set_env REDIS_PASSWORD         "$(rand_hex 24)"
    set_env JWT_SECRET_KEY         "$(rand_b64 64)"
    set_env COOKIE_VAULT_KEY       "$(rand_b64 64)"
    set_env BOOTSTRAP_SETUP_TOKEN  "$(rand_hex 32)"
    set_env DOMAIN                 "$DOMAIN"
    set_env CORS_ORIGINS           "https://$DOMAIN"
    set_env ACME_EMAIL             "$ACME_EMAIL"

    echo -e "${GREEN}✅ .env.production 已生成（随机密码/密钥已写入）${NC}"
fi

# ---- 6. 部署（拉取 ghcr.io 预构建镜像；首次自动申请 SSL 证书）----
echo -e "${GREEN}🚀 开始部署（拉取预构建镜像，请确保域名已解析到本机且 80/443 可达）...${NC}"
bash ./deploy.sh

# ---- 7. 完成 ----
DOMAIN_VALUE="$(grep -E '^DOMAIN=' .env.production | head -n1 | cut -d= -f2- || true)"
BOOTSTRAP_TOKEN="$(grep -E '^BOOTSTRAP_SETUP_TOKEN=' .env.production 2>/dev/null | head -n1 | cut -d= -f2- | tr -d '\r' || true)"
echo ""
echo -e "${GREEN}🎉 部署完成！${NC}"
echo "   访问地址：https://${DOMAIN_VALUE}"
echo "   更新版本：./deploy.sh --update"
echo "   证书管理：已自动申请并配置每周自动续期（日志：nginx/ssl/ssl-renew.log）"
if [ -n "$BOOTSTRAP_TOKEN" ]; then
    echo ""
    echo -e "${YELLOW}🔑 初始化令牌（BOOTSTRAP_SETUP_TOKEN，仅本次显示，请立即记录并妥善保存）：${NC}"
    echo -e "${YELLOW}   ${BOOTSTRAP_TOKEN}${NC}"
    echo "   首次访问 https://${DOMAIN_VALUE} 时输入此令牌完成初始化（忘记密码时也可用于重置）"
    echo "   如需再次查看，可在服务器上执行：grep '^BOOTSTRAP_SETUP_TOKEN=' .env.production"
fi
echo ""
echo "📁 数据保存位置（升级/重装均保留，请定期异地备份 server/backups/）："
echo "   server/uploads/    上传的媒体文件"
echo "   server/backups/    应用自动备份 zip"
echo "   postgres_data 卷   PostgreSQL 数据"
echo "   redis_data 卷      Redis 数据（AOF 持久化）"
