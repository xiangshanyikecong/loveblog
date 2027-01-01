#!/bin/bash

# ============================================
# Love Journal 生产环境部署脚本
# ============================================

# 兼容 `sh deploy.sh` 调用：自动切换到 bash 重新执行（本脚本使用 bash 特性）
if [ -z "${BASH_VERSION:-}" ]; then
    exec bash "$0" "$@"
fi

set -euo pipefail  # 遇错即退；未定义变量视为错误；管道任一环失败即整体失败（防 pg_dump 失败被 gzip 掩盖成"备份成功"）

# 无论从哪里调用，都以脚本所在目录作为 Compose 项目根目录。
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SELF_SCRIPT="${SCRIPT_DIR}/$(basename -- "${BASH_SOURCE[0]}")"
if [ -n "${LOVE_REPO_DIR:-}" ]; then
    # 自更新场景下本脚本正从临时副本执行，仓库目录由父进程传进来
    SCRIPT_DIR="$LOVE_REPO_DIR"
fi
cd -- "$SCRIPT_DIR"

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# 默认 Git 仓库地址（可用环境变量覆盖为镜像 / fork）
GIT_REPO_URL="${GIT_REPO_URL:-https://github.com/xiangshanyikecong/loveblog.git}"
CERTBOT_IMAGE="${CERTBOT_IMAGE:-certbot/certbot}"

# 解析命令行参数
AUTO_UPDATE=false
RENEW_SSL_ONLY=false
BUILD_ON_SERVER=false
NO_PULL=false
# --tag 指定要升级到的版本（如 1.0.5 或 v1.0.5）。不设时 --update 仍跟主干分支。
# 有了它，源码与镜像才能一起钉在同一版本上——后台"一键升级"就是走这条路径
# （见 docs/design/UPDATE_CHECK_AND_APPLY_DESIGN.md §8）。
UPDATE_TAG=""
UPDATE_TAG_GIVEN=false
ARGS=("$@")
index=0
while [ $index -lt ${#ARGS[@]} ]; do
    arg="${ARGS[$index]}"
    index=$((index + 1))
    case "$arg" in
        --update|-u)
            AUTO_UPDATE=true
            ;;
        --build|-b)
            BUILD_ON_SERVER=true
            ;;
        --no-pull)
            NO_PULL=true
            ;;
        --renew-ssl)
            RENEW_SSL_ONLY=true
            ;;
        --tag)
            if [ $index -ge ${#ARGS[@]} ]; then
                echo -e "${RED}❌ 错误：--tag 需要一个版本号参数${NC}"
                exit 1
            fi
            UPDATE_TAG="${ARGS[$index]}"
            UPDATE_TAG_GIVEN=true
            index=$((index + 1))
            ;;
        --tag=*)
            UPDATE_TAG="${arg#--tag=}"
            UPDATE_TAG_GIVEN=true
            ;;
        --help|-h)
            echo "用法: ./deploy.sh [选项]"
            echo ""
            echo "选项："
            echo "  --update, -u     更新到 GitHub 最新版本后再部署（无需 Git，自动下载源码包）"
            echo "  --tag <版本>     与 --update 搭配：只同步/拉取该版本（如 1.0.5），"
            echo "                   并把 IMAGE_TAG 固定为该版本，避免源码与镜像版本错配"
            echo "  --build, -b      在本服务器上构建应用镜像（默认拉取 GHCR 预构建镜像，更快更稳）"
            echo "  --no-pull        不拉取也不构建镜像，用本地已有镜像重建容器（只应用环境变量等配置变更）"
            echo "  --renew-ssl      仅检查并续期 SSL 证书（供 cron 定时任务调用）"
            echo "  --help, -h       显示帮助信息"
            exit 0
            ;;
        *)
            echo -e "${RED}❌ 未知参数: $arg${NC}"
            echo "用法: ./deploy.sh [--update|-u] [--tag <版本>] [--build|-b] [--no-pull]"
            exit 1
            ;;
    esac
done

# 版本号会同时用作 git tag、GHCR 镜像标签和写回 .env.production 的值，因此只允许
# 在 git ref、docker tag 与 KEY=VALUE 三种语境下都无歧义的字符（拒绝空格、斜杠、
# 分号、反引号、$、.. 等；也拒绝 semver 的 +build 元数据——它在 docker tag 里根本
# 不合法，等到拉镜像那步才失败就晚了）。校验放在最前面，任何后续步骤都不用再担心
# 它的形状。
if [ "$UPDATE_TAG_GIVEN" = true ] && [ -z "${UPDATE_TAG// /}" ]; then
    echo -e "${RED}❌ 错误：--tag 后面是空值${NC}"
    echo "   要跟随主干分支就别用 --tag（直接 ./deploy.sh --update）；要定版就写清楚版本号"
    exit 1
fi
if [ -n "$UPDATE_TAG" ]; then
    UPDATE_TAG="${UPDATE_TAG#v}"
    if printf '%s' "$UPDATE_TAG" | grep -Eq '^[0-9][0-9A-Za-z.-]{0,39}$'; then
        :
    else
        echo -e "${RED}❌ 错误：--tag 版本号不合法：$UPDATE_TAG${NC}"
        echo "   只接受以数字开头、由数字/字母/.- 组成且不超过 40 位的版本号（前缀 v 可省略）"
        exit 1
    fi
    AUTO_UPDATE=true
fi

# 自更新会把 deploy.sh 自己覆盖掉：bash 是"边读边执行"的，脚本正文被换掉之后继续
# 按旧偏移读下去，行为不可预期（rsync 是改名替换、旧 inode 还在，反而安全；
# 无 rsync 时走 `cp -a` 会原地截断重写同一个 inode，就会踩到）。后台一键升级是
# 无人值守跑这条路径的，所以先把当前脚本复制成临时副本、由副本继续执行——磁盘上
# 的 deploy.sh 之后怎么被覆盖都无所谓。
if [ "$AUTO_UPDATE" = true ] && [ -z "${LOVE_DEPLOY_REEXEC:-}" ]; then
    STAGED_SCRIPT="$(mktemp "${TMPDIR:-/tmp}/love-deploy.XXXXXX" 2>/dev/null || true)"
    if [ -n "$STAGED_SCRIPT" ] && cp -f -- "$SELF_SCRIPT" "$STAGED_SCRIPT" 2>/dev/null; then
        LOVE_DEPLOY_REEXEC=1
        LOVE_REPO_DIR="$SCRIPT_DIR"
        export LOVE_DEPLOY_REEXEC LOVE_REPO_DIR
        exec bash "$STAGED_SCRIPT" "$@"
    fi
    if [ -n "$STAGED_SCRIPT" ]; then
        rm -f -- "$STAGED_SCRIPT"
    fi
    echo -e "${YELLOW}⚠️  警告：无法复制部署脚本，自更新将就地执行原文件${NC}"
fi

if [ "${LOVE_DEPLOY_REEXEC:-}" = 1 ]; then
    # 我们现在正跑在那份临时副本里。就地 unlink 是安全的：bash 通过已经打开的文件
    # 描述符继续读取，删除目录项不会让它失效（与"原地改写内容"是两回事）。
    # 放在父进程这边删不掉（exec 之后没有回程），只能由副本自己收尾，否则每次自更新
    # 都会在 /tmp 里留一份含仓库路径的脚本副本。
    rm -f -- "${BASH_SOURCE[0]}" 2>/dev/null || true
fi

