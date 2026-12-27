# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Fixed

- CI 供应链门禁修复（自 10 月 1 日起所有分支连红的两个既有失败）：
  - Web job `npm audit --omit=dev` 门禁：axios GHSA-542g-h47m-68v8（HTTP/2
    DoS）与 dompurify GHSA-p98j-92pf-mc4p（DOM XSS）——`npm audit fix`
    范围内升级（axios 1.20.0 / dompurify 3.4.16），审计清零
  - backend 镜像 trivy 门禁：PyJWT 2.13.0 存在 6 个 CVE（含 CRITICAL
    CVE-2026-102268 认证绕过，项目用其签发 JWT 会话）——升级 2.14.0 全部
    修复；urllib3 2.7.0→2.8.0 消除 2 个 HIGH；296 项后端测试通过
    （`test_backup_state_storage` 1 项为本地环境路径差异，CI 上通过，
    与升级无关，已用降级对比验证）
  - netease 镜像 node 依赖：get-uri 传递依赖 basic-ftp 5.3.1 存在 HIGH
    CVE-2026-102990（恶意 Unix 目录列表 DoS）——npm `overrides` 升级至
    6.2.1（该服务仅请求 http(s) URI，ftp 路径不可达，跨 major 覆盖安全）；
    get-uri 与 api 主包加载冒烟通过
  - 依赖升级后重新生成各端第三方声明文件（此前声明落后于 lock 文件，
    本次一并追平：web 383 / server 82 / netease 291）

- Android CI 修复：GitHub-hosted runner 上 `testDebugUnitTest` 自 Kotlin 2.0 /
  KSP 2.0.21-1.0.28 升级起一直报 Plugin [id: 'com.google.devtools.ksp',
  version: '2.0.21-1.0.28'] was not found——`pluginManagement` 把
  maven.aliyun.com 镜像排在 Google / Maven Central / Gradle Plugin Portal
  之前，导致插件标记解析失败；改为官方仓库优先、阿里云镜像仅作兜底（与 main
  对齐），单测、lint 与 assembleDebug 恢复通过
- netease 镜像 node 依赖：jsdom 传递依赖 parse5 7.3.0 存在 HIGH
  CVE-2026-133245（畸形 Unicode 触发的 DoS）——npm `overrides` 升级至
  8.1.1（parse5 8 与 jsdom 24 的树适配接口兼容，仅新增可选钩子；镜像
  Node 22.23.2 支持 require(esm)）；jsdom 解析/序列化与 checktoken
  模块加载冒烟通过
### Added

- iOS 客户端（SwiftUI，里程碑 M0 骨架）：新增 `ios/` 目录（此前 `ios/` 不随仓库分发）。
  包含 `LoveCore` Swift 包（服务端地址归一化——逐条移植 Android `ServerAddress`
  并配 17 个对应用例、Cookie 会话 REST 客户端、FastAPI detail 双形态错误解析、
  宽容 DTO 解码）与应用层（服务器地址配置 + 健康检查探测、登录含 TOTP 两步验证
  与冻结提示、首次初始化 bootstrap、自助找回密码、Keychain 会话持久化、
  401 全局会话失效处理、六 Tab 主框架、品牌设计 tokens 与三语 String Catalog）；
  CI 新增 `.github/workflows/ios.yml`（GitHub Actions macOS runner：
  LoveCore `swift test` + XcodeGen 生成工程 + 模拟器构建与单测）
- iOS 客户端里程碑交付（M1–M6 屏幕层，对齐 Android 核心功能）：
  - 内容：Dashboard、文章（编辑含 ETag / If-Match 并发控制）、相册、纪念日、
    留言板、时间线、搜索、通知中心、评论、时间胶囊、上传管线
  - 小屋：E2EE 悄悄话（PBKDF2 + AES-GCM，与 Web/Android 互通）、心情、报备、
    心愿、每日一问、兑换券、情侣账本、提醒、计划
  - 实时：一起听 / 一起看（WebSocket 同步 + AVPlayer）、五子棋 / 井字棋 /
    黑白棋 / 记忆翻牌 / 连连看、你画我猜、协作画板
  - 关怀与安全：生理期关怀、恋爱足迹、月报年报、客户端加密保险箱、回收站、
    隐私中心、安全中心（TOTP / 登录设备 / 会话管理）
  - LoveCore 增加与服务端 schema 对齐的契约回归测试（listen / games / watch /
    draw / canvas DTO）与返回导航回归 UI 测试；修复一起听 / 一起玩解码契约
    （`event_seq` snake_case 映射、对局快照扁平结构）导致的「服务器响应格式异常」
  - 服务端：dashboard 消息载荷补充 `updated_at` 供 iOS 首页卡片使用
  - 该里程碑交付时尚未实现（随后在同一未发布周期内补齐，见下方条目）：离线
    outbox、桌面小组件；APNs 推送（依赖服务端 APNs provider）仍未实现
