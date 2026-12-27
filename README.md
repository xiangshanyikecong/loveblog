# 恋爱记（Love Journal）

面向情侣的私有化恋爱记录平台：每对情侣独立部署属于自己的实例，记录日记、相册与纪念日，
并通过「一起听」「一起看」「悄悄话」「一起玩」等模块实时互动。

> **English**: Love Journal is a self-hosted private platform for couples — journal, photo
> albums, anniversaries, and real-time interaction (listen together, watch together, private
> chat, mini-games, and more). Tech stack: FastAPI + Vue 3 + PostgreSQL + Redis, with Web and
> Android clients.

## 功能概览

- **记录**：文章 / 日记（富文本、版本历史、共同创作）、相册（图片 / 视频）、碎碎念时间线
- **纪念**：纪念日与倒计时、时间胶囊、心愿单、共同计划与提醒
- **互动小屋**：报备、见面计划（行程段 / 接站提醒 / 伴侣当地时间与勿扰时段）、一起听、一起看、E2EE 悄悄话、心情打卡、每日一问、小游戏（五子棋 / 井字棋 / 黑白棋 / 记忆翻牌 / 连连看 / 你画我猜）、协作画布、情侣账本、生理期关怀、恋爱月报、恋爱足迹
- **社交**：留言板、评论、通知中心、推送、全文搜索
- **隐私与安全**：内容可见性策略（公开 / 仅双方 / 加密）、端到端加密、隐私中心、回收站、审计日志
- **备份与运维**：全量导出与备份恢复、自动备份、系统健康检查、Docker 一键部署

## 客户端与技术栈

- **后端**：FastAPI + SQLAlchemy 2.0 + Alembic，PostgreSQL + Redis
- **前端**：Vue 3 + Vite + Tailwind CSS（主端，`web/`）
- **客户端**：Android（Kotlin + Jetpack Compose，`Android/`，开发中）、iOS（SwiftUI，开发中）
- **部署**：Docker Compose + Nginx；内置 `netease-api` 服务支持「一起听」

## 安装与部署

### 生产环境（Linux，推荐）

在域名已解析到本机、80/443 端口可达的服务器上执行一条命令：

```bash
# Docker 版（推荐）：免 Git、免编译，直接拉取 ghcr.io 预构建镜像
curl -fsSL https://raw.githubusercontent.com/xiangshanyikecong/loveblog/main/install-docker.sh | sudo bash

# 源码版：克隆完整仓库，可在服务器本地构建
curl -fsSL https://raw.githubusercontent.com/xiangshanyikecong/loveblog/main/install.sh | sudo bash
```

脚本会自动完成：安装 Docker → 生成配置与随机密钥 → 申请 SSL 证书 → 部署 → 配置证书自动续期。
重复执行可升级，`.env.production` 与全部数据保留。

**Linux 手动部署**：`cp .env.production.example .env.production` 填写配置后执行 `./deploy.sh`。

**Windows（Docker Desktop）**：复制 `.env.production.example` 为 `.env.production` 并填写，
运行 `powershell -ExecutionPolicy Bypass -File deploy.ps1` 或双击 `deploy.bat`。

完整说明见 [部署指南](./DEPLOYMENT_GUIDE.md)。

### 本地开发

需要 Python 3.11+、Node.js 22+、Docker（用于 PostgreSQL / Redis）。

```bash
# 方式一：Docker Compose 一键启动（postgres + redis + netease + backend + web）
docker compose up --build

# 方式二：手动启动
# 后端（在仓库根目录执行 cd server；Windows 激活命令：.venv\Scripts\Activate.ps1）
cd server
python -m venv .venv && source .venv/bin/activate
pip install -r requirements.lock && cp .env.example .env
uvicorn app.main:app --reload --host 0.0.0.0 --port 8000

# 前端（另开一个终端，在仓库根目录执行 cd web）
cd web
npm install && cp .env.example .env && npm run dev
```

启动后访问：Web `http://localhost:5173`，API `http://localhost:8000`，接口文档 `http://localhost:8000/docs`。

> 一起听 / 一起看 / 悄悄话 / 一起玩等实时功能依赖 Redis；手动启动时需运行 Redis 并在 `server/.env` 中配置 `REDIS_URL`。

## 文档

- [部署指南](./DEPLOYMENT_GUIDE.md)
- [贡献指南](./CONTRIBUTING.md)
- [更新日志](./CHANGELOG.md)
- [Android 客户端说明](./Android/README.md)
- [第三方软件声明](./NOTICE) / [许可证正文](./THIRD_PARTY_LICENSES.md)

## License

本项目采用 **AGPL-3.0-only** 授权，详见 [LICENSE](./LICENSE)。任何使用、修改、分发或通过网络提供服务的行为，均须遵守 AGPL-3.0 条款，包括以相同许可证公开衍生作品的源代码。

> **特别说明**：`netease-api` 模块通过逆向调用网易云音乐非公开接口实现「一起听」功能，在部分司法管辖区属于法律灰色地带，仅供个人学习与研究使用，使用者需自行承担合规责任。详见 [netease-api/NOTICE](./netease-api/NOTICE)。