echo "🚀 开始部署 Love Journal..."

# 如果指定了 --update，更新代码到最新版本
if [ "$AUTO_UPDATE" = true ]; then
    echo "📥 更新代码到最新版本..."

    if [ -d ".git" ] && command -v git &> /dev/null; then
        # 方式一：Git（适合从仓库克隆的贡献者/用户）
        if [ -n "$UPDATE_TAG" ]; then
            # 定版升级：切到该版本的 tag（detached HEAD）。仓库里本地改动仅限
            # 被 gitignore 的用户数据，切换不会覆盖它们。
            # 必须写全 refs/tags/ 并显式 --detach：本地恰好存在同名分支（比如有人
            # 建了个叫 v1.0.5 的分支）时，`git checkout v1.0.5` 会检出**分支**而不是
            # 标签——命令照样成功，源码却是分支内容，而脚本随后仍把 IMAGE_TAG 定成
            # 1.0.5，等于源码与镜像对不上。
            git fetch --tags --force
            if ! git checkout --detach "refs/tags/v$UPDATE_TAG"; then
                echo -e "${RED}❌ 错误：找不到标签 v$UPDATE_TAG，无法定版更新${NC}"
                echo "   可用 ./deploy.sh --update 不带 --tag 更新到主干最新版本"
                exit 1
            fi
            echo -e "${GREEN}✅ 代码已定版到 v$UPDATE_TAG${NC}"
        else
            # 不带 --tag 的更新必须在分支上进行：一次 --tag 定版会把仓库留在 detached
            # HEAD，此时 `git pull --ff-only` 没有上游可快进、必然失败，而报错信息
            # ("There is no tracking information...") 完全指不到真正的原因。
            if ! git symbolic-ref -q HEAD; then
                echo "   检测到 detached HEAD（此前 --tag 定版留下的），先切回分支再更新"
                RECOVER_BRANCH=""
                for candidate in ${BRANCH:-main master}; do
                    if git show-ref --verify --quiet "refs/heads/${candidate}"; then
                        RECOVER_BRANCH="$candidate"
                        break
                    fi
                done
                if [ -z "$RECOVER_BRANCH" ]; then
                    echo -e "${RED}❌ 错误：仓库处于 detached HEAD，且本地没有 main/master 分支可回退${NC}"
                    echo "   请手动 git checkout <分支> 后重试，或继续定版：./deploy.sh --update --tag <版本>"
                    exit 1
                fi
                if ! git checkout "$RECOVER_BRANCH"; then
                    echo -e "${RED}❌ 错误：切回分支 ${RECOVER_BRANCH} 失败（可能存在本地修改）${NC}"
                    exit 1
                fi
            fi
            if ! git pull --ff-only; then
                echo -e "${RED}❌ 错误：Git 更新失败（可能存在本地修改或分支分叉），请处理后再试${NC}"
                exit 1
            fi
            echo -e "${GREEN}✅ 代码已通过 Git 更新到最新版本${NC}"
        fi
    else
        # 方式二：下载源码包（适合未安装 Git 或直接下载发行版的普通用户）
        # GitHub tarball 仅包含源码，不含任何用户数据（.env.production、上传文件、
        # 备份、SSL 证书等均被 gitignore），因此可安全覆盖到当前目录。
        if ! command -v curl &> /dev/null && ! command -v wget &> /dev/null; then
            echo -e "${RED}❌ 错误：未安装 Git，且未找到 curl 或 wget，无法下载更新${NC}"
            echo "  需要下载工具才能获取最新版本，请安装 curl（或 wget）："
            if command -v apt-get &> /dev/null; then
                echo "    Debian/Ubuntu:  sudo apt-get update && sudo apt-get install -y curl"
            elif command -v dnf &> /dev/null; then
                echo "    Fedora/RHEL:    sudo dnf install -y curl"
            elif command -v yum &> /dev/null; then
                echo "    CentOS/RHEL:    sudo yum install -y curl"
            elif command -v apk &> /dev/null; then
                echo "    Alpine:         sudo apk add --no-cache curl"
            elif command -v zypper &> /dev/null; then
                echo "    openSUSE:       sudo zypper install -y curl"
            else
                echo "    请使用系统包管理器安装 curl 或 wget"
            fi
            echo "  安装完成后重新运行：./deploy.sh --update"
            echo "  或改用 Git 克隆：git clone ${GIT_REPO_URL}"
            exit 1
        fi
        if ! command -v tar &> /dev/null; then
            echo -e "${RED}❌ 错误：未安装 tar，无法解压源码包${NC}"
            if command -v apt-get &> /dev/null; then
                echo "    Debian/Ubuntu:  sudo apt-get install -y tar"
            elif command -v dnf &> /dev/null; then
                echo "    Fedora/RHEL:    sudo dnf install -y tar"
            elif command -v yum &> /dev/null; then
                echo "    CentOS/RHEL:    sudo yum install -y tar"
            elif command -v apk &> /dev/null; then
                echo "    Alpine:         sudo apk add --no-cache tar"
            elif command -v zypper &> /dev/null; then
                echo "    openSUSE:       sudo zypper install -y tar"
            else
                echo "    请使用系统包管理器安装 tar"
            fi
            exit 1
        fi

        TMP_DIR="$(mktemp -d)"
        trap 'rm -rf "$TMP_DIR"' EXIT

        # 下载源码包：指定 --tag 时只取该 tag 的源码（避免源码跑到镜像版本之前）；
        # 否则按分支取：默认依次尝试 main / master，可用 BRANCH 指定分支
        SOURCES=()
        if [ -n "$UPDATE_TAG" ]; then
            SOURCES=("tag v$UPDATE_TAG|${GIT_REPO_URL%.git}/archive/refs/tags/v${UPDATE_TAG}.tar.gz")
        else
            for branch in ${BRANCH:-main master}; do
                SOURCES+=("branch ${branch}|${GIT_REPO_URL%.git}/archive/refs/heads/${branch}.tar.gz")
            done
        fi
        download_ok=false
        for entry in "${SOURCES[@]}"; do
            SOURCE_LABEL="${entry%%|*}"
            TARBALL_URL="${entry#*|}"
            echo "   正在从 GitHub 下载源码包（${SOURCE_LABEL}）..."
            if command -v curl &> /dev/null; then
                if curl -fsSL --connect-timeout 15 --retry 3 --retry-delay 2 "$TARBALL_URL" -o "$TMP_DIR/loveblog.tar.gz" 2>/dev/null; then
                    download_ok=true
                    break
                fi
            else
                if wget -q -T 20 -t 2 "$TARBALL_URL" -O "$TMP_DIR/loveblog.tar.gz" 2>/dev/null; then
                    download_ok=true
                    break
                fi
            fi
        done

        if [ "$download_ok" != "true" ] || [ ! -s "$TMP_DIR/loveblog.tar.gz" ]; then
            if [ -n "$UPDATE_TAG" ]; then
                echo -e "${RED}❌ 错误：下载 v$UPDATE_TAG 源码包失败（该版本可能不存在，或网络不通）${NC}"
            else
                echo -e "${RED}❌ 错误：下载源码包失败，请检查网络连接（或设置 GIT_REPO_URL / BRANCH 使用镜像、fork）${NC}"
            fi
            exit 1
        fi

        tar -xzf "$TMP_DIR/loveblog.tar.gz" -C "$TMP_DIR"
        # 不依赖仓库名（fork 的源码包解压目录名可能与 loveblog-* 不同）
        SRC_DIR="$(find "$TMP_DIR" -mindepth 1 -maxdepth 1 -type d | head -n1)"
        if [ -z "$SRC_DIR" ] || [ ! -f "$SRC_DIR/deploy.sh" ]; then
            echo -e "${RED}❌ 错误：解压源码包失败或内容异常${NC}"
            exit 1
        fi

        # 同步源码到当前目录。rsync --delete 会清理新版本中已删除的旧文件，
        # 同时通过 --exclude 保留所有用户数据；无 rsync 时回退到 cp（仅覆盖，
        # 不清理旧文件，对 Docker 构建无影响）。
        if command -v rsync &> /dev/null; then
            rsync -a --delete \
                --exclude '.git' \
                --exclude '.env.production' \
                --exclude 'nginx/ssl' \
                --exclude 'nginx/certbot' \
                --exclude 'nginx/ssl-challenge' \
                --exclude 'server/uploads' \
                --exclude 'server/backups' \
                --exclude 'backups' \
                "$SRC_DIR/" "$SCRIPT_DIR/"
        else
            cp -a "$SRC_DIR"/. "$SCRIPT_DIR"/
        fi

        echo -e "${GREEN}✅ 代码已通过源码包更新到最新版本${NC}"
    fi