- iOS 离线 outbox（M6 收尾，对齐 Android SyncEngine 契约）：
  - LoveCore 新增 `OutboxStore`：写入操作在传输失败（离线 / 超时 / 不可达）时
    以原始 JSON 载荷 + 同一 `Idempotency-Key` 落盘（原子写，崩溃安全），
    FIFO 重放、单项失败不阻塞队列、用户变更永不静默丢弃
  - 覆盖六类写入：报备、心愿创建、心情打卡、留言板、碎碎念、悄悄话
    （聊天载荷在入队前完成 E2EE 封装，重放无需解锁状态）
  - 触发时机：网络恢复（NWPathMonitor）、App 回到前台、入队后立即尝试、
    登录进入主界面；补发成功后按 action 通知打开中的页面刷新
  - LoveAPIClient 新增预编码 body 重放接口；`APIError.isTransport` 判定离线接管条件
- iOS 桌面小组件（M6 收尾）：「在一起天数」WidgetKit 扩展（小 / 中尺寸，三语），
  App Group（`group.com.lovejournal.shared`）镜像 Dashboard 恋爱秒数；时间线按
  恋爱起点周年时刻（而非本地午夜）精确翻转天数，LoveCore `WidgetSnapshot`
  承载计算并配单测
- iOS 工程修复（Xcode 26 工具链 + XcodeGen 2.46 组合下无法构建的四个缺口）：
  显式 `PRODUCT_NAME=$(TARGET_NAME)`（新版构建系统不再隐含，产物名坍缩为空导致
  多命令冲突）、Debug `ONLY_ACTIVE_ARCH`（单架构模拟器测试不再强制链接通用
  二进制）、Debug `ENABLE_TESTABILITY`（`@testable import` 失败）、单测 target
  补 `BUNDLE_LOADER`（宿主符号改为运行时解析）

## [1.0.4-beta.5] - 2026-09-27

### Added

- Android 端到端加密聊天（与 Web 端 `chatCrypto.js` 完全互通）：新增
  `ChatCrypto`（PBKDF2-HMAC-SHA256 210,000 次派生 + AES-GCM-256，标准 base64，
  `java.util.Base64` 纯 JVM 可测），支持设置共享口令、解锁（本地 verifier 校验 +
  服务端 proof 上报）、更换口令（按 `ChatKeyRekeyRequest` 契约同时提交 setup 字段
  与 `new_*` 四字段）；消息发送以 `is_encrypted + iv + ciphertext + algo` 信封
  加密、正文置 null，离线队列入队前完成加密、重放无需再次解锁
- Android 聊天记录搜索：服务端明文搜索 + E2EE 消息本地解密补搜（与 Web 策略一致），
  输入防抖；聊天页新增 E2EE 状态锁形图标（未启用 / 已上锁 / 已解锁三态）
- Android「一起听」我的音乐库：收藏歌曲（红心收藏/取消，状态与 `liked/status` 对齐）、
  自建歌单（创建 / 删除 / 详情 / 移除歌曲，409 重复添加友好提示）、
  「共同播放」把歌单整单投入共同队列（走服务端 `playlists/mine/{pid}/play`）
- Android 账号安全对齐 Web 端：TOTP 两步验证（生成密钥 + 动态码启用 + 恢复码展示 +
  关闭）、登录设备列表与单独登出、忘记密码自助找回（登录页入口，凭
  `BOOTSTRAP_SETUP_TOKEN`）
- Android 新增「那年今日」首页卡片（`memories/on-this-day`）、恋爱月报页年度报告
  区块（`reports/annual`）、隐私中心页（`privacy/summary`：数据可见范围 / 加密状态 /
  导出策略 / 最近隐私事件）、后台存储用量明细与健康检查历史 + 一键自动修复
