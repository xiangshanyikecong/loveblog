# Love Journal 生产环境部署指南

## 📋 目录

1. [服务器要求](#服务器要求)
2. [快速部署](#快速部署)
3. [详细步骤](#详细步骤)
4. [SSL/HTTPS 配置](#sslhttps-配置)
5. [备份与恢复](#备份与恢复)
6. [版本升级（检查更新与一键升级）](#版本升级检查更新与一键升级)
7. [监控与维护](#监控与维护)
8. [推送通知（可选）](#推送通知可选)
9. [常见问题](#常见问题)

---

## 服务器要求

### 最低配置
- **CPU**: 2 核
- **内存**: 4GB RAM
- **存储**: 20GB SSD（根据上传文件量调整）
- **系统**: Ubuntu 20.04+ / Debian 11+ / CentOS 8+（含 Rocky Linux 8+ / AlmaLinux 9+）/ Fedora 35+ / openSUSE Leap 15.4+ / Arch Linux，或 **Windows 10/11 + Docker Desktop**
- **软件**: Docker 20.10+ 和 Docker Compose 2.0+（Windows 用 Docker Desktop 自带）

### 推荐配置
- **CPU**: 4 核
- **内存**: 8GB RAM
- **存储**: 50GB SSD
- **带宽**: 5Mbps+

---

## 快速部署

### 1. 安装 Docker

```bash
# 通用方式（推荐，支持 Ubuntu/Debian/CentOS/RHEL/Rocky/AlmaLinux/Fedora/openSUSE）
curl -fsSL https://get.docker.com -o get-docker.sh
sudo sh get-docker.sh
sudo usermod -aG docker $USER
# 重新登录（或执行 newgrp docker）使 docker 组生效

# Docker Engine 已自带 docker compose V2 插件，无需单独安装
```

```bash
# Arch Linux（使用官方仓库）
sudo pacman -S --noconfirm docker docker-compose
sudo systemctl enable --now docker
sudo usermod -aG docker $USER
# 重新登录（或执行 newgrp docker）使 docker 组生效
```

### 2. 克隆项目

```bash
git clone https://github.com/xiangshanyikecong/loveblog.git love-journal
cd love-journal
```

### 3. 配置环境变量

```bash
# 复制配置模板
cp .env.production.example .env.production

# 编辑配置文件
nano .env.production
```

**必须修改的配置：**
```env
# 数据库密码（强密码）
POSTGRES_PASSWORD=your_strong_password_here

# Redis 密码
REDIS_PASSWORD=your_redis_password_here

# JWT 密钥（生成方法见下方）
JWT_SECRET_KEY=your_jwt_secret_key_here
COOKIE_VAULT_KEY=another_independent_secret_of_64_chars_or_more

# 首次生产初始化令牌（用于创建第一位 Partner）
BOOTSTRAP_SETUP_TOKEN=your_bootstrap_setup_token_here

# 域名和 CORS
DOMAIN=yourdomain.com
CORS_ORIGINS=https://yourdomain.com
VITE_API_BASE_URL=/api
COOKIE_SECURE=true
```

**生成密钥（需生成两个不同的密钥，分别用于 JWT_SECRET_KEY 和 COOKIE_VAULT_KEY）：**
```bash
python3 -c "import secrets; print(secrets.token_urlsafe(64))"
python3 -c "import secrets; print(secrets.token_urlsafe(64))"
```

### 4. 执行部署

**一键安装（推荐）**：全新 Linux 服务器上一条命令完成「安装 Docker（如缺失）→
获取运行文件 → 生成配置（随机密码/密钥）→ 自动申请 SSL → 部署 → 配置证书自动续期」。

Docker 版（预构建镜像：免 Git、不在服务器上编译，最快）：

```bash
curl -fsSL https://raw.githubusercontent.com/xiangshanyikecong/loveblog/main/install-docker.sh | sudo bash
```

源码版（克隆完整仓库，支持服务器本地构建 `./deploy.sh --build`）：

```bash
curl -fsSL https://raw.githubusercontent.com/xiangshanyikecong/loveblog/main/install.sh | sudo bash
```

脚本会交互式询问域名与 Let's Encrypt 邮箱（也可用环境变量免交互：在 `bash` 前加
`DOMAIN=love.example.com ACME_EMAIL=me@example.com`）。执行前请确保：
- 域名已解析到本机公网 IP（A 记录指向服务器 IP，并等待 DNS 生效）
- 防火墙/安全组已放行 80 与 443 端口

**手动部署**：已克隆项目或不想用一键脚本时：

```bash
# 给部署脚本执行权限
chmod +x deploy.sh

# 执行部署（缺证书时自动向 Let's Encrypt 申请，无需手动准备证书）
./deploy.sh

# 也可以一键从 GitHub 拉取最新代码并部署
./deploy.sh --update
```

> 提示：部署脚本默认直接拉取 ghcr.io 上的预构建镜像（由 GitHub Actions 构建的公开
> 镜像，无需登录），不在服务器上编译，速度快且不受服务器环境影响；同时支持
> x86_64 与 ARM64（树莓派/ARM NAS）服务器。如需在服务器上本地构建（例如网络
> 无法访问 ghcr.io，或自定义了 `VITE_API_BASE_URL`），使用 `./deploy.sh --build`。

> 提示：首次申请 SSL 需要域名能通过 80 端口完成验证；证书 90 天有效，部署脚本
> 会在到期前 30 天自动续期，并自动安装每周一 03:00 的续期定时任务
> （`./deploy.sh --renew-ssl`），无需人工干预。

### 5. 访问应用

- 前端: `https://yourdomain.com`
- API 文档：生产 Nginx 默认不公开 `/docs`；本地开发可访问 `http://localhost:8000/docs`，生产调试请临时配置 IP 白名单
- 首次进入时，使用 `X-Bootstrap-Token` 完成第一位 Partner 初始化
- 初始化完成后，再使用刚创建的账号登录

---

## Windows 生产部署（Docker Desktop）

生产环境同样支持 Windows，底层仍是 `docker-compose.prod.yml`，只是用 PowerShell 部署脚本
`deploy.ps1` 替代 bash 的 `deploy.sh`。

### 前置条件
- 安装 **Docker Desktop for Windows**（含 WSL2 后端）并确保其正在运行
- 在 Docker Desktop 设置中开启对项目所在盘符的 **File Sharing**（bind mount `./server/uploads`、`./server/backups` 需要）

### 步骤
```powershell
# 1. 复制并填写生产环境配置
copy .env.production.example .env.production
# 用编辑器填写 POSTGRES_PASSWORD / REDIS_PASSWORD / JWT_SECRET_KEY / CORS_ORIGINS 等

# 2. 生成 JWT 密钥（任选其一）
python -c "import secrets; print(secrets.token_urlsafe(64))"

# 3. 执行部署（二选一）
powershell -ExecutionPolicy Bypass -File deploy.ps1
#   或直接双击 deploy.bat
# 需要在本机构建镜像时，追加 -Build 参数（默认拉取 ghcr.io 预构建镜像）
```

`deploy.ps1` 与 `deploy.sh` 行为一致：校验配置 -> 加载环境变量 -> 创建目录 -> 备份旧上传文件
-> 拉取/构建镜像 -> 启动 -> 健康检查。脚本会自动探测 `docker compose`（插件）或 `docker-compose`。

> 说明：Windows 上没有 nginx 的额外系统配置差异，所有服务都在容器内运行，行为与 Linux 一致。
> 注意：SSL 自动申请/续期是 Linux（`deploy.sh`/`install.sh`）的功能；Windows 的
> `deploy.ps1` 仍需按下方 SSL 章节手动放置证书到 `nginx/ssl/`（或安装 WSL2 后在
> WSL 里使用 `install.sh` 一键安装）。

---

## 详细步骤

### 步骤 1: 准备服务器

```bash
# ===== Ubuntu/Debian =====
sudo apt update && sudo apt upgrade -y
sudo apt install -y git curl wget vim

# ===== CentOS/RHEL/Rocky Linux/AlmaLinux/Fedora =====
sudo dnf update -y
sudo dnf install -y git curl wget vim

# ===== openSUSE =====
sudo zypper refresh && sudo zypper update -y
sudo zypper install -y git curl wget vim

# ===== Arch Linux =====
sudo pacman -Syu --noconfirm
sudo pacman -S --noconfirm git curl wget vim
```

配置防火墙：

```bash
# ===== Ubuntu/Debian（ufw）=====
sudo ufw allow 22/tcp    # SSH
sudo ufw allow 80/tcp    # HTTP
sudo ufw allow 443/tcp   # HTTPS
sudo ufw enable

# ===== CentOS/RHEL/Rocky Linux/AlmaLinux/Fedora/openSUSE（firewalld）=====
sudo systemctl enable --now firewalld
sudo firewall-cmd --permanent --add-service=ssh
sudo firewall-cmd --permanent --add-service=http
sudo firewall-cmd --permanent --add-service=https
sudo firewall-cmd --reload

# ===== Arch Linux（firewalld，需先安装）=====
sudo pacman -S --noconfirm firewalld
sudo systemctl enable --now firewalld
sudo firewall-cmd --permanent --add-service=ssh
sudo firewall-cmd --permanent --add-service=http
sudo firewall-cmd --permanent --add-service=https
sudo firewall-cmd --reload
```

### 步骤 2: 配置域名

1. 在域名提供商处添加 A 记录：
   ```
   类型: A
   主机: @
   值: 你的服务器IP
   TTL: 600
   ```

2. 等待 DNS 生效（通常 5-30 分钟）：
   ```bash
   nslookup yourdomain.com
   ```

### 步骤 3: 目录结构

部署后的目录结构：
```
love-journal/
├── docker-compose.prod.yml    # 生产环境编排
├── .env.production            # 生产环境配置（不要提交到 Git）
├── deploy.sh                  # 部署脚本
├── nginx/                     # Nginx 配置
│   ├── nginx.conf
│   ├── conf.d/
│   │   └── love-journal.conf
│   ├── ssl/                   # SSL 证书（fullchain.pem / privkey.pem，部署时自动签发/续期）
│   ├── ssl-challenge/         # ACME HTTP-01 验证目录（自动生成，供续期使用）
│   └── certbot/               # certbot/Let's Encrypt 账户与证书数据（自动生成）
├── server/
│   ├── uploads/               # 上传文件（需要备份）
│   ├── backups/               # 自动备份与运行状态（统一持久化目录）
│   │   ├── backup_history.json
│   │   └── backup_schedule.json
│   └── ...
└── web/
```

### 步骤 4: 数据持久化

Docker 卷会自动创建，数据存储在：
```bash
# 查看卷
docker volume ls

# 数据库数据
docker volume inspect love-journal_postgres_data

# Redis 数据
docker volume inspect love-journal_redis_data
```

---

## SSL/HTTPS 配置

### 自动申请与续期（推荐，默认行为）

`deploy.sh` 已内置 SSL 自动管理，无需手工安装 Certbot 或放置证书：

- **自动申请**：首次部署时若 `nginx/ssl/` 缺少证书，脚本会用 certbot 容器自动向
  Let's Encrypt 申请证书并安装到 `nginx/ssl/`。只需在 `.env.production` 中配置
  `ACME_EMAIL`，并保证域名已解析到本机、80 端口可达。
- **自动续期**：证书 90 天有效。部署脚本在证书剩余不足 30 天时自动续期，并在
  首次部署时自动安装 cron 定时任务（每周一 03:00 调用 `./deploy.sh --renew-ssl`），
  续期后自动重载 nginx，全程零维护。
- **手动续期**：随时执行 `./deploy.sh --renew-ssl`。

### 手动放置证书（可选）

已有证书（如商业证书）时，直接把 `fullchain.pem` 和 `privkey.pem` 放到
`nginx/ssl/` 即可；部署脚本检测到有效证书会自动跳过申请。

### 自签名证书（仅测试）

```bash
# 生成自签名证书
openssl req -x509 -nodes -days 365 -newkey rsa:2048 \
  -keyout nginx/ssl/privkey.pem \
  -out nginx/ssl/fullchain.pem \
  -subj "/CN=yourdomain.com"
```

---

## 备份与恢复

### 自动备份

登录管理员界面的备份页配置启用状态、间隔与保留份数。旧的
`BACKUP_ENABLED/BACKUP_INTERVAL_HOURS/BACKUP_KEEP_LAST` 环境变量从未被后端读取，
已经移除，避免出现"配置已写但实际未启用"的假象。

备份文件、计划和历史统一持久化到 `server/backups/`；状态文件分别是
`server/backups/backup_schedule.json` 和
`server/backups/backup_history.json`，容器重建不会重置。旧版根目录状态文件会由
`deploy.sh` 自动迁入该目录，避免 Docker 对不存在的单文件挂载误创建目录。

### 手动备份

```bash
# 备份数据库
docker-compose -f docker-compose.prod.yml exec postgres pg_dump -U love love_node > backup_$(date +%Y%m%d).sql

# 备份上传文件
tar -czf uploads_backup_$(date +%Y%m%d).tar.gz server/uploads/

# 备份到远程服务器（推荐）
rsync -avz server/uploads/ user@backup-server:/backups/love-journal/
```

### 恢复数据

```bash
# 恢复数据库
cat backup_20240101.sql | docker-compose -f docker-compose.prod.yml exec -T postgres psql -U love love_node

# 恢复上传文件
tar -xzf uploads_backup_20240101.tar.gz -C server/
```

---

## 版本升级（检查更新与一键升级）

管理后台多了一个「系统更新」页（`/admin/update`）：显示当前版本、上游最新版本与更新说明，
可选择一键升级或只重建容器。设计取舍见
[docs/design/UPDATE_CHECK_AND_APPLY_DESIGN.md](docs/design/UPDATE_CHECK_AND_APPLY_DESIGN.md)。

### 检查更新（默认开启，不需要额外服务）

- 版本来源是 GitHub Releases API。结果缓存 6 小时；手动点「检查更新」的最小间隔 5 分钟，
  超频会在页面上倒计时。上游访问不通时保留上一次结果并显示「无法获取版本信息」，
  不会把已知的版本抹掉。
- 内网部署或不想外网访问：在 `.env.production` 里设 `UPDATE_CHECK_ENABLED=false`。
- 私有仓库，或匿名限流（60 次/小时/IP）不够用：填 `UPDATE_GITHUB_TOKEN`，
  用一个只读的 fine-grained token（只需 Contents: Read-only）。
- 页面显示「当前版本未知」是正常的：只有由 GitHub Actions 按 `v*` 标签构建的镜像才带版本号，
  服务器本地构建（`./deploy.sh --build`）或 `IMAGE_TAG=latest` 时装的是 `latest`，无法判定新旧。
- 前提：上游得先有 Release。推送 `v*` 标签时 `.github/workflows/release.yml` 会自动创建
  Release（说明取自 `CHANGELOG.md` 对应小节）；标签必须与 `VERSION` 文件一致，否则该工作流会失败。

### 不用一键升级时（默认，最保守）

页面上会给出可以直接复制的命令，在服务器上执行即可：

```bash
# 定版升级：源码与镜像一起钉到同一版本，并把 IMAGE_TAG 写回 .env.production
./deploy.sh --update --tag 1.0.5

# 不带 --tag 则跟主干分支（源码可能比镜像新，版本判定会继续失真，不建议长期使用）
./deploy.sh --update
```

### 启用一键升级（需要多跑一个特权 sidecar）

后端容器是无特权、根文件系统只读的，本身无法重启自己的容器，所以升级动作交给一个独立的
updater 容器执行：

```bash
# 1. 构建并启动 updater（自动探测主栈网络；缺 UPDATER_TOKEN 时生成一个并写入
#    .env.production，同时把 UPDATER_BASE_URL 设为 http://love-updater:8090）
./tools/updater/run.sh install

# 2. 让后端读到这两个变量（会重建 backend 容器）
./deploy.sh

# 其余常用命令
./tools/updater/run.sh status   # sidecar 自身状态与日志
./tools/updater/run.sh logs     # 持续跟踪 sidecar 自身日志
./tools/updater/run.sh tasklog <task_id>   # 某次部署的真实输出（deploy.sh 的 stdout）
./tools/updater/run.sh token    # 查看当前令牌（仅本机排障）
./tools/updater/run.sh down     # 停用（状态卷保留）
```

注意 `status` / `logs` 看的是 updater 容器自己的日志（收请求、起进程、写状态），
`deploy.sh` 的输出被重定向进状态卷里的 `/state/<task_id>.log`，要用 `tasklog` 或后台
「系统更新」页的任务面板看部署进度——只看容器日志会误以为"什么都没发生"。

之后在「系统更新」页点「立即升级」，需要再验证一次身份：已启用两步验证就填动态码或恢复码，
否则填账号口令。升级期间页面会持续轮询（后端必然会被重启），完成后给出提示与日志尾部。

安全边界（改动这些之前请先读设计文档）：

- updater 属于独立 compose 项目 `love-updater`，不在主栈里：主栈部署用 `--remove-orphans`，
  若它属于主栈，升级过程中会被自己删掉。
- 它挂载 `/var/run/docker.sock`（等价宿主机 root），因此**不发布任何宿主端口**，只在
  `love-network` 内网可达；调用方必须带 Bearer 令牌，服务端做常量时间比较，令牌短于 16 位时
  updater 直接拒绝启动。
- 只接受 `apply`（定版升级）与 `redeploy`（只重建容器）两种动作，命令是固定 argv，不经过 shell
  拼接；目标版本必须等于服务端自己从 GitHub 取到的那个版本，且匹配
  `^[0-9][0-9A-Za-z.-]{0,39}$`（不含 `+`：Docker 镜像标签不接受 semver build 元数据，
  `1.0.5+build.9` 这类版本号一律当非法处理），客户端传什么都不可能被当命令执行。
- 同一时刻只允许一个升级任务（Redis 单飞锁，2 小时自动过期）。审计日志 `system.update.apply`
  记的是**请求侧**：谁在什么时候请求了哪个版本、二次验证是否通过、请求被接受还是被拒（含被拒
  原因），失败也写；部署本身的成功/失败不另写审计记录，它的唯一权威记录是 updater 状态文件与
  `tasklog` 里那份 `deploy.sh` 输出（后端在升级过程中会被重启，无法保证自己有机会写终态）。
- 任务状态优先存 Redis；Redis 不可用时回退到后端进程内存，那份回退记录**撑不过后端重启**，
  而一键升级必然重启后端——所以站点没起 Redis 时，升级期间刷新页面可能显示"任务记录已丢失"
  而不是进度，此时用 `run.sh tasklog <task_id>` 看真实进度，别以为任务被中断了。
- 想停用：`./tools/updater/run.sh down`，或把 `UPDATER_BASE_URL` 清空后再 `./deploy.sh`，
  页面会退回「只显示手动命令」的形态。

### 排障

| 现象 | 处理 |
| --- | --- |
| 页面提示未配置升级器 | `UPDATER_BASE_URL` 为空，或改完配置没重跑 `./deploy.sh`（后端读的是启动时的环境） |
| 提示无法连接升级器 | `./tools/updater/run.sh status`；run.sh 默认实测主栈网络名（`docker network ls --filter name=love-network`）与主栈 compose 项目名（读 `love-backend-prod` 的 `com.docker.compose.project` 标签，容器不在时退化为网络名去后缀 / 仓库目录名）。主栈跑在别的目录或项目名下时显式覆盖：`LOVE_NETWORK=<网络名> MAIN_COMPOSE_PROJECT=<项目名> ./tools/updater/run.sh up`；网络不存在时先 `./deploy.sh` 拉起主栈，再 `./tools/updater/run.sh up` |
| 任务长时间停在 running | 「已中断」不是超时自动判的，两条路径都不看最后一次输出时间：① sidecar 自己重启时，启动对账会**立刻**把状态卷里遗留的 running 改判已中断，没有 30 分钟门槛；② sidecar 不再返回该任务记录（可能重启过，也可能状态卷被清空或换过卷）且距任务开始超过 30 分钟，后端才改判已中断。只要 sidecar 仍回答 running，页面就一直是进行中，部署进程也不会被自动终止。所以先看后台任务面板的日志尾部与 `task_id`，再用 `./tools/updater/run.sh tasklog <task_id>` 读那次部署的真实输出（`deploy.sh` 的 stdout 在状态卷 `/state/<task_id>.log` 里，不在容器日志里）；`status`（最近 20 行）与 `logs`（持续跟踪）只反映 sidecar 自己有没有在收请求、起进程、写状态。手写 compose 命令必须在仓库目录带上 updater 自己的文件，否则会读到主栈：`docker compose -p love-updater --env-file .env.production -f docker-compose.updater.yml exec updater cat /state/<task_id>.log` |
| 升级失败（退出码非 0） | 页面日志尾部就是 `deploy.sh` 的输出；定版部署前会备份 `.env.production.bak.<时间戳>`，把 `IMAGE_TAG` 改回旧值后 `./deploy.sh --no-pull` 即可回到旧镜像 |

---

## 监控与维护

### 查看日志

```bash
# 查看所有服务日志
docker-compose -f docker-compose.prod.yml logs -f

# 查看特定服务
docker-compose -f docker-compose.prod.yml logs -f backend
docker-compose -f docker-compose.prod.yml logs -f postgres

# 查看最近 100 行
docker-compose -f docker-compose.prod.yml logs --tail=100
```

### 服务管理

```bash
# 重启所有服务
docker-compose -f docker-compose.prod.yml restart

# 重启单个服务
docker-compose -f docker-compose.prod.yml restart backend

# 停止服务
docker-compose -f docker-compose.prod.yml stop

# 启动服务
docker-compose -f docker-compose.prod.yml start

# 完全停止并删除容器
docker-compose -f docker-compose.prod.yml down
```

### 更新应用

```bash
# 方式一：手动拉取最新代码后部署
git pull origin main
./deploy.sh

# 方式二：使用部署脚本一键从 GitHub 拉取更新并部署（推荐）
./deploy.sh --update

# 服务器网络无法访问 ghcr.io 时，可改为在服务器上本地构建
./deploy.sh --update --build
```

更新默认只拉取新镜像并重启，无需在服务器上重新构建，通常一分钟内完成。

#### 只改配置、不升级版本

改完 `.env.production`（开关、密钥、限额等运行期变量）后，若不想顺带把应用升到
新版本，用 `--no-pull`：脚本跳过 `pull`/`build`，用本地已有镜像重建容器（环境变量
在建容器时注入，所以必须重建，`restart` 不生效）。

```bash
# 取出当前正在运行的镜像标签（不是完整引用，只取最后一个冒号之后的部分）
IMAGE="$(docker inspect --format '{{.Config.Image}}' love-backend-prod)"
echo "IMAGE_TAG=${IMAGE##*:}"     # 确认取值，必要时写进 .env.production

./deploy.sh --no-pull
```

`IMAGE_TAG` 为 `latest` 时，`--no-pull` 依赖"本地 `latest` 就是正在跑的那份"这一前提，
只对当次有效；需要长期停留在一版，就把 `IMAGE_TAG` 固定成不可变标签：推送 `v*`
版本标签后镜像带语义化版本（`IMAGE_TAG=1.0.2`），或手动触发 Docker Publish 取
`sha-<提交短 SHA>`（见 `.github/workflows/docker-publish.yml`）。本地缺该标签的镜像时
`--no-pull` 会直接退出，不会退化成隐式拉取。

### 数据库维护

```bash
# 进入数据库
docker-compose -f docker-compose.prod.yml exec postgres psql -U love love_node

# 查看数据库大小
SELECT pg_size_pretty(pg_database_size('love_node'));

# 清理旧数据（在应用内通过回收站功能）
```

### 性能监控

```bash
# 查看容器资源使用
docker stats

# 查看磁盘使用
df -h
du -sh server/uploads/*

# 查看数据库连接数
docker-compose -f docker-compose.prod.yml exec postgres psql -U love love_node -c "SELECT count(*) FROM pg_stat_activity;"
```

---

## 推送通知（可选）

站点支持两种推送通道：浏览器 Web Push（网页端）与 FCM（Android 客户端）。两者相互独立，都不配置时站内通知仍然可用。

### 服务端配置（FCM / Android）

1. 在 [Firebase 控制台](https://console.firebase.google.com/) 创建项目 → 项目设置 → 服务账号 → 生成新的私钥，得到 `serviceAccountKey.json`。
2. 把私钥 JSON 压成单行：
   ```bash
   # Linux / macOS
   python3 -c "import json,sys;print(json.dumps(json.load(open(sys.argv[1])),separators=(',',':')))" serviceAccountKey.json

   # Windows PowerShell
   (Get-Content serviceAccountKey.json -Raw | ConvertFrom-Json | ConvertTo-Json -Compress -Depth 100)
   ```
3. 追加到 `.env.production`（与 `docker-compose.prod.yml` 同目录，即生产栈实际读取的那个文件；仓库里另有本地开发用的 `.env`，改它不会生效，缺失时先 `cp .env.production.example .env.production`）：
   ```env
   FCM_PUSH_ENABLED=true
   FCM_SERVICE_ACCOUNT_JSON=<上一步得到的单行 JSON>
   ```
4. 重新部署（注意：这一步不只是重启）：直接执行部署脚本，不要手敲 compose 命令。**用哪条命令取决于本站首次部署用的是哪条**：

   ```bash
   # 预构建镜像版（默认，未自定义 VITE_API_BASE_URL）
   ./deploy.sh

   # 源码版，或自定义过 VITE_API_BASE_URL / 无法访问 ghcr.io —— 必须保留 --build
   ./deploy.sh --build
   ```

   > 省略 `--build` 对这类站点不是"少构建一次"，而是**换掉 Web 镜像**：脚本的拉取一步会
   > `$COMPOSE -f docker-compose.prod.yml pull` 全部服务，末尾再 `up -d --remove-orphans`
   > 一起重建，而预构建的 Web 镜像在 Actions 里已把 API 地址固化成 `/api`
   > （`docker-compose.prod.yml` 中 `VITE_API_BASE_URL: ${VITE_API_BASE_URL:-/api}` 那段注释就是这条），
   > 于是自定义的后端地址被静默丢弃，页面开始请求错误的接口。此前"只更新 backend"的
   > 写法不会碰 Web 容器，现在仅启用 FCM 也会连带把 Web 换掉——因此这里显式保留
   > `--build`。只想重启而不改镜像时，带 `--build` 同样安全，代价是一次本地构建。
   >
   > `deploy.sh` 逐行解析 `.env.production` 并 `export`（`deploy.sh:210-225`），值按字面处理；
   > 而 `docker compose --env-file` 会对**未加引号**的值做 `$NAME` 展开——
   > 密码里含 `$` 时两者结果不同（例如 `longpassword$FOO` 在 `$FOO` 未定义时
   > 会被 Compose 截成 `longpassword`），backend 重启后就连不上数据库了。完整的判据与自检
   > 命令见下面那条前置条件。脚本还校验了必需变量与变量名合法性，
   > 并锁定 `-f docker-compose.prod.yml`，避免误打到开发栈；`$COMPOSE` 也固定带上
   > `--env-file .env.production`（`deploy.sh:197`、`:199`），少了这个参数
   > `${FCM_PUSH_ENABLED:-false}` 取默认值 `false`，推送会静默关闭。
   >
   > **两者的环境优先级是反的。** 脚本是"文件覆盖 shell"，而
   > `docker compose --env-file` 是"**进程环境里已存在的变量覆盖 env 文件**"。
   > 只要当前 shell 残留过 `export FCM_PUSH_ENABLED=false`（或先前 source 过旧配置），
   > 手敲那条带 `--env-file` 的命令时 `.env.production` 里的 `true` 会被无声盖掉，
   > 推送继续关闭。所以手敲前先清干净：
   >
   > ```bash
   > unset FCM_PUSH_ENABLED FCM_SERVICE_ACCOUNT_JSON
   > docker compose --env-file .env.production -f docker-compose.prod.yml up -d backend
   > ```
   >
   > **上面这条命令还有一串前置条件：`.env.production` 里被 Compose 用到的值不能出现下面几类写法，
   > 最先撞上的是 `$`。**
   > `--env-file` 会对未加引号的值做变量展开，`longpassword$FOO` 在 `FOO` 未定义时被截成
   > `longpassword`。受影响的不只 `POSTGRES_PASSWORD`：`JWT_SECRET_KEY` 被改写会让所有已登录
   > 会话瞬间失效（值变短时后端还会因密钥长度校验不过直接启动失败），`NETEASE_*`、
   > `FCM_SERVICE_ACCOUNT_JSON` 这类带特殊字符的值也会以另一副面孔传进容器。而
   > `up -d backend` 只重建 backend，数据库容器仍用创建时那个旧密码，结果是"配置没改错，
   > 服务却连不上库"——报错还出现在下一次部署之后，很难联想到这条命令。
   >
   > **`$$` 在这条命令里也不算"安全的转义"。** Compose 会把 `$$` 折叠成字面 `$`，而
   > `deploy.sh` 逐行取值直接 `export`、不折叠（`deploy.sh:224`）。由脚本建立的站点里数据库
   > 记住的是 `longpassword$$FOO`，手敲这条命令却把 `longpassword$FOO` 交给 backend，
   > 数据库容器又不会重建，两个值就是连不上。所以判据只有一条：**值里出现任何一个 `$`
   >（包括成对的 `$$`），这条命令就不要用。**
   >
   > 手敲前先扫一遍。只打印变量名和命中原因，不要把值输出到终端——那一行本身就是密码，
   > 会顺带留在会话记录里：
   >
   > ```bash
   > # 有输出 = 这些行 `deploy.sh` 与 `--env-file` 会读出不同的值，不要手敲，改用 ./deploy.sh
   > awk -F= '
   >   /^[[:space:]]*($|#)/ { next }
   >   {
   >     p = index($0, "=")
   >     if (p == 0) { print NR ": 这一行没有 =，两边取值不同"; next }
   >     key = substr($0, 1, p - 1); v = substr($0, p + 1)
   >     gsub(/^[ \t]+/, "", key); gsub(/[ \t]+$/, "", key)
   >     if (key !~ /^[A-Za-z_][A-Za-z0-9_]*$/) { print NR ": 变量名非法（脚本会直接退出）"; next }
   >     if (v ~ /^[ \t]/ || v ~ /[ \t]$/)      { print key ": 值首尾有空白（含引号外多打的空格）"; next }
   >     q = substr(v, 1, 1)
   >     if (q == "\047" || q == "\"") {                      # 整值被引号包住
   >       n = length(v); body = ""; closed = 0
   >       for (i = 2; i <= n; i++) {                         # 按 Compose 的规则找收尾引号
   >         c = substr(v, i, 1)
   >         if (c == "\\") { body = body c; if (i < n) { body = body substr(v, i + 1, 1); i++ }; continue }
   >         if (c == q) { closed = i; break }
   >         body = body c
   >       }
   >       if (!closed) { print key ": 引号没有闭合（Compose 报错，脚本原样保留）"; next }
   >       if (closed < n) { print key ": 闭合引号后面还有内容（Compose 当下一行解析）"; next }
   >       if (index(body, "\\")) { print key ": 引号值里有反斜杠（Compose 会吞掉或展开）"; next }
   >       if (q == "\"" && index(body, "$")) { print key ": 双引号值里有 $（Compose 会展开）"; next }
   >       next
   >     }
   >     if (index(v, "$"))  { print key ": 值里有 $（--env-file 会展开或折叠）"; next }
   >     if (v ~ /[ \t]#/)   { print key ": 值后面跟着行内注释（--env-file 会切掉）"; next }
   >   }' .env.production
   > ```
   >
   > 七类命中的性质相同：两边**解析规则不一样**，而不是哪种写法更规范。逐条对到源码，只有
   > "变量名非法"在脚本这边当场退出、"引号没有闭合"在 Compose 这边直接报错，其余五类都是静默分叉：
   >
   > - 这一行没有 `=`（漏打了一个等号）：脚本的 `key="${line%%=*}"` 和 `value="${line#*=}"`
   >   都匹配不到分隔符，于是各自原样返回整行（`deploy.sh:213-214`），结果是
   >   `export POSTGRES_PASSWORD=POSTGRES_PASSWORD`——键名自己被当成密码，而且它非空、也不是
   >   模板占位串，`deploy.sh:228-238` 的必需项检查照样放行。Compose 走的是另一条分支：这种行
   >   判为"继承"，改从**当前进程环境**取值，环境里没有就干脆不设置（compose-go
   >   `dotenv/parser.go:125`、`145-151`、`56-64`）。同一条命令，一边交出键名本身，一边交出空值。
   > - 变量名非法：含空格的名字两边都拒绝（脚本 `deploy.sh:217-220` 退出；compose-go
   >   parser.go:52-54 报 `key cannot contain a space`）。但数字开头、或名字里带 `-` `.` 的写法，
   >   脚本退出而 Compose 照收（parser.go:128-131 把这些字符列进白名单），写成 `export KEY=v`
   >   也一样：Compose 会先吃掉 `export `（parser.go:20、`105-108`），脚本把 `export KEY` 整个当变量名
   >   而退出。命中这类行时手敲上去的部署会带着一个脚本永远不会导出的变量正常运行——所以它也在
   >   "不许手敲"的名单里。
   > - 值首尾有空白：`POSTGRES_PASSWORD= abcdefghijklmnop`、行尾多一个空格，或者引号外面多打了一个
   >   空格（`KEY= "a"`、`KEY="a" `），脚本原样保留（`deploy.sh:214` 取 `=` 之后一整行，
   >   `deploy.sh:221-222` 只在值**首字符就是引号且尾字符是同款引号**时才剥），Compose 会左右各剪
   >   一次空白（parser.go:155、169）。首尾带空格的密码，两边读出的就是两串；引号前那个空格还会让
   >   脚本根本不剥引号。
   > - 值里有 `$`：未加引号的值会被展开（parser.go:163-170），双引号里的也会（parser.go:204-207），
   >   脚本两边都按字面传。所以 `longpassword$FOO` 在 `FOO` 未定义时被截短，`$$` 被折叠成单个 `$`。
   >   单引号包住的值不报：Compose 对单引号值跳过展开（parser.go:204 的 `quote == prefixDoubleQuote`
   >   分支），与脚本一致。
   > - 未加引号的值后面跟着行内注释：`POSTGRES_PASSWORD=abcdefghijklmnop # note` 这一行，
   >   `--env-file` 把空白后的 `#` 当注释切掉（parser.go:167-168），只读到 `abcdefghijklmnop`；而
   >   `deploy.sh` 取的是 `=` 之后的一整行（`deploy.sh:214`，只剥掉整值两侧的引号，
   >   `deploy.sh:221-222`），` # note` 会原样留在值里。数据库是按脚本那串初始化的，手敲命令
   >   交给 backend 的却是截短后的那串，而 `up -d backend` 又不重建数据库容器——现象与 `$`
   >   那条一模一样：配置看着没改错，服务却连不上库。整值带引号的 `#` 不报：注释裁剪只发生在未加引号
   >   的分支上，`KEY="a # b"` 两边都是 `a # b`。
   > - 引号值里有反斜杠：`POSTGRES_PASSWORD='long\'password'` 这一行，脚本只剥最外一对引号
   >   （`deploy.sh:221-222`），得到 `long\'password`；Compose 的引号扫描把 `\'` 当成被转义的引号，
   >   只吐出一个 `'`（parser.go:182-199），得到 `long'password`。双引号更宽：`expandEscapes`
   >   会把 `\t`、`\n`、`\"`、`\\`、`\0101` 这类序列整个展开（parser.go:19、`204-207`、`226-255`），
   >   脚本同样按字面留 `tab\there`。这两种都是"值本身变了"，不是"值被截短"，比对密码是否相等
   >   更难发现。
   > - 引号没有闭合、或闭合引号后面还有内容：`JWT_SECRET_KEY="abc` 这种漏掉收尾引号的行，Compose
   >   报 `unterminated quoted value`，整个 env 文件的解析随之失败（parser.go:217-223），而脚本只是把
   >   `"abc` 连引号一起 `export` 出去（`deploy.sh:221` 的条件要求首尾都是引号，这里不满足）。
   >   `KEY="a"b` 则是 Compose 取 `a`、把剩下的 `b` 当成新的一行去解析（parser.go:214 返回
   >   `src[i+1:]`），脚本交出整串 `"a"b`。
   >
   > 这条扫描只回答"文件本身能不能手敲"，所以宁可误报：双引号里那些其实**不构成转义序列**的
   > 反斜杠（`KEY="C:\path"`，parser.go:19 的 `escapeSeqRegex` 只覆盖 `\a\b\f\n\r\t\v\$"\\` 与
   > 八进制，`\p` 两边都原样保留）也会被报出来，被报出来只是把人推回 `./deploy.sh`，而那条路永远
   > 是对的。
   >
   > 还有第二个独立前提，扫描看不出来：**当前 shell 里不能残留同名变量**——`--env-file` 的取值
   > 优先级低于进程环境，见本节开头那段 `unset FCM_PUSH_ENABLED FCM_SERVICE_ACCOUNT_JSON`。
   > 手敲之前先把 `POSTGRES_PASSWORD`、`POSTGRES_USER`、`POSTGRES_DB`、`JWT_SECRET_KEY`、
   > `COOKIE_VAULT_KEY`、`REDIS_PASSWORD`、`FCM_PUSH_ENABLED`、`FCM_SERVICE_ACCOUNT_JSON` 这些
   > 名字 `unset` 掉（或换个干净的 shell），否则文件再规范也会被进程里那个旧值盖掉。
   >
   > **上面任何一类命中、或 shell 里残留同名变量，都不允许手敲那条 compose 命令。**
   >
   > `deploy.sh` 逐行取值并 `export`，不做变量展开、不剪空白、不剥行内注释、也不处理引号里的
   > 转义，值里带 `$`、`$$`、` # 注释` 或 `\'` 都按字面传给容器，因此**默认就用 `./deploy.sh`**；
   > 手敲 compose 只适合上面那条扫描毫无输出、且 shell 里没有残留同名变量的站点。
   >
   > 跑 `./deploy.sh` 也不存在上面那个 shell 残留覆盖的问题，这是推荐它的另一个原因。
   >
   > **`./deploy.sh` 的语义是部署，不是重启。** 默认分支会先拉镜像
   > （`deploy.sh:529` `$COMPOSE -f docker-compose.prod.yml pull`），再
   > `up -d --remove-orphans` 重建容器（`deploy.sh:625`），镜像标签取自
   > `IMAGE_TAG`（`docker-compose.prod.yml` 里 backend/web/netease 均为
   > `ghcr.io/xiangshanyikecong/loveblog-*:${IMAGE_TAG:-latest}`）；`.env.production`
   > 默认是 `IMAGE_TAG=latest`，所以"只是打开 FCM"会顺带把应用升到 ghcr 上的最新构建，
   > 脚本也正是因此才在 `up -d` 之前做一次部署前数据库备份。
   >
   > 只想把新的环境变量应用到**当前正在运行的版本**、不想升级，需要同时做到
   > "不拉新镜像"和"引用的是在跑的那个版本"，因此分两步。注意
   > `docker inspect --format '{{.Config.Image}}'` 输出的是**完整镜像引用**
   > （`ghcr.io/…/loveblog-backend:latest`），而 `IMAGE_TAG` 只是标签段，
   > 整段写回会拼成 `…loveblog-backend:ghcr.io/…:latest` 这种不存在的引用：
   >
   > ```bash
   > # 1) 取出正在运行的镜像标签（只取最后一个冒号之后的部分）
   > IMAGE="$(docker inspect --format '{{.Config.Image}}' love-backend-prod)"
   > TAG="${IMAGE##*:}"
   > echo "IMAGE_TAG=$TAG"          # 确认取值后写进 .env.production 的 IMAGE_TAG=
   >
   > # 2) 跳过 pull/build 部署：用本地已有镜像重建容器，只应用环境变量变化
   > ./deploy.sh --no-pull
   > ```
   >
   > `--no-pull`（`deploy.sh:497-517`）会跳过镜像拉取与构建，并在本地找不到
   > `IMAGE_TAG` 对应镜像时直接退出——否则紧随其后的 `up -d` 会隐式拉取，
   > "不升级"就成了空话。**它只对当次执行有效**：`latest` 是可变标签，
   > 下次正常部署仍会指向新构建。要长期固定版本，把 `IMAGE_TAG` 写成
   > `.github/workflows/docker-publish.yml` 产出的不可变标签——推送 `v*`
   > 版本标签会得到语义化版本标签（`1.0.2`、`1.0`，该文件 78-79 行），手动
   > `workflow_dispatch` 会得到 `sha-<提交短 SHA>`（83 行），两者都不会被后续构建覆盖。
   > 详见"更新应用"一节。
   >
   > 不要用 `docker compose ... restart backend` 代替：环境变量是在建容器时注入的，
   > `restart` 只重启进程、不会重读 `.env.production`，FCM 依旧不会生效。
5. 验证：登录后访问 `GET /v1/push/status`（**需登录**，匿名返回 401），
   `fcm.runtime_ready` 应为 `true`。

> ⚠️ 服务账号私钥是敏感凭据，只放在服务器上；`FCM_SERVICE_ACCOUNT_FILE` 需要把文件挂载进容器，生产 compose 默认只透传 `FCM_SERVICE_ACCOUNT_JSON`。

### Android 客户端配置

**推荐：应用内向导（免重新构建）**——在 Android 应用「设置 → 通知与推送 → 配置推送」中按引导完成：Firebase 控制台添加 Android 应用（包名 `com.lovejournal.app`）→ 下载 `google-services.json` → 应用内导入。配置状态（服务端/客户端缺哪一端）由向导自动检测。

**进阶：构建期集成**——在 Firebase 控制台下载 `google-services.json` 放入 `Android/app/`，并在构建环境启用 `com.google.gms.google-services` 插件后自行构建。该文件已在 `.gitignore`，请勿提交。

### Web Push（网页端，可选）

设置 `WEB_PUSH_ENABLED=true` 与 VAPID 公私钥对后，网页端「通知中心」即可开启推送。

---

## 常见问题

### 1. 容器启动失败

**问题**: 后端容器一直重启
```bash
# 查看详细日志
docker-compose -f docker-compose.prod.yml logs backend

# 常见原因：
# - 数据库连接失败：检查 POSTGRES_PASSWORD
# - 端口被占用：检查 80/443 端口（生产环境仅 nginx 映射到宿主机）
# - 权限问题：检查 uploads 目录权限
```

### 2. 无法访问网站

**问题**: 浏览器无法打开网站
```bash
# 检查服务状态
docker-compose -f docker-compose.prod.yml ps

# 检查端口监听
sudo netstat -tlnp | grep -E '80|443'

# 检查防火墙
sudo ufw status

# 检查 Nginx 配置
docker-compose -f docker-compose.prod.yml exec nginx nginx -t
```

### 3. 图片无法显示

**问题**: 上传的图片显示 404
```bash
# 检查 uploads 目录权限
ls -la server/uploads/

# 检查后端日志
docker-compose -f docker-compose.prod.yml logs backend | grep uploads

# 确保 CORS 配置正确
# 检查 .env.production 中的 CORS_ORIGINS
```

### 4. 数据库连接错误

**问题**: `could not connect to server`
```bash
# 检查 PostgreSQL 容器
docker-compose -f docker-compose.prod.yml ps postgres

# 检查数据库日志
docker-compose -f docker-compose.prod.yml logs postgres

# 重启数据库
docker-compose -f docker-compose.prod.yml restart postgres
```

### 5. 内存不足

**问题**: 服务器内存占用过高
```bash
# 查看内存使用
free -h

# 限制容器内存（编辑 docker-compose.prod.yml）
services:
  backend:
    mem_limit: 1g
  postgres:
    mem_limit: 512m
```

### 6. 磁盘空间不足

```bash
# 清理 Docker 缓存
docker system prune -a

# 清理旧日志
docker-compose -f docker-compose.prod.yml logs --tail=0 -f > /dev/null

# 清理旧备份
find server/backups/ -name "*.zip" -mtime +30 -delete
```

### 7. 「一起听」扫码登录异常 / profile 为 null

「小屋一起听」依赖容器 `netease`（`NeteaseCloudMusicApiEnhanced` 自构建镜像，由 `./netease-api` 目录构建为 `love-netease-enhanced:local`）。

- **生产环境必须包含 `netease` 服务**：`docker-compose.prod.yml` 已内置该服务，仅在内网
  （`love-network`）暴露，不映射到宿主机端口。确认其健康：
  ```bash
  docker compose -f docker-compose.prod.yml ps netease
  ```
- **后端连不上 netease**：检查 backend 环境变量 `NETEASE_API_BASE_URL=http://netease:3000`，
  并确认两者在同一网络。
- **扫码后 `profile: null` / 登录态异常**：这是上游社区库的已知问题（与最新网易云服务端
  偶有不兼容），并非本项目代码问题。缓解办法是重新构建镜像后重启：
  ```bash
  docker compose -f docker-compose.prod.yml build --no-cache netease
  docker compose -f docker-compose.prod.yml up -d netease
  ```

---

## 安全建议

### 1. 修改默认密码
登录后立即修改 `admin` 和 `partner` 账户密码

### 2. 定期更新
```bash
# Ubuntu/Debian
sudo apt update && sudo apt upgrade -y

# CentOS/RHEL/Rocky Linux/AlmaLinux/Fedora
sudo dnf upgrade --refresh -y

# openSUSE
sudo zypper refresh && sudo zypper update -y

# Arch Linux
sudo pacman -Syu --noconfirm

# 更新应用（推荐：定版升级，源码与镜像同一版本，见「版本升级」一节）
./deploy.sh --update --tag 1.0.5

# 只换镜像、不动源码时的等价命令
docker-compose --env-file .env.production -f docker-compose.prod.yml pull
docker-compose --env-file .env.production -f docker-compose.prod.yml up -d
```

应用自身的新版本可以在管理后台「系统更新」页查看（需要已登录），该页也会给出上面这条命令。

### 3. 限制 API 文档访问
编辑 `nginx/conf.d/love-journal.conf`，添加 IP 白名单：
```nginx
location /docs {
    allow 192.168.1.0/24;  # 你的 IP 段
    deny all;
    # ...
}
```

### 4. 启用防火墙
```bash
# Ubuntu/Debian（ufw）
sudo ufw enable
sudo ufw default deny incoming
sudo ufw default allow outgoing
sudo ufw allow 22/tcp
sudo ufw allow 80/tcp
sudo ufw allow 443/tcp

# CentOS/RHEL/Rocky Linux/AlmaLinux/Fedora/openSUSE/Arch Linux（firewalld）
sudo systemctl enable --now firewalld
sudo firewall-cmd --permanent --add-service=ssh
sudo firewall-cmd --permanent --add-service=http
sudo firewall-cmd --permanent --add-service=https
sudo firewall-cmd --reload
```

### 5. 配置 Fail2ban（防暴力破解）
```bash
# Ubuntu/Debian
sudo apt install -y fail2ban
sudo systemctl enable fail2ban
sudo systemctl start fail2ban

# CentOS/RHEL/Rocky Linux/AlmaLinux/Fedora
sudo dnf install -y fail2ban
sudo systemctl enable fail2ban
sudo systemctl start fail2ban

# openSUSE
sudo zypper install -y fail2ban
sudo systemctl enable fail2ban
sudo systemctl start fail2ban

# Arch Linux
sudo pacman -S --noconfirm fail2ban
sudo systemctl enable fail2ban
sudo systemctl start fail2ban
```

---

## 技术支持

如有问题，请查看：
1. 项目 GitHub Issues
2. 日志文件：`docker-compose -f docker-compose.prod.yml logs`
3. 健康检查：`https://yourdomain.com/health`

---

**祝部署顺利！💕**