fi

# 检查必需文件
echo "📋 检查配置文件..."
if [ ! -f ".env.production" ]; then
    echo -e "${RED}❌ 错误：.env.production 文件不存在${NC}"
    echo "请复制 .env.production.example 并填写配置"
    exit 1
fi

# 检查 Docker 和 Docker Compose
echo "🔍 检查 Docker 环境..."
if ! command -v docker &> /dev/null; then
    echo -e "${RED}❌ 错误：未安装 Docker${NC}"
    exit 1
fi

# 验证当前用户是否有 Docker 权限（避免 usermod 后未重新登录导致后续全部失败）
if ! docker info &> /dev/null; then
    echo -e "${RED}❌ 错误：无法连接 Docker 守护进程${NC}"
    echo "  可能原因："
    echo "    1. Docker 服务未启动：sudo systemctl start docker（或 sudo service docker start）"
    echo "    2. 当前用户不在 docker 组：sudo usermod -aG docker \$USER 后重新登录"
    exit 1
fi

if ! command -v docker-compose &> /dev/null && ! docker compose version &> /dev/null; then
    echo -e "${RED}❌ 错误：未安装 Docker Compose${NC}"
    echo "  请安装 docker compose 插件（docker-compose-plugin / docker-compose-v2）或独立的 docker-compose"
    exit 1
fi

# 选择可用的 compose 命令：优先新版插件 `docker compose`，回退独立的 `docker-compose`
if docker compose version &> /dev/null; then
    COMPOSE="docker compose --env-file .env.production"
else
    COMPOSE="docker-compose --env-file .env.production"
fi

# 生产 Compose 文件列表：默认仅主文件；若下方"seccomp 兼容性探测"发现宿主机
# 内核无法以默认 seccomp 运行新版 nginx 镜像，则自动追加 legacy 覆写文件。
# 后续所有 compose 操作都必须经由该变量，否则 cron 续期等路径会漏掉覆写。
PROD_COMPOSE_FILES="-f docker-compose.prod.yml"

# 服务器本地构建时把源码 VERSION 作为镜像里的 APP_VERSION（compose 的构建参数）。
# 不能拿 IMAGE_TAG 顶替：它的默认值是 latest，描述的是镜像标签而不是程序版本，
# 自构建的实例因此只会报告 unknown，后台的"当前版本"与升级提示都失去依据。
# GHCR 预构建镜像由 docker-publish.yml 用 git tag 注入，不走这条路。
if [ -f "VERSION" ]; then
    APP_VERSION_BUILD="$(head -n 1 "VERSION" | tr -d ' \t\r\n')"
    export APP_VERSION_BUILD
fi