- 单元测试：新增 `ChatCryptoTest`，含与 Web 端互操作的双向已知答案向量（可解密
  Web 算法输出；固定 IV 下加密结果逐字节等于 Web 算法输出）与 verifier_hash 校验锁定

### Fixed

- Android 大量 422 类接口错误的系统性根因修复：
  - `Json` 未开启 `encodeDefaults`，所有带默认值的请求字段不会上线：
    vault setup/rekey 缺必填 `iterations`、revoke-sessions 的 `confirm`
    恒为 false 等，现已显式发送（已核对服务端 `extra="forbid"` 模型无新增风险）
  - `export/restore(/preflight)` 原 JSON 裸体发送，服务端要求 multipart，
    必然 422 → 改 `@Multipart` 上传
  - `uploads/cleanup` 原 JSON body 被服务端忽略、永远 dry-run → 改 `dry_run`
    查询参数
  - `cottage/mood/today` 查询参数 `mood_date` 服务端不识别（正确参数为 `on`），
    选定日期静默失效 → 已更正
  - `cottage/chat/keys/verify` 服务端返回 204 无响应体，声明实体类会反序列化
    崩溃 → 改 `Response<Unit>`
  - `chat/keys/rekey` 漏掉 `new_salt` / `new_verifier_*` 四个必填字段 → 422
  - 移除重复的 `createMoment` / `removeFcmToken` 声明；画板分享动态补幂等键
- Android E2EE 一致性加固：共享口令启用后拦截明文图片发送（服务端在密钥启用后
  拒绝一切明文消息，含媒体）；加密状态未就绪（冷启动拉取中 / 拉取失败）时阻止
  发送并顺带重试拉取，避免明文入队后被服务端永久拒绝、在同步队列无限重试；
  E2EE 对话框打开前先刷新密钥状态，避免把「已启用」误判为「未启用」
- 三端契约比对工具（`.zcode/compare_api.py`，不入库）：解析器修复 `@SerialName`
  注解字段被跳过的盲区后全量复核，请求/响应字段、查询参数、204 空响应、
  multipart 上传、枚举值大小写全部与 OpenAPI 契约对齐

### Changed

- Android 性能：Coil 图片加载显式配置内存缓存（20%）与 256MB 磁盘缓存上限、
  120ms 淡入，减少长列表大图重复解码掉帧；E2EE 明文按 `mid@iv` 缓存，
  每条密文仅解密一次，避免历史刷新时随消息数线性增长的重复 AES 运算
- 服务端实测：按 Android 真实载荷（含 `encodeDefaults` 全字段语义）对全部新增
  链路做 68 项集成验证全部通过（TOTP 真实动态码全流程 / E2EE 收发与幂等重放 /
  音乐库 CRUD / 设备撤销 / multipart 恢复预检 / 既有端点回归）

## [1.0.4-beta.4] - 2026-09-26

### Fixed

- 生产环境白屏（第二阶段根因）：nginx CSP 的 script-src 未放行 `'unsafe-eval'`，
  而 vue-i18n 运行时需以 `new Function` 编译翻译文案，所有调用 `t()` 的组件
  （初始化向导 / 登录页 / 主界面等）渲染即抛 EvalError，页面只剩不消费 i18n 的
  壳。beta.2 修复 nginx `add_header` 继承问题后 CSP 真正生效，此问题随之暴露，
  与 beta.3 修复的 chunk 循环依赖为两个独立缺陷，叠加导致全新安装必然白屏。
  本次在 CSP 中放行 `'unsafe-eval'`（进入编译器的文案全部来自仓库内静态 JSON，
  无用户输入，信任面收敛于应用自身产物）；正规替代方案（vue-i18n v11 +
  unplugin-vue-i18n 构建期预编译）因 v9 运行时与 v11 预编译产物不兼容暂缓，
  后续升级说明见 `nginx/snippets/security-headers.conf` 注释
- 修复 zh-CN `notifications.desc` 文案中的字面量 `@` 被当作 linked-message
  语法导致编译失败（历史遗留：通知页描述在运行时一直渲染失败），转义为
  `{'@'}` 字面量语法

## [1.0.4-beta.3] - 2026-09-26

### Added

- Android 客户端功能补全（对齐 Web 端能力，消除 README 宣称但未接线的缺口）：
  - 时间线：动态支持多图发布与图片预览、评论树（含回复），新增「回忆」页签
    （`timelineMemories` 往年今日）
  - 悄悄话：支持发送图片消息（与 Web 一致走 `uploads/checkin` 压缩上传），
    按类型渲染图片 / 贴纸 / 语音消息，图片全屏预览
  - 留言板：自己的留言支持编辑（PATCH 仅提交变更字段）、删除（进回收站）、
    版本历史查看与一键回滚
  - 情侣账本 / 生理期关怀 / 小屋提醒：补齐条目编辑（PATCH）
  - 离线队列：报备签到、心愿单创建支持离线暂存与自动重放（Idempotency-Key 幂等）
  - 首次初始化：App 内 bootstrap 引导页（初始化令牌 + 站点名 + 恋爱起始日），
    登录后可为另一半开通账号（register）；设置页支持头像上传
- Android 单元测试：服务器地址归一化（直连 / 反代两种部署形态）、保险箱加密
  原语（PBKDF2 + AES-GCM 往返、错误口令、篡改拒绝）；`VaultCrypto` 迁移至
  `java.util.Base64`（minSdk 26 原生支持）使加密路径可在 JVM 单测

### Fixed

- Web 端生产构建白屏（所有用户必现，页面无任何界面）：v1.0.4-beta.2 的 Vite
  函数式分包将 axios 单独拆为 `vendor-http` chunk，rolldown 把共享模块辅助函数
  提升进 `api` chunk，形成 `api ↔ vendor-http` 循环依赖；`api` chunk 加载途中
  拉起 `vendor-http`，其顶层调用尚未初始化的导入绑定抛
  `TypeError: e is not a function`，Vue 应用无法挂载。取消 axios 单独分包
  （跟随 api chunk，约 17KB gzip），重建后全量 chunk 依赖图经脚本校验为无环，
  页面恢复正常渲染
- `install.sh` 一键安装补齐 nginx snippets 安全头片段，修复全新安装时 nginx
  因缺少引用的配置片段而启动失败

## [1.0.4-beta.2] - 2026-09-13

### Added

- 缩略图生成与使用：后端 `media.py` 新增 400px 缩略图生成并落盘（`thumbnail_url`），
  三端时间轴与相册优先加载缩略图，仅预览原图时回退；Web 端新增客户端压缩
  （1600px 降采样 + JPEG 85%），多图上传改并行
- CI 生产镜像安全门禁：trivy 扫描（HIGH/CRITICAL 且已有修复版本的漏洞使构建
  失败，`ignore-unfixed` 避免无补丁披露长期阻塞）+ 每镜像 CycloneDX SBOM
  作为 workflow artifact 留存，便于供应链审计
- `install.sh` — 部署完成后在 SSH 窗口显示一次初始化令牌，方便用户记录

### Changed

- 事件循环阻塞优化：`auto_backup_loop` / `health_monitor` / 游戏与画板同步落盘
  改用 `asyncio.to_thread`；`auto_pause` Redis 锁自旋改为异步等待
- 通知链路：`after_commit` 投递改为后台线程队列异步发送（SMTP/WebPush/FCM），
  保留重试；notifications 增加 created_at 与 dedupe 复合索引迁移
- 数据库与查询：articles 列表 `joinedload` 消除 N+1；articles/albums/events/
  messages 接口分页；搜索改 SQL 层 ILIKE + pg_trgm 预筛；dashboard/月报/年报
  聚合接入 Redis 缓存；连接池增加 `pool_recycle`/`statement_timeout`
- 部署安全：nginx 修复 `add_header` 继承问题（所有 HTML 页面正确应用 CSP/HSTS）、
  启用 `proxy_cache`；compose 增加日志轮转与资源限制防 OOM；netease-api 改
  非 root 运行；TLS 私钥权限收紧为 600
- 三端一致性：创建内容默认可见性统一为 PartnersOnly；一起听移除 REST 轮询仅
  保留 WS 通信（REST 兜底加载增加 `event_seq` 防回退）；Vite 函数式分包、
  语言包按需懒加载；Android 消息增量同步（`updated_after` 游标 + 24h 全量对账）