# 加载环境变量。逐行读取可保留密码中的空格/特殊字符，也不会把值当 shell
# 命令执行（旧的 export $(... | xargs) 两者都做不到）。
# 兼容 Windows 编辑器保存的 CRLF 与 UTF-8 BOM。
echo "📦 加载环境变量..."
while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    line="${line#$'\xef\xbb\xbf'}"
    [[ -z "${line//[[:space:]]/}" || "$line" =~ ^[[:space:]]*# ]] && continue
    if [[ "$line" != *=* ]]; then
        echo -e "${RED}❌ 错误：.env.production 中包含无效行（缺少 =）：$line${NC}"
        exit 1
    fi
    key="${line%%=*}"
    value="${line#*=}"
    key="${key#"${key%%[![:space:]]*}"}"
    key="${key%"${key##*[![:space:]]}"}"
    # 不对 value 裁剪首尾空白：旧解析器原样保留（部署指南已说明），
    # 已有站点的密码可能含前导/尾随空格，裁剪会改变同一配置解析出的凭据。
    if [[ ! "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
        echo -e "${RED}❌ 错误：.env.production 中包含无效变量名：$key${NC}"
        exit 1
    fi
    if [[ "$value" == \"*\" && "$value" == *\" ]] || [[ "$value" == \'*\' && "$value" == *\' ]]; then
        value="${value:1:${#value}-2}"
    fi
    export "$key=$value"
done < .env.production

# 定版升级：把 IMAGE_TAG 钉成目标版本，让上面同步的源码与要拉的镜像是同一个版本。
# 必须写回 .env.production：compose 的变量插值读的是这个文件，只 export 到当前
# shell 在不同 compose 版本下不保证覆盖它。除这一行外文件内容逐行原样保留（口令等
# 值一字不改），写前先备份以便回滚。
if [ -n "$UPDATE_TAG" ]; then
    IMAGE_TAG="$UPDATE_TAG"
    export IMAGE_TAG
    ENV_BACKUP=".env.production.bak.$(date +%Y%m%d-%H%M%S)"
    if cp -p .env.production "$ENV_BACKUP"; then
        echo "   已备份 .env.production 到 $ENV_BACKUP"
    else
        echo -e "${RED}❌ 错误：无法备份 .env.production，中止定版部署${NC}"
        exit 1
    fi
    # 临时文件必须 0600 且与目标同目录（同文件系统才能原子 mv）：这个文件里是数据库
    # 口令与 JWT 密钥，用默认 umask 重定向出来的 0644 中间态，对同机任何进程都是
    # 明文可读的凭据。
    if ! ENV_TMP="$(umask 077; mktemp ".env.production.tmp.XXXXXX" 2>/dev/null)"; then
        echo -e "${RED}❌ 错误：无法创建临时文件，中止定版部署（未改动 .env.production）${NC}"
        exit 1
    fi
    ENV_OWNER="$(stat -c '%u:%g' .env.production 2>/dev/null || true)"
    if awk -v tag="$UPDATE_TAG" '
        BEGIN { found = 0 }
        /^[[:space:]]*IMAGE_TAG[[:space:]]*=/ {
            if (!found) { print "IMAGE_TAG=" tag; found = 1 }
            next
        }
        { print }
        END { if (!found) print "IMAGE_TAG=" tag }
    ' .env.production > "$ENV_TMP"; then
        mv -f "$ENV_TMP" .env.production
        # mv 换的是 inode，属主会变成执行者（定版常由 root 跑）。把原属主还回去，
        # 否则以普通用户部署的人下次就写不动自己的配置文件了。
        if [ -n "$ENV_OWNER" ]; then
            chown "$ENV_OWNER" .env.production 2>/dev/null || true
        fi
        chmod 600 .env.production 2>/dev/null || true
        echo "   已将 IMAGE_TAG 固定为 $UPDATE_TAG"
    else
        rm -f -- "$ENV_TMP"
        echo -e "${RED}❌ 错误：写入 .env.production 失败，已从 $ENV_BACKUP 恢复${NC}"
        cp -p "$ENV_BACKUP" .env.production
        exit 1
    fi
fi

# 检查必需的环境变量
REQUIRED_VARS=("POSTGRES_PASSWORD" "REDIS_PASSWORD" "JWT_SECRET_KEY" "COOKIE_VAULT_KEY" "CORS_ORIGINS" "BOOTSTRAP_SETUP_TOKEN" "DOMAIN" "COOKIE_SECURE")
for var in "${REQUIRED_VARS[@]}"; do
    value="${!var:-}"
    if [ -z "$value" ]; then
        echo -e "${RED}❌ 错误：环境变量 $var 未设置${NC}"
        exit 1
    fi
    if [[ "$value" == *"请设置"* || "$value" == *"请生成"* || "$value" == *"yourdomain.com"* ]]; then
        echo -e "${RED}❌ 错误：环境变量 $var 仍是模板占位值${NC}"
        exit 1
    fi
done

if [ "${#POSTGRES_PASSWORD}" -lt 16 ] || [ "${#REDIS_PASSWORD}" -lt 16 ] || [ "${#JWT_SECRET_KEY}" -lt 64 ] || [ "${#COOKIE_VAULT_KEY}" -lt 64 ]; then
    echo -e "${RED}❌ 错误：数据库/Redis 密码至少 16 位，JWT 与 Cookie Vault 密钥至少 64 位${NC}"
    exit 1
fi
if [ "$JWT_SECRET_KEY" = "$COOKIE_VAULT_KEY" ]; then
    echo -e "${RED}❌ 错误：COOKIE_VAULT_KEY 必须与 JWT_SECRET_KEY 不同${NC}"
    exit 1
fi

# 规范化 DOMAIN：容忍误填的 https:// 前缀、路径、末尾斜杠与大小写
_orig_domain="$DOMAIN"
_domain="${DOMAIN//[[:space:]]/}"
_domain="${_domain#http://}"
_domain="${_domain#https://}"
_domain="${_domain%%/*}"
_domain="${_domain%.}"
_domain="$(printf '%s' "$_domain" | tr '[:upper:]' '[:lower:]')"
if [ -z "$_domain" ]; then
    echo -e "${RED}❌ 错误：DOMAIN 规范化后为空${NC}"
    exit 1
fi
if [ "$_domain" != "$_orig_domain" ]; then
    echo -e "${YELLOW}ℹ️  已将 DOMAIN 规范化：$_orig_domain -> $_domain${NC}"
    DOMAIN="$_domain"
    export DOMAIN
fi

COOKIE_SECURE_LOWER="$(printf '%s' "$COOKIE_SECURE" | tr '[:upper:]' '[:lower:]')"
if [ "$COOKIE_SECURE_LOWER" != "true" ]; then
    echo -e "${RED}❌ 错误：生产 nginx 强制 HTTPS，COOKIE_SECURE 必须为 true${NC}"
    exit 1
fi
COOKIE_SECURE="$COOKIE_SECURE_LOWER"
export COOKIE_SECURE
# ---------- SSL 自动申请与续期 ----------
# 证书由 certbot 容器签发，数据保存在 nginx/certbot/，签发的 fullchain.pem /
# privkey.pem 安装到 nginx/ssl/（nginx 固定读取路径）。证书缺失时自动申请，
# 临近过期时自动续期，全程无需手工准备证书。

# 运行 certbot。容器内以 root 复制证书到 nginx/ssl，避免宿主机非 root 用户
# 读不了 /etc/letsencrypt 下 root 私有的证书文件。
# 用法：run_certbot <standalone|webroot> <certbot 参数...>
run_certbot() {
    local mode="$1"; shift
    local extra=""
    if [ "$mode" = "standalone" ]; then
        extra="-p 80:80"   # standalone 需要占用宿主机 80 端口
    fi
    docker rm -f "love-certbot-${mode}" >/dev/null 2>&1 || true
    docker run --rm --name "love-certbot-${mode}" \
        --entrypoint sh \
        -e "ACME_EMAIL=$ACME_EMAIL" \
        -e "ACME_DOMAIN=$DOMAIN" \
        -e "ACME_SERVER=${ACME_SERVER:-https://acme-v02.api.letsencrypt.org/directory}" \
        -v "$SCRIPT_DIR/nginx/certbot/etc:/etc/letsencrypt" \
        -v "$SCRIPT_DIR/nginx/ssl-challenge:/var/www/certbot" \
        -v "$SCRIPT_DIR/nginx/ssl:/ssl" \
        $extra \
        "$CERTBOT_IMAGE" -c '
            certbot "$@" --non-interactive --cert-name love-journal --server "$ACME_SERVER" \
            && cp /etc/letsencrypt/live/love-journal/fullchain.pem /ssl/fullchain.pem \
            && cp /etc/letsencrypt/live/love-journal/privkey.pem /ssl/privkey.pem \
            && chmod 644 /ssl/fullchain.pem \
            && chmod 600 /ssl/privkey.pem
        ' sh "$@"
}

# 全新申请证书（standalone，需 80 端口空闲 —— 首次部署时服务尚未启动，端口为空闲）
issue_ssl() {
    if [ -z "${ACME_EMAIL:-}" ] || [ "$ACME_EMAIL" = "you@example.com" ]; then
        echo -e "${RED}❌ 错误：缺少 TLS 证书且未配置有效的 ACME_EMAIL，无法自动申请 SSL${NC}"
        echo "  请在 .env.production 中把 ACME_EMAIL 设置为你的真实邮箱（用于 Let's Encrypt 通知）"
        exit 1
    fi
    echo -e "${GREEN}🌐 自动申请 SSL 证书（$DOMAIN）...${NC}"
    echo -e "${YELLOW}  要求：域名已解析到本机公网 IP，且 80 端口可达（防火墙/安全组需放行）${NC}"
    if ! run_certbot standalone certonly --standalone --agree-tos --email "$ACME_EMAIL" --domain "$DOMAIN"; then
        echo -e "${RED}❌ 错误：SSL 证书自动申请失败${NC}"
        echo "  常见原因："
        echo "    1. 域名 $DOMAIN 未解析到本机 IP 或 DNS 尚未生效"
        echo "    2. 防火墙/安全组未放行 80 端口"
        echo "    3. 80 端口已被其他程序占用"
        echo "    4. 无法从 Docker Hub 拉取 certbot 镜像（可配置镜像加速，或设置 CERTBOT_IMAGE 指向可用镜像）"
        echo "  可先切换到 Let's Encrypt 测试环境试跑（在 .env.production 中）："
        echo "    ACME_SERVER=https://acme-staging-v02.api.letsencrypt.org/directory"
        exit 1
    fi
    echo -e "${GREEN}✅ SSL 证书申请成功，已安装到 nginx/ssl/${NC}"
}

# 续期证书：优先 webroot 经 nginx 零停机续期；失败时回退 standalone（临时停止 nginx）
renew_ssl() {
    echo -e "${YELLOW}⚠️  TLS 证书将在 30 天内过期，开始自动续期...${NC}"
    local nginx_running=false
    if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx 'love-nginx-prod'; then
        nginx_running=true
    fi

    local ok=false
    # 1) webroot 零停机续期（仅 nginx 在运行且已暴露 ACME 挑战路径时）
    if [ "$nginx_running" = true ] && run_certbot webroot renew --webroot -w /var/www/certbot --quiet; then
        ok=true
    fi

    # 2) standalone 续期（需要 80 端口空闲；nginx 在运行则临时停止，稍后由流程恢复）
    if [ "$ok" != true ]; then
        if [ "$nginx_running" = true ]; then
            echo "   停止 nginx 以释放 80 端口..."
            $COMPOSE $PROD_COMPOSE_FILES stop nginx
        fi
        if run_certbot standalone renew --standalone --quiet; then
            ok=true
        fi
    fi

    # 3) 极少数情况（证书由外部工具签发、无 certbot 续期配置）→ 全新签发
    if [ "$ok" != true ]; then
        echo -e "${YELLOW}   常规续期未生效，尝试重新签发证书...${NC}"
        if run_certbot standalone certonly --standalone --force-renewal --agree-tos --email "${ACME_EMAIL:-}" --domain "$DOMAIN"; then
            ok=true
        fi
    fi

    if [ "$ok" != true ]; then
        echo -e "${RED}❌ 错误：SSL 证书自动续期失败，请检查网络与 80 端口后重试${NC}"
        echo "   若因无法访问 Docker Hub 拉取 certbot 镜像，可配置镜像加速或设置 CERTBOT_IMAGE"
        # standalone 路径为释放 80 端口停过 nginx，续期与重新签发都失败时
        # 必须把服务拉起来，否则脚本退出后站点一直离线（旧证书其实还能用，
        # 续期失败不该让整站不可用）。
        if [ "$nginx_running" = true ]; then
            echo -e "${YELLOW}   恢复 nginx（沿用仍然有效的旧证书）...${NC}"
            # 用 start 而不是 up -d：up -d 会连带 reconcile depends_on 里的
            # backend，可能在新配置下重建它——而此刻还没做部署前备份。start
            # 只把刚才被 stop 的容器重新启动，不改变任何配置。
            $COMPOSE -f docker-compose.prod.yml start nginx || true
        fi
        return 1
    fi

    # 重载 nginx 使新证书生效（standalone 路径下 nginx 已被停止，由后续流程恢复）
    if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx 'love-nginx-prod'; then
        docker exec love-nginx-prod nginx -s reload 2>/dev/null || true
    fi
    echo -e "${GREEN}✅ SSL 证书续期完成${NC}"
}

# 证书就绪检查：缺失则申请，临近过期则续期，否则跳过
ensure_ssl() {
    mkdir -p nginx/ssl nginx/ssl-challenge nginx/certbot/etc
    local cert="nginx/ssl/fullchain.pem"
    local key="nginx/ssl/privkey.pem"

    # 修正历史遗留的过宽私钥权限（TLS 私钥必须仅属主可读）。
    if [ -f "$key" ]; then
        chmod 600 "$key" 2>/dev/null || true
    fi
    if [ -f "$cert" ]; then
        chmod 644 "$cert" 2>/dev/null || true
    fi

    if [ -s "$cert" ] && [ -s "$key" ]; then
        if command -v openssl &> /dev/null; then
            if openssl x509 -in "$cert" -noout -checkend 2592000 >/dev/null 2>&1; then
                echo -e "${GREEN}✅ TLS 证书有效（30 天内不过期），无需处理${NC}"
                return 0
            fi
        else
            echo -e "${YELLOW}⚠️  未找到 openssl，无法检查证书有效期；将执行续期检查（未到期会自动跳过）${NC}"
        fi
        renew_ssl
        return $?
    fi
    issue_ssl
}

# 自动申请/续期 TLS 证书（首次部署无需再手动准备证书）
ensure_ssl || exit 1

# 纯续期模式（供 cron 定时任务调用）：续期完成后直接结束，不执行完整部署
if [ "$RENEW_SSL_ONLY" = true ]; then
    # standalone 续期可能临时停止过 nginx，确保其恢复运行
    if ! docker ps --format '{{.Names}}' 2>/dev/null | grep -qx 'love-nginx-prod'; then
        echo "🚀 恢复 nginx 服务..."
        $COMPOSE $PROD_COMPOSE_FILES up -d nginx
    fi
    echo -e "${GREEN}✅ SSL 续期检查完成${NC}"
    exit 0
fi

# 在停止任何现有服务前完成 Compose 配置校验，避免配置错误造成停机。
echo "🔎 校验生产 Compose 配置..."
$COMPOSE $PROD_COMPOSE_FILES config --quiet

# 创建必需的目录
echo "📁 创建必需的目录..."
mkdir -p server/uploads/{albums,articles,avatars,timeline,videos}
mkdir -p server/backups
mkdir -p nginx/ssl nginx/ssl-challenge nginx/certbot/etc
mkdir -p nginx/conf.d
# backend 容器以非 root uid 10001 运行（见 server/Dockerfile），两个 bind mount
# 的属主必须与之匹配，否则容器无法写上传/备份目录。以 root 执行时自动修正；
# 非 root 执行（如 docker 组用户）则校验属主并给出修复指引。
UPLOAD_UID="$(stat -c %u server/uploads 2>/dev/null || echo 0)"
BACKUP_UID="$(stat -c %u server/backups 2>/dev/null || echo 0)"
if [ "$(id -u)" = "0" ]; then
    chown -R 10001:10001 server/uploads server/backups
elif [ "$UPLOAD_UID" = "10001" ] && [ "$BACKUP_UID" = "10001" ]; then
    echo -e "${GREEN}✅ server/uploads、server/backups 属主已是 uid 10001${NC}"
else
    echo -e "${RED}❌ server/uploads / server/backups 属主不是 10001（backend 容器以该 uid 运行），且未以 root 执行。${NC}"
    echo "   请运行: sudo chown -R 10001:10001 server/uploads server/backups"
    echo "   （或在 compose 中用 BACKEND_UID/BACKEND_GID 匹配目录当前属主）"
    exit 1
fi
# love-journal.conf include 的片段文件缺失会让 nginx 容器启动即崩溃，且要等
# 镜像拉取完、健康检查超时后才暴露——这里提前快速失败并给出修复指引。
for snippet in $(grep -hoE '/etc/nginx/snippets/[A-Za-z0-9._-]+' nginx/conf.d/*.conf 2>/dev/null | sort -u); do
    if [ ! -f "nginx/snippets/$(basename "$snippet")" ]; then
        echo -e "${RED}❌ 错误：缺少 nginx/snippets/$(basename "$snippet")（nginx 配置 include 了它，缺失会导致 nginx 启动失败）${NC}"
        echo "   重新执行 install-docker.sh 可补全运行文件（.env.production 与数据均保留）"
        exit 1
    fi
done
# Older releases bind-mounted these as individual files at /app. Preserve
# their state before switching to files inside the already-persistent backups
# directory. Docker may have created an empty directory at the old path when
# the source file was missing; remove only that known-empty artifact.
for state_file in backup_history.json backup_schedule.json; do
    old_path="server/${state_file}"
    new_path="server/backups/${state_file}"
    if [ -f "$old_path" ] && [ ! -e "$new_path" ]; then
        mv "$old_path" "$new_path"
    elif [ -d "$old_path" ]; then
        if [ -z "$(ls -A "$old_path")" ]; then
            rmdir "$old_path"
        else
            echo -e "${RED}❌ 错误：$old_path 本应是文件但现在是非空目录，请先人工检查${NC}"
            exit 1
        fi
    fi
done
[ -f server/backups/backup_history.json ] || printf '[]\n' > server/backups/backup_history.json
[ -f server/backups/backup_schedule.json ] || printf '{}\n' > server/backups/backup_schedule.json

# 安装证书自动续期定时任务（幂等）。certbot 续期后自动重载 nginx；日志写入
# nginx/ssl/ssl-renew.log（该目录已被 rsync 排除且 *.log 已 gitignore）。
setup_renew_cron() {
    command -v crontab &> /dev/null || {
        echo -e "${YELLOW}⚠️  未检测到 cron，跳过自动续期定时任务（可手动执行 ./deploy.sh --renew-ssl）${NC}"
        return 0
    }
    local line="0 3 * * 1 PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin /bin/bash '$SCRIPT_DIR/deploy.sh' --renew-ssl >> '$SCRIPT_DIR/nginx/ssl/ssl-renew.log' 2>&1"
    # 只匹配到脚本路径为止：cron 行里路径带引号（'.../deploy.sh'），
    # 若把 " --renew-ssl" 一并纳入匹配串，会跨过引号边界导致永远匹配不上、
    # 每次部署都重复追加定时任务。
    if crontab -l 2>/dev/null | grep -Fq -- "$SCRIPT_DIR/deploy.sh"; then
        return 0
    fi
    if ! ( crontab -l 2>/dev/null; echo "$line" ) | crontab -; then
        echo -e "${YELLOW}⚠️  自动续期定时任务安装失败（不影响本次部署），可稍后手动添加：crontab -e${NC}"
        return 0
    fi
    echo -e "${GREEN}✅ 已安装证书自动续期定时任务（每周一 03:00，到期前 30 天自动续期）${NC}"
}
setup_renew_cron

# 备份旧数据（如果存在）
if [ -d "server/uploads" ] && [ "$(ls -A server/uploads)" ]; then
    BACKUP_DIR="backups/uploads_$(date +%Y%m%d_%H%M%S)"
    echo -e "${YELLOW}💾 备份现有上传文件到 $BACKUP_DIR${NC}"
    mkdir -p "$BACKUP_DIR"
    cp -r server/uploads/* "$BACKUP_DIR/"

    # 备份轮换：仅保留最近 5 份部署快照，避免长期累积占满磁盘。
    # 目录名含固定格式时间戳，字典序降序即时间从新到旧。
    KEEP_COUNT=5
    # 无旧快照时 ls 返回非零，pipefail 下需显式容忍（轮换是尽力而为）。
    ls -1d backups/uploads_* 2>/dev/null | sort -r | tail -n +$((KEEP_COUNT + 1)) | while IFS= read -r old; do
        echo -e "${YELLOW}🗑️  清理旧部署快照：$old${NC}"
        rm -rf "$old"
    done || true
fi

# 先拉取/构建新版本。旧容器保持运行，拉取或构建失败时不会主动制造停机。
if [ "$NO_PULL" = true ]; then
    # 只应用配置变更（环境变量、compose 运行期参数）而不改变镜像内容：跳过
    # pull/build，用本地已有镜像重建容器。此路径下 IMAGE_TAG 必须指向当前正在
    # 运行的那个标签，否则"不升级"不成立；镜像若不在本地则直接失败——
    # 继续往下走会让 `up -d` 隐式拉取，把"不升级"变成"升级"。
    NO_PULL_BACKEND_IMAGE="ghcr.io/xiangshanyikecong/loveblog-backend:${IMAGE_TAG:-latest}"
    NO_PULL_WEB_IMAGE="ghcr.io/xiangshanyikecong/loveblog-web:${IMAGE_TAG:-latest}"
    missing=0
    for img in "$NO_PULL_BACKEND_IMAGE" "$NO_PULL_WEB_IMAGE"; do
        if ! docker image inspect "$img" &> /dev/null; then
            echo -e "${RED}❌ 本地没有镜像 $img，--no-pull 无法继续使用${NC}"
            missing=1
        fi
    done
    if [ "$missing" = 1 ]; then
        echo "   请在 .env.production 中把 IMAGE_TAG 设为本地已有的标签（部署指南"
        echo "   「只改配置、不升级版本」一节有取标签的命令），或去掉 --no-pull 改为正常升级。"
        exit 1
    fi
    echo "⏭️  跳过镜像拉取/构建（--no-pull）：沿用本地镜像 ${IMAGE_TAG:-latest} 重建容器"
elif [ "$BUILD_ON_SERVER" = true ]; then
    # 服务器本地构建（备用选项）：适合网络无法访问 GHCR、或自定义了
    # VITE_API_BASE_URL 等构建参数的场景。
    echo "📥 拉取基础镜像..."
    $COMPOSE $PROD_COMPOSE_FILES pull postgres redis nginx || \
        echo -e "${YELLOW}⚠️  基础镜像拉取失败，将尝试使用本地已有镜像继续${NC}"

    echo "🔨 在服务器上构建应用镜像..."
    $COMPOSE $PROD_COMPOSE_FILES build --no-cache
else
    # 默认：拉取 GitHub Actions 预构建镜像（公开包，无需登录），避免在
    # 用户服务器上构建（慢、依赖网络、易因环境差异失败）。
    echo "📥 拉取预构建镜像（ghcr.io）..."
    if ! $COMPOSE $PROD_COMPOSE_FILES pull; then
        echo -e "${YELLOW}⚠️  镜像拉取失败（可能是网络无法访问 ghcr.io / Docker Hub）。${NC}"
        _image_tag="${IMAGE_TAG:-latest}"
        _missing_services=""
        for _svc in backend web netease; do
            if ! docker image inspect "ghcr.io/xiangshanyikecong/loveblog-${_svc}:${_image_tag}" >/dev/null 2>&1; then
                _missing_services="$_missing_services $_svc"
            fi
        done
        if [ -n "$_missing_services" ]; then
            echo "   本地缺少应用镜像:${_missing_services}，改为在服务器上本地构建（等同 --build）..."
            # shellcheck disable=SC2086
            if ! $COMPOSE $PROD_COMPOSE_FILES build $_missing_services; then
                echo -e "${RED}❌ 本地构建失败（基础镜像可能也无法拉取）。${NC}"
                echo "   请检查网络或为 Docker 配置镜像加速后重试"
                exit 1
            fi
        else
            echo "   将尝试使用本地已有镜像继续；若启动异常可改用：./deploy.sh --build"
        fi
    fi
fi

# ---------- seccomp 兼容性探测（CentOS 7 / 3.10 等老内核主机） ----------
# 现象：nginx 容器启动即崩并循环重启（restart: always），日志特征：
#   nginx: [crit] pwrite() "/run/nginx.pid" failed (1: Operation not permitted)
# 根因：老内核不存在新版 Alpine 镜像（musl/nginx）使用的较新系统调用；加载
# Docker 内置 seccomp 规则时内核不认识的条目被跳过，运行时这些 syscall 号
# 落到默认拒绝策略返回 EPERM，root 也写不了 pid 文件。与 Docker 版本无关。
# 处理：用与部署完全相同的 nginx 镜像起一次性容器探测 3 秒；命中该特征时
# 自动追加 docker-compose.legacy-docker.yml（仅对 nginx 关闭 seccomp 过滤）
# 恢复服务。已实测验证：unconfined 下同镜像在同主机可正常运行。
NGINX_IMAGE="$(grep -m1 -E '^[[:space:]]+image: nginx:' docker-compose.prod.yml | awk '{print $2}')"
if [ -n "$NGINX_IMAGE" ] && docker image inspect "$NGINX_IMAGE" &> /dev/null; then
    echo "🧪 探测宿主机内核与 $NGINX_IMAGE 的 seccomp 兼容性（约 3 秒）..."
    PROBE_LOG="$(docker run --rm "$NGINX_IMAGE" timeout 3 nginx -g 'daemon off;' 2>&1 || true)"
    if printf '%s\n' "$PROBE_LOG" | grep -q 'Operation not permitted'; then
        echo -e "${YELLOW}⚠️  老内核 + Docker 内置 seccomp 无法运行新版 nginx 镜像（pwrite 返回 EPERM）${NC}"
        if [ -f docker-compose.legacy-docker.yml ]; then
            PROD_COMPOSE_FILES="$PROD_COMPOSE_FILES -f docker-compose.legacy-docker.yml"
            echo -e "${YELLOW}   已自动追加 docker-compose.legacy-docker.yml（对 nginx 关闭 seccomp 过滤）以恢复服务${NC}"
        else
            echo -e "${RED}   缺少 docker-compose.legacy-docker.yml（重新执行 install-docker.sh 可补全），nginx 可能无法启动${NC}"
        fi
        echo "   根治方法：更换/升级操作系统（CentOS 7 已于 2024-06 EOL，3.10 内核无法运行新版镜像的 syscall）"
    fi
fi

# ---------- 部署前数据库备份 ----------
# 必须在 `up -d` 之前执行：新容器启动即可能跑 Alembic 迁移，一旦迁移不可逆，
# 只能靠这份快照恢复数据。
BACKEND_IMAGE_BEFORE=""
WEB_IMAGE_BEFORE=""
if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx 'love-backend-prod'; then
    BACKEND_IMAGE_BEFORE="$(docker inspect --format '{{.Image}}' love-backend-prod 2>/dev/null || true)"
fi
if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx 'love-web-prod'; then
    WEB_IMAGE_BEFORE="$(docker inspect --format '{{.Image}}' love-web-prod 2>/dev/null || true)"
fi

echo "💾 部署前备份数据库..."
PREDEPLOY_BACKUP_DIR="backups/predeploy"
mkdir -p "$PREDEPLOY_BACKUP_DIR"
PREDEPLOY_DB_FILE="${PREDEPLOY_BACKUP_DIR}/db_$(date +%Y%m%d_%H%M%S).sql.gz"
if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx 'love-postgres-prod'; then
    # 子 shell 内开启 pipefail：docker exec 失败时（gzip 仍可能返回 0）不能误判备份成功；
    # 另校验解压后的 SQL 非空（gzip 对空输出仍会生成非空文件头，只看压缩文件大小无法发现）。
    if ( set -o pipefail; docker exec love-postgres-prod sh -c \
        'pg_dump -U "${POSTGRES_USER:-love}" -d "${POSTGRES_DB:-love_node}"' \
        | gzip > "$PREDEPLOY_DB_FILE" ) && [ -s "$PREDEPLOY_DB_FILE" ] \
        && ( set +o pipefail; gzip -dc "$PREDEPLOY_DB_FILE" | grep -q '[^[:space:]]' ); then
        # 全库 dump 含全部用户数据，收紧为仅属主可读。
        chmod 600 "$PREDEPLOY_DB_FILE"
        echo -e "${GREEN}✅ 数据库已备份到 ${PREDEPLOY_DB_FILE}${NC}"
    else
        # 备份失败不直接终止部署（例如 postgres 正处于恢复中的临时状态），
        # 但必须醒目提示，由用户决定是否继续。
        rm -f "$PREDEPLOY_DB_FILE"
        echo -e "${YELLOW}⚠️  数据库备份失败；将继续部署，若随后迁移失败将没有恢复快照${NC}"
    fi
else
    echo -e "${YELLOW}⚠️  postgres 容器未运行，跳过部署前数据库备份（可能是首次部署）${NC}"
fi

# 部署前数据库备份轮换：仅保留最近 5 份（文件名含时间戳，ls -t 即新到旧）。
ls -1t "${PREDEPLOY_BACKUP_DIR}"/db_*.sql.gz 2>/dev/null | tail -n +6 | while IFS= read -r old; do
    echo -e "${YELLOW}🗑️  清理旧数据库备份：$old${NC}"
    rm -f "$old"
done || true

# ---------- 迁移失败回滚 ----------
# 新镜像启动失败（常见诱因：Alembic 迁移出错/健康检查不过）时，把部署前记录
# 的镜像重新打回 compose 引用的 tag 并回退启动，尽快恢复服务。数据库不做
# 自动 downgrade（风险高）：如迁移已部分执行，请用上面的部署前备份恢复。
rollback_deployment() {
    echo -e "${RED}↩️  回滚到部署前的镜像版本...${NC}"
    local backend_tag="ghcr.io/xiangshanyikecong/loveblog-backend:${IMAGE_TAG:-latest}"
    local web_tag="ghcr.io/xiangshanyikecong/loveblog-web:${IMAGE_TAG:-latest}"
    local rolled=false
    if [ -n "$BACKEND_IMAGE_BEFORE" ] && docker tag "$BACKEND_IMAGE_BEFORE" "$backend_tag" 2>/dev/null; then
        rolled=true
    fi
    if [ -n "$WEB_IMAGE_BEFORE" ] && docker tag "$WEB_IMAGE_BEFORE" "$web_tag" 2>/dev/null; then
        rolled=true
    fi
    if [ "$rolled" = true ]; then
        $COMPOSE $PROD_COMPOSE_FILES up -d backend web
        echo -e "${YELLOW}⚠️  已回滚 backend/web 镜像。若数据库迁移已部分执行，请用部署前备份恢复${NC}"
    else
        echo -e "${YELLOW}⚠️  未找到部署前运行的镜像（可能是首次部署），无法自动回滚${NC}"
    fi
}

# 启动服务
echo "🚀 启动服务..."
$COMPOSE $PROD_COMPOSE_FILES up -d --remove-orphans

# web/backend 容器重建会更换 IP，而开源 nginx 只在（重）加载配置时才解析
# upstream 里的域名（upstream server web:80 属静态解析）。若 nginx 容器自身
# 未重建，会继续用旧 IP 反代：症状是首页 308/502 死循环而 /health/ready 正常
# （backend 未重建时依旧可达）。up 后 reload 一次，强制按当前容器 IP 重新
# 解析全部 upstream；reload 对外零停机。
# 刚启动的 nginx 可能尚未就绪，短暂重试直到 reload 成功。
_nginx_reload_ok=false
for _reload_try in 1 2 3 4 5; do
    if docker exec love-nginx-prod nginx -s reload >/dev/null 2>&1; then
        _nginx_reload_ok=true
        break
    fi
    sleep 1
done
if [ "$_nginx_reload_ok" != true ] && docker ps --format '{{.Names}}' 2>/dev/null | grep -qx 'love-nginx-prod'; then
    # 后续健康检查只走 /health/ready，无法发现前端 upstream 未刷新（首页可能 502），
    # reload 最终失败必须终止部署。
    echo -e "${RED}❌ 错误：nginx reload 失败（已重试 5 次），上游可能仍指向旧容器 IP${NC}"
    echo "  请检查 nginx 日志并重启 nginx 后重试："
    echo "    $COMPOSE $PROD_COMPOSE_FILES logs --tail=50 nginx"
    echo "    $COMPOSE $PROD_COMPOSE_FILES restart nginx"
    exit 1
fi

# 等待服务启动
echo "⏳ 等待服务启动..."
sleep 10

# 健康检查
echo "🏥 执行健康检查..."
MAX_RETRIES=60
RETRY_COUNT=0

while [ $RETRY_COUNT -lt $MAX_RETRIES ]; do
    # Traverse TLS termination and the nginx /health/ready route. A direct backend
    # probe can pass while the certificate mount or reverse proxy is broken.
    if $COMPOSE $PROD_COMPOSE_FILES exec -T nginx \
        wget --no-check-certificate --quiet --tries=1 --spider https://127.0.0.1/health/ready 2>/dev/null; then
        echo -e "${GREEN}✅ Nginx HTTPS 路由与后端服务健康${NC}"
        break
    fi
    RETRY_COUNT=$((RETRY_COUNT+1))
    echo "等待后端启动... ($RETRY_COUNT/$MAX_RETRIES)"
    sleep 2
done

if [ $RETRY_COUNT -eq $MAX_RETRIES ]; then
    echo -e "${RED}❌ Nginx HTTPS 路由或后端服务启动失败${NC}"
    echo "查看日志："
    $COMPOSE $PROD_COMPOSE_FILES logs nginx backend
    rollback_deployment
    exit 1
fi

# Verify public DNS, certificate hostname/trust and the same HTTPS route when
# the deployment host has a standard HTTP client. This intentionally does not
# use --insecure: a mismatched, expired or untrusted certificate must fail.
PUBLIC_ORIGIN="https://${DOMAIN}"
if [ "${HTTPS_PORT:-443}" != "443" ]; then
    PUBLIC_ORIGIN="${PUBLIC_ORIGIN}:${HTTPS_PORT}"
fi
# 公网验证：检查 DNS、证书和 HTTPS 路由。允许一次重试以应对网络波动。
PUB_VERIFY_OK=false
if command -v curl &> /dev/null; then
    PUB_CMD="curl"
elif command -v wget &> /dev/null; then
    PUB_CMD="wget"
else
    echo -e "${YELLOW}⚠️  未找到 curl 或 wget，跳过公网 TLS 证书校验${NC}"
    PUB_VERIFY_OK=true
fi

if [ "$PUB_VERIFY_OK" != "true" ]; then
    for attempt in 1 2 3; do
        if [ "$PUB_CMD" = "curl" ]; then
            if curl --fail --silent --show-error --max-time 15 "${PUBLIC_ORIGIN}/health/ready" >/dev/null 2>&1; then
                PUB_VERIFY_OK=true
                break
            fi
        else
            if wget --quiet --tries=1 --timeout=15 --spider "${PUBLIC_ORIGIN}/health/ready" 2>/dev/null; then
                PUB_VERIFY_OK=true
                break
            fi
        fi
        if [ $attempt -lt 3 ]; then
            echo -e "${YELLOW}⏳ 公网验证未通过，5 秒后重试...${NC}"
            sleep 5
        fi
    done
fi

# 公网直连失败时的回环兜底：多数云服务器（腾讯云/阿里云等）的 NAT 不支持从
# 主机内部回环访问自身公网 IP（hairpin），会导致此处误报并错误触发回滚。
# --resolve 让 curl 在本机 443 上完成完整的 SNI + 证书链 + 反向代理校验：
# 若通过而公网直连不通，问题只可能在云厂商网络侧（hairpin 或安全组），
# 服务本身是健康的，不应回滚。
if [ "$PUB_VERIFY_OK" != "true" ] && [ "$PUB_CMD" = "curl" ]; then
    echo -e "${YELLOW}⏳ 公网直连未通过，尝试本机回环校验（云服务器常无法回环访问自身公网 IP）...${NC}"
    if curl --fail --silent --show-error --max-time 15 \
        --resolve "${DOMAIN}:${HTTPS_PORT:-443}:127.0.0.1" \
        "${PUBLIC_ORIGIN}/health/ready" >/dev/null 2>&1; then
        PUB_VERIFY_OK=true
        PUB_HAIRPIN_BYPASS=true
        echo -e "${GREEN}✅ 本机 SNI/证书链校验通过，服务健康${NC}"
        echo -e "${YELLOW}⚠️  公网直连失败大概率是云厂商 NAT 不支持回环或安全组限制，已跳过回滚${NC}"
        echo -e "${YELLOW}   请从外部设备访问 ${PUBLIC_ORIGIN} 确认可达，并检查安全组已放行 ${HTTPS_PORT:-443} 端口${NC}"
    fi
fi

if [ "$PUB_VERIFY_OK" != "true" ]; then
    echo -e "${RED}❌ 公网 HTTPS 验证失败${NC}"
    echo "  可能原因："
    echo "    1. DNS 未生效（检查域名是否已解析到本机 IP）"
    echo "    2. TLS 证书不匹配或未受信任"
    echo "    3. 防火墙/安全组未开放 443 端口"
    echo "    4. 网络波动"
    echo ""
    echo "  内部服务日志（供排查）："
    $COMPOSE $PROD_COMPOSE_FILES logs --tail=30 nginx backend
    rollback_deployment
    exit 1
fi
if [ "${PUB_HAIRPIN_BYPASS:-}" != "true" ]; then
    echo -e "${GREEN}✅ 公网 HTTPS、DNS 与证书校验通过${NC}"
fi

# 部署成功后清理悬空镜像层（不用 -a：刚被替换下来的旧版本镜像此刻是
# dangling，正好清掉；不能误删仍在回滚窗口内有用的 tagged 镜像）。
docker image prune -f >/dev/null 2>&1 || true

# 显示服务状态
echo ""
echo "📊 服务状态："
$COMPOSE $PROD_COMPOSE_FILES ps

# 显示日志
echo ""
echo "📝 最近日志："
$COMPOSE $PROD_COMPOSE_FILES logs --tail=20

echo ""
echo -e "${GREEN}✅ 部署完成！${NC}"
echo ""
echo "🌐 访问地址："
echo "   前端: ${PUBLIC_ORIGIN}"
echo "   API:  ${PUBLIC_ORIGIN}/api"
echo "   API 文档: 生产环境默认不公开（本地开发访问 /docs）"
echo ""
echo "📋 常用命令："
echo "   查看日志: $COMPOSE $PROD_COMPOSE_FILES logs -f"
echo "   重启服务: $COMPOSE $PROD_COMPOSE_FILES restart"
echo "   停止服务: $COMPOSE $PROD_COMPOSE_FILES down"
echo "   进入后端: $COMPOSE $PROD_COMPOSE_FILES exec backend bash"
echo "   更新并部署: ./deploy.sh --update"
echo "   服务器本地构建: ./deploy.sh --build"
echo "   续期证书:   ./deploy.sh --renew-ssl"
echo ""
echo -e "${YELLOW}⚠️  提醒：${NC}"
echo "   1. 请定期验证自动备份可以实际恢复"
echo "   2. SSL 证书已自动续期（每周一 03:00 检查，到期前 30 天自动续期并重载 nginx，日志：nginx/ssl/ssl-renew.log）"
echo "   3. 请修改默认管理员密码"
echo ""