- 生产镜像供应链安全（修复 CI trivy 门禁失败，共清除 64 个已修复漏洞）：
  - 基础镜像升级：python 3.12.10→3.12.14-slim-bookworm、node 20.19.4→20.20 /
    22.14.0→22.23.2-alpine3.24、nginx 1.27.4→1.30.4-alpine3.24，三个 Dockerfile
    构建时刷新 OS 安全补丁（apt/apk upgrade），镜像安全不再依赖官方镜像重建节奏
  - Python 依赖：aiohttp 3.14.3、cryptography 50.0.1、Pillow 12.3.0（lock 与
    notices 同步）
  - NetEase 助手：`npm audit fix` 清除 axios（10 个 HIGH）与 ip-address（3 个
    HIGH，SSRF 绕过）；运行时镜像移除 node 捆绑的 npm 及其依赖树
    （tar/pacote/sigstore 等共 11 个 HIGH/CRITICAL），依赖安装在独立构建阶段
    完成，运行只需 node 本体

### Fixed

- `install.sh` — 华为 HCE / openEuler 安装 Docker 后守护进程不会自启，导致
  误报权限不足
- `docker-compose.prod.yml` — `pids_limit` 迁移至 `deploy.resources.limits.pids`
  （新版 compose 校验失败）
- CI — trivy-action 版本引用补齐 `v` 前缀并升级至 v0.36.0（v0.34.2 及更早
  版本受 CVE-2026-33634 供应链攻击影响）
- Android — 修复 5 处 Kotlin 编译错误与 `btn_clear` 重复资源

## [1.0.4-beta] - 2026-09-12

### Added

- 一起听 · 歌曲收藏「我喜欢」（`listen_liked_tracks` 表）：播放卡片 / 迷你播放器 /
  搜索结果均可一键红心收藏，音乐库面板按用户隔离展示，支持批量状态查询与整单播放
- 一起听 · 情侣自建歌单「我们的歌单」（`listen_playlists` / `listen_playlist_tracks`
  表）：双方共同创建、编辑、加歌/删歌（重复加歌返回 409），支持「播放整个歌单」
  一键全部入队并实时同步到在线伴侣的播放器
- 「回到那一天」回忆推送（`memory_push_log` 表幂等去重）：后台调度器每日扫描
  往年今日的日记 / 相册 / 听歌记录，生成站内通知并走现有 Web Push / FCM 外发；
  新增小屋回忆页按年分组展示，可直达对应日记与相册
- 年度报告 `GET /v1/reports/annual`：聚合全年 9 项情侣数据（日记 / 相册 / 照片 /
  报备 / 悄悄话 / 听歌数与分钟数 / 胶囊 / 完成心愿）、12 个月活动分布、最常一起听
  Top10 与中文亮点总结；前端报告页含「在一起第 N 天」与每月足迹柱状图
- 两步验证（2FA）：TOTP（RFC 6238，纯标准库实现，零新增依赖）——
  `POST /v1/auth/totp/setup|enable|disable|GET status`；开启后登录需输入验证器
  动态码，登录接口缺失验证码时返回 401 `totp_required` 供前端切换验证步骤；
  每次开启发放 8 个一次性恢复码（仅哈希存储），验证器丢失时每码可用一次
- 登录设备管理（`login_devices` 表）：每次成功登录自动记录设备指纹 / 名称 / IP；
  `GET|DELETE /v1/auth/devices` 列表与撤销，移除设备即提升会话版本号强制
  所有设备重新登录；操作写入审计日志
- 存储空间统计 `GET /v1/storage/usage`：磁盘用量（psutil）、上传文件分目录统计
  （遍历上限 50000 文件）、PostgreSQL 数据库大小；管理后台新增存储面板
- 前端：小屋新增「回到那一天」「年度报告」「安全中心」入口卡片；
  「加入歌单」浮层组件在搜索结果与音乐库间复用
- `server/conftest.py` — 后端测试统一兜底 `DATABASE_URL`（此前测试依赖
  shell 环境残留变量，无法单独运行任意测试文件）

## [1.0.3] - 2026-09-12

### Added

- 未登录密码找回（自部署应急恢复）：登录页新增「忘记密码？」入口，输入
  用户名、新密码和部署时生成的 `BOOTSTRAP_SETUP_TOKEN` 即可重置任意
  伴侣账号密码；重置会吊销该账号全部会话并解除登录冻结。接口限流
  3 次/分钟，访客账号不支持此方式（由伴侣账号在后台管理），操作写入审计日志

### Fixed

- `install.sh` / `install-docker.sh` — 华为 HCE / openEuler 自动安装 Docker
  支持：`get.docker.com` 不支持这两类发行版，改用 docker-ce 官方 EL 仓库
  （华为云镜像源），已在 HCE 2.0 实测通过
- `deploy.sh` — 修正证书续期 cron 幂等检查跨引号匹配失败导致的重复安装
  （每次部署都会重复追加一条续期定时任务）

## [1.0.2] - 2026-09-11

### Added

- GHCR 预构建镜像发布：
  - `.github/workflows/docker-publish.yml` — 推送 `v*` 标签时由 GitHub Actions
    多架构（amd64/arm64）构建 backend/web/netease 并发布到 ghcr.io（公开包）
  - 部署默认直接拉取预构建镜像，不再在用户服务器上构建；`deploy.sh --build`
    / `deploy.ps1 -Build` 保留服务器本地构建选项，拉取失败时自动回退
  - `.env.production.example` 新增 `IMAGE_TAG`（默认 `latest`，可固定版本）
- `install.sh` — 一键安装脚本：一条命令完成「安装 Docker（如缺失）→ 拉取代码 →
  生成 `.env.production`（随机密码/密钥）→ 部署」，并接入 `deploy.sh` 的自动 SSL 能力
- `install-docker.sh` — Docker 版一键安装：免 Git，仅下载运行所需文件
  （compose / deploy.sh / nginx 配置），直接拉取 ghcr.io 预构建镜像部署；
  重复执行等于更新部署（数据与配置均保留）；下载失败时降级使用本地已有文件
- SSL 证书自动申请与续期（`deploy.sh`）：
  - 缺证书时自动用 certbot 容器向 Let's Encrypt 申请并安装到 `nginx/ssl/`
  - 证书剩余不足 30 天时自动续期（webroot 零停机优先，失败回退 standalone）
  - 新增 `--renew-ssl` 参数供定时任务调用；首次部署自动安装每周续期 cron
  - 新增 `ACME_EMAIL` / `ACME_SERVER` 环境变量（见 `.env.production.example`）

### Changed

- `nginx/conf.d/love-journal.conf` — 80 端口开放 `/.well-known/acme-challenge/`
  供 certbot webroot 方式申请/续期
- `docker-compose.prod.yml` — nginx 挂载 `nginx/ssl-challenge` 作为 ACME 挑战目录；
  生产 Redis 启用 AOF 持久化（`--appendonly yes`），硬重启最多丢约 1 秒写入，
  避免默认 RDB 快照间隔导致网易云登录 Cookie 等数据在异常重启后丢失
- `DEPLOYMENT_GUIDE.md` / `DEPLOYMENT_CHECKLIST.md` — SSL 章节改为自动申请/续期说明

### Fixed

- Dockerfile arm64 构建：构建阶段固定原生平台（`--platform=$BUILDPLATFORM`），
  修复 QEMU 模拟下 node 触发 SIGILL 崩溃
- 迁移链多处 PostgreSQL 兼容性缺陷（此前任何全新服务器部署都会在后端启动
  迁移时崩溃，CI 使用 SQLite 未覆盖）：
  - `20260501_1400` 文章/相册可见性迁移的枚举值大小写错误与 text→enum
    缺失显式转型
  - `20260614_0000` / `20260619_1000` / `20260718_1500` / `20260718_1600`
    Boolean 列 `server_default` 使用裸整数（PostgreSQL 要求 `false`）

## [1.0.1] - 2026-07-30

### Added

- `.github/workflows/ci.yml` — automated CI for server tests, web tests, and linting
- `SECURITY.md` — vulnerability reporting policy (GitHub Private Advisories)
- `CONTRIBUTING.md` — development workflow and Conventional Commits conventions
- `web/eslint.config.js` and `web/.prettierrc.json` - JS/Vue lint and format configs
- English summary section in `README.md`
- Project metadata (`license`, `repository`, `author`, `bugs`) in `web/package.json` and `netease-api/package.json`

### Changed

- `docs/README.md` — removed stale reference to `.kiro/specs/` (not included in the public repo)
- `README.md` — marked iOS client as not open-sourced to match the `.gitignore` policy

## [1.0.0] - 2026-07-25

First public open-source release.

### Core Platform

- **Articles / Diary**: Vditor rich-text editor, draft auto-save, encrypted content,
  co-creation (`partner_can_edit`, `is_co_created`), optimistic concurrency with
  `If-Match`/`ETag` conflict resolution, content version history with rollback
- **Albums**: image/video media, encrypted albums and media items, private albums
- **Events / Timeline**: countdown and anniversary types, yearly repeats, visibility
  policy, `next_occurrence_days` computation
- **Messages**: visitor and authenticated user posting, public toggle, soft delete
- **Time Capsules**: scheduled unlock with `open_at`
- **Moments**:图文记录 unified into timeline, search, export, and recycle bin
- **Comments**: threaded (楼中楼) across articles, albums, and other content

### Cottage (Interaction Hub)

- **Check-in (报备)**: location reporting with privacy-first design (only city text persisted,
  raw IP/lat-lng never stored)
- **Listen Together (一起听)**: NetEase Cloud Music sync playback via WebSocket, search,
  daily recommendations, lyrics, queue management, play-progress sync, auto-pause
- **Watch Together (一起看)**: shared video library with poster wall, sync playback for
  local uploads and direct links (`.mp4` / `.m3u8`)
- **Whisper Chat (悄悄话)**: private two-person chat with text/images/stickers, optional
  AES-GCM end-to-end encryption with shared client key, no plaintext fallback
- **Mood Check-in**: daily mood recording with emotion calendar
- **Wishlist**: shared to-do list with completion toggle
- **Daily Question**: blind-answer reveal mechanism
- **Shared Plans / Reminders**: `/v1/cottage/plans`, `/v1/cottage/reminders`
- **Games (一起玩)**: Gomoku, Tic-Tac-Toe, Reversi, Memory, LinkLink, Draw-and-Guess —
  real-time WebSocket gameplay with persistent match records and cross-game stats aggregation

### Social & Discovery

- Notification center with read state and reminder types
- Full-text search across articles, albums, events, moments
- Unified visibility policy: `Public / PartnersOnly / Encrypted`

### Admin & Management

- Dual-role accounts (`PartnerA` / `PartnerB` / `Visitor`) with ban and permission controls
- JWT + session version, login failure lockout, last-login IP/time tracking
- Audit logs for key operations
- Privacy center with local recovery packages and recent privacy operations
- Recycle bin with soft-delete recovery
- Export/Backup v6 (full ZIP: `data.json` + Markdown + `uploads/`), scheduled auto-backup,
  idempotent restore for v1–v6 archives
- Site settings (love start date, base path)
- System health check with 0–100 scoring, component status, optimization recommendations,
  24h trend history, alert + auto-remediation

### Security

- JWT + HttpOnly Secure SameSite=strict cookies; token never exposed to client JS
- Rate limiting (global per-IP + stricter on sensitive routes)
- Key separation: `JWT_SECRET_KEY` vs `COOKIE_VAULT_KEY` (Fernet-encrypted NetEase cookies in Redis)
- E2EE vault: PBKDF2-SHA256 (210k iterations) + AES-GCM-256, keys never leave browser (`extractable=false`)
- Startup self-check: refuses default/weak secrets in production
- Nginx TLS-only with HSTS, `$uri`-based logging (no query-string secrets in logs)

### Clients

- **Web**: Vue 3 + Vite + Tailwind CSS + Vue Router (primary client)
- **Android**: Kotlin + Jetpack Compose — full REST + WebSocket parity, offline-first with
  WorkManager sync, FCM push, Glance widget, camera/gallery upload, client-side encrypted vault
- **iOS**: SwiftUI client (not open-sourced in this repository)

### Infrastructure

- Docker Compose for development (`docker-compose.yml`) and production (`docker-compose.prod.yml`)
- PostgreSQL 16 + Redis 7 + Nginx + NeteaseCloudMusicApiEnhanced
- Alembic migrations (38 schema versions)
- Third-party notices for all four client tiers (Android 160 pkgs, Web 201 pkgs, Python 82 pkgs, Node 246 pkgs)
