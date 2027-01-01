# 检查更新与一键升级功能设计（服务端 + Web 部署实例）

状态：设计已定稿，核心闭环已实现。
适用范围：Docker 生产部署实例（backend / web / netease 三镜像）与 Web 管理后台。
不在范围：Android / iOS / 鸿蒙客户端的 APK 自更新（各端版本上报走各自的通道，另议）。

## 1. 现状缺口（取证）

版本号目前散落四处且互相不一致，且没有任何一处被"消费"：

| 位置 | 设计时取值 | 是否被读取 |
| --- | --- | --- |
| `VERSION`（根） | `1.0.4-beta.5` | 否，全仓无引用 |
| `web/package.json:3` | `1.0.4-beta.4` | 仅 npm 元数据 |
| `README.md:7` | `1.0.4-beta.4` | 文档文本 |
| `Android/app/build.gradle.kts:20-21` | `1.0.0` / `1` | 仅 `BuildConfig` |

> 上表是本设计动工时的快照。四处漂移已由 §8 收口：`VERSION` 是唯一权威来源，
> `web/package.json` 随发布对齐，`README.md` 中的版本文本已删除，Android 端仍按
> 自身 `versionName` 节奏走（本功能不覆盖客户端）。

其它事实：

- `server/app/schemas/health.py:21-24` 的 `/health` 响应只有 app/database/redis，不含版本；`server/app/core/config.py:21` 无版本字段。
- `server/app/api/v1/export.py:117,1521-1524` 的 `BACKUP_SCHEMA_VERSION` / `SUPPORTED_VERSIONS` 是"备份格式协商"，与软件版本无关，但证明仓库接受"服务端持有版本常量"这一做法。
- 真正的升级只存在于 `deploy.sh --update`（L63-165 同步源码 → L529 拉镜像 → L573 pg_dump 备份 → L625 `up -d` → L632 nginx reload → 失败 L604 回滚）。没有任何 UI/接口能触发或观察它。
- `.github/workflows/docker-publish.yml` 由 `v*` tag 触发推 GHCR，**没有 GitHub Release**，因此没有 changelog 与产物页可查。
- 实测确认（2027-01-01）：`GET /repos/xiangshanyikecong/loveblog/releases` 返回 200 + 空数组，即上游尚未发布过任何 Release。所以"查不到新版本"不是网络故障而是源头为空——这决定了 §8 第 1 条必须与查询链路一起做，否则功能上线也只会一直显示空。

**结论**：功能缺口是「单一版本源 → 上游版本查询 → 后台展示 → 受控执行 → 跨重启观察结果」这条链，其中只有第 4 环的底层能力（deploy.sh）已经存在，可以直接复用而不是重写。

## 2. 关键约束：后端容器执行不了升级

`docker-compose.prod.yml:109-126` 把 backend 钉成非 root（uid 10001）、`read_only: true`、`cap_drop: ALL`、无 docker socket、无仓库源码挂载。也就是说**后端进程在架构上不具备升级自己的能力**，任何"在 FastAPI handler 里 `subprocess.run(deploy.sh)`"的想法都与现有加固直接冲突。

因此一键升级必须由一个**独立特权组件**执行，后端只做编排与展示。三种可选形态：

1. 特权 updater 容器（挂载 docker.sock + 仓库目录），后端在内网带令牌调用它。
2. 宿主机 systemd 服务，后端经 host-gateway 调用。
3. 后端写"待更新"标记，宿主机 cron 轮询执行。

选 1：与现有 compose 部署模型一致、一条命令即可启用、无需宿主 systemd 单元；(3) 作为 updater 不可达时的兜底说明保留在文档与页面上（用户仍可直接跑 `./deploy.sh --update --tag X`，页面按当前目标版本给出可直接复制的完整命令）。

**updater 必须独立于主 compose 项目**：主项目用 `up -d --remove-orphans`（`deploy.sh:625`），若 updater 是主项目里的服务，升级过程中它会被重建，任务当场夭折；即使用 `profiles` 隔离，`--remove-orphans` 仍会把带 profile 的运行中容器判为孤儿删掉。故 updater 用**独立的 compose 文件 + 独立项目名**（`docker-compose.updater.yml`，项目名 `love-updater`），以 external network 方式加入 `loveblog_love-network`。

## 3. 架构与数据流

```
Vue 后台 /admin/update
      │  cookie/JWT（同其它 v1 接口，不新增公开面）
      ▼
backend  /api/v1/system/update/*
      │  ├─ 读 Redis：latest release 缓存、当前任务记录、检查节流锁
      │  ├─ 读 GitHub Releases API（6h 缓存 / 5min 最小间隔 / 可关）
      │  └─ Bearer UPDATER_TOKEN ──► updater (love-updater 容器, 仅内网)
      │                                  │  固定 argv，无 shell 插值
      │                                  ▼
      │                            bash ./deploy.sh --update --tag X
      │                              （同步源码 → 拉镜像 → pg_dump → up -d
      │                                → 健康检查 → 失败自动回滚镜像）
      └─ 轮询 GET state：backend 重启后按 task_id 向 updater 取回进度与日志尾
```

后端会在升级过程中被重启（这是升级的定义），所以任务状态**不能只放内存**：任务记录写 Redis（`update:task:current`，TTL 7 天，Redis 不可用时降级为进程内字典），进度与日志由 updater 持有并通过 `GET /v1/tasks/{id}` 提供。后端重启后用 Redis 里的 `task_id` 找回同一条任务即可续上。

## 4. 版本单一来源

- `VERSION`（根）为唯一权威；`web/package.json` 与 `README.md` 不再手改，CI 校验一致性。
- 新增 `server/app/core/version.py`，解析顺序：环境变量 `APP_VERSION` → 从包目录向上找仓库 `VERSION` → `unknown`。
  - GHCR 预构建镜像：`.github/workflows/docker-publish.yml` 以 `--build-arg APP_VERSION=<tag>` 注入 → 运行时即真实版本。
  - 服务器本地构建（`deploy.sh --build`）与 `latest` 标签：取不到 tag，显示 `latest`/`unknown`，UI 明示"当前镜像版本未标注"。
  - 本地开发：向上找到仓库 `VERSION`，与仓库一致。
- `web/Dockerfile.prod` 同理注入 `VITE_APP_VERSION`，构建期 define 到前端常量，用于兜底显示。

## 5. 接口契约

全部挂在 `/v1` 前缀下（`server/app/api/router.py`），需登录且为 partner 角色；**不新增免鉴权端点**——把精确版本号 + git sha 暴露给匿名访问者是纯泄露。nginx 现有 `/api/`（`nginx/conf.d/love-journal.conf:161-163` 去前缀反代）已覆盖，无需改 nginx。

### `GET /api/v1/system/update/state`

```jsonc
{
  "current_version": "1.0.4-beta.5",
  "version_source": "env",            // env | file | unknown
  "check_enabled": true,
  "include_prereleases": true,
  "second_factor": "totp",            // totp | password —— 当前账号执行升级需要哪种二次因子
  "updater_available": false,         // 是否具备一键升级能力
  "updater_reason": "not_configured", // not_configured | unreachable | null
  "latest": {                         // null = 从未成功检查过
    "version": "1.0.5",
    "prerelease": false,
    "name": "v1.0.5",
    "published_at": "2027-01-02T10:00:00Z",
    "html_url": "https://github.com/…/releases/tag/v1.0.5",
    "notes": "……CHANGELOG 摘录，截断到 4000 字符……",
    "assets": [{"name": "loveblog-source.tar.gz", "size": 1234}]
  },
  "update_available": true,
  "check_status": "ok",               // ok | unreachable | disabled | throttled | invalid_repo
  "check_error": null,
  "last_checked_at": "2027-01-01T12:00:00Z",
  "next_check_after_seconds": 210,
  "task": {                           // null = 无任务记录
    "task_id": "upd-20270101-120000-ab12cd",
    "action": "apply",               // apply | redeploy
    "target_version": "1.0.5",
    "state": "running",              // queued | running | succeeded | failed | aborted
    "started_at": 1767268800.0,      // epoch 秒（后端本地记录）
    "updated_at": "2027-01-01T12:03:11Z",  // updater 上报的 ISO 时间
    "exit_code": null,
    "message": "拉取预构建镜像（ghcr.io）…",
    "log_tail": ["…", "…"],
    "started_by": "小爱"
  }
}
```

`log_tail` 由 updater 提供，后端截断到 200 行 / 64 KiB。**日志只回传给已登录 partner**，deploy.sh 输出含宿主机路径，不进任何公开面。

### `POST /api/v1/system/update/check`

body `{ "force": true }`。命中节流返回 429 + `next_check_after_seconds`；上游不可达仍返回 200，`check_status="unreachable"` 且**保留上一次已知的 latest**（stale-on-error，避免网络抖动把"有新版本"信息抹掉）。

### `POST /api/v1/system/update/apply`

body `{ "action": "apply" | "redeploy", "target_version": "1.0.5", "password?": "…", "totp?": "123456" }`

- `apply` = 升级到指定版本（`deploy.sh --update --tag X`）；`redeploy` = 只重建容器不变更镜像（`deploy.sh --no-pull`），对应部署指南「只改配置、不升级版本」。
- 成功 202 `{task_id, state: "queued"}`，接口**立即返回**，不阻塞等待升级完成（期间后端会被重启）。
- 错误：`403 second_factor_required` / `403 second_factor_invalid`、`400 invalid_target`、`409 update_in_progress`、`409 updater_not_configured`、`503 updater_unreachable`。
- 限流 `2/minute`，成功与失败都写审计（`system.update.apply`，detail 含 target/action/结果）。

### 强鉴权（"二次确认"到底确认什么）

一键升级等价于在服务器上执行部署，威胁模型是"已登录会话被盗 / CSRF / 双击误触"，所以口令层之外再加一层：

1. 身份：`get_current_user` + `ensure_partner`（仅 partner_a/partner_b，访客不可见）。
2. 二次因子：账号已开启 TOTP → 必须给 `totp`（含恢复码，复用 `app.api.v1.totp._verify_second_factor`）；未开启 → 必须给 `password`。与 GitHub/宝塔等"敏感操作重新验证"同构。
3. 目标版本由服务端校验：只接受"缓存里真实存在的 release 版本"或 `redeploy`，请求里的任意字符串**永不**进入 argv。
4. 单飞：Redis `SET NX` 锁 + updater 自身锁文件，两层拒并发。
5. 审计：谁、何时、请求升到哪个版本、请求侧结果如何（二次验证是否通过、被接受还是被拒及原因），进 `audit_logs`（后台安全日志页可见）。**部署的终态不写审计**：后端在这次升级里必然会被重启，不能指望自己有机会补一条成功/失败记录；终态的唯一权威来源是 updater 状态文件与 `run.sh tasklog` 里那份 `deploy.sh` 输出。

## 6. updater 容器（`tools/updater/`）

- 纯标准库 HTTP 服务（`ThreadingHTTPServer`），无第三方依赖 → 无新增供应链面；镜像 = `alpine` + `docker-cli` + `docker-compose-plugin` + `git` + `curl` + `rsync` + `tar` + `openssl` + `bash` + `python3`。`openssl` 是隐式依赖而非可选便利：`deploy.sh` 用 `command -v openssl` 判断能否核对证书有效期，缺它会对「还剩 30 天以上」的手动证书直接跳过检查进入 certbot 续期。镜像在构建期用 `command -v` 逐个断言这些工具存在，缺任何一个都在出镜像时失败。
- **不发布任何宿主端口**，只挂在 `loveblog_love-network` 内网；每个请求校验 `Authorization: Bearer $UPDATER_TOKEN`（`hmac.compare_digest` 常量时间比较），未配置令牌则拒绝启动。
- 只接受两个动作，构造**固定 argv 列表**（`subprocess.Popen(list, cwd=REPO, start_new_session=True)`，绝不用 `shell=True`、绝不拼接字符串）：
  - `apply` → `["bash", "./deploy.sh", "--update", "--tag", <校验过的版本>]`
  - `redeploy` → `["bash", "./deploy.sh", "--no-pull"]`
  - 版本先过 `^[0-9][0-9A-Za-z.-]{0,39}$`，不匹配即 400。字符集里刻意不放 `+`：Docker
    镜像标签不接受 semver build 元数据，`1.0.5+build.9` 会在 `docker pull` 阶段才失败，
    与其让升级跑到一半崩，不如在入口就判非法。
- 收到请求即 fork 子进程 + 立刻 202：响应先落网络，随后后端被重启也不影响任务与状态可读。
- 状态文件写在自己的卷上（原子 tmp+rename）。进程重启后若发现 `running` 残留 → 判 `aborted`（deploy.sh 自身的镜像回滚负责恢复服务）。
- 状态卷写不进去（只读、磁盘满、被别的过程占住）不能让 sidecar 变得「说不出话」：监控线程吞掉周期性写入的 `OSError` 继续跑（它是唯一归还单飞位的线程），终态写失败则按 `task_id` 在进程内留一份可查的终态、后台按 id 读到的就是它，同时起一条有界退避的重试线程补写，管理员每次刷新页面也会顺带再试一次。否则磁盘上那条记录会永远停在 `running`，只能重启容器让启动对账把它改判 `aborted` 才能继续操作。
- 「已中断」(`aborted`) 有两条互不相同的判定路径，都不看最后一次输出时间：
  - **updater 侧的启动对账**（`_reconcile_leftovers`，`tools/updater/updater.py:326`）：sidecar 进程一启动就把状态卷里所有仍写着 `running` 的记录**立刻**改判 `aborted`，没有 30 分钟门槛——进程都没了，那条记录必然在说谎。后端读到 `aborted` 就照直显示，不再自行推断。
  - **后端侧的兜底**（`update_agent.resolve_task()`，`server/app/services/update_agent.py:460`）：updater 已经不再返回该任务记录（404）**且**距 `started_at` 超过 `TASK_ABANDON_AFTER_SECONDS`（默认 30 分钟）才判 `aborted`。记录缺失本身不能证明 sidecar 重启过，重启只是可能的原因之一（状态卷被清空、换过卷同样会这样），所以给用户的文案写的是「可能已重启」。
  - 反过来：只要 updater 仍在回答 `running`，任务就一直是 `running`；updater 侧也不做 kill（避免半路砍掉 compose），因此卡住的部署不会被自动终止，只能从 `tasklog` 里看出来。

## 7. 上游版本源

- `GET https://api.github.com/repos/{UPDATE_REPO_SLUG}/releases?per_page=10`，可选 `UPDATE_GITHUB_TOKEN` 提额（匿名仅 60 次/小时/IP）。
- 选择策略：按 `published_at` 与语义化版本取最新可用 release；`UPDATE_INCLUDE_PRERELEASES=true`（默认，因为本项目正以 `-beta.N` 节奏发版，隐藏预发布等于永不提示）。比较用 `packaging.version`（已在 `server/requirements.lock:51`，不新增依赖）。
- 缓存与节流：Redis `update:latest` TTL 6h；强制检查最小间隔 300s；后台任务每 6h 自动查一次（挂到 `main.py:738` 的 `background_tasks`）。Redis 不可用时退化为进程内缓存，功能不炸。
- 失败语义：网络/解析失败只记 `check_status`/`check_error`，**不影响站点任何其它功能**；`UPDATE_CHECK_ENABLED=false` 可完全关闭外联（内网/离线部署）。
- Release 正文按纯文本渲染（`{{ }}` 插值，不用 `v-html`），避免把 GitHub 侧 markdown 变成 XSS 注入点。

## 8. 同时补掉的三处根因（本轮已实现）

1. **GitHub Release 缺失**：`deploy.sh --update` 拉的是分支 HEAD tarball，既无版本语义也无 changelog；且仓库此前没有任何创建 Release 的工作流，Releases API 恒为空，"最新版本"根本无从查起。已新增 `.github/workflows/release.yml`：`v*` tag 触发，先校验 `VERSION` 与 tag 一致（不一致直接失败，避免"Release 说 1.0.5、镜像说 1.0.4"），再从 `CHANGELOG.md` 摘对应小节作为正文建 Release（带 `-` 的版本自动标 prerelease）。只引用 `actions/checkout`（SHA 固定）+ runner 自带 `gh`，不引入第三方 Action。
2. **`deploy.sh` 只能跟主干，不能定版**：`--update` 同步 main/master，且 `.env.production.example` 的 `IMAGE_TAG=latest` 使每次部署都可能顺带漂到最新版（部署指南已把这列为风险）。已新增 `--tag <版本>`：源码按 tag 同步（git `checkout v<ver>` / `archive/refs/tags/v<ver>.tar.gz`），并导出且回写 `IMAGE_TAG=<ver>`，让源码与镜像同版本、后续 `--no-pull` 不再漂回 latest。回写只替换 `IMAGE_TAG=` 那一行（其余逐行原样保留，凭据行的值一律不动，遵循既有"保留原始值"约定），改前先存 `.env.production.bak.<时间戳>`；版本号在进入 git/docker/argv 之前先过同一条字符集校验。

3. **`deploy.sh` 自更新会把自己覆盖掉**：bash 边读边执行，源码同步把脚本正文换掉后，剩余部分仍按旧字节偏移读取。`rsync` 是改名替换（旧 inode 仍打开，安全）；没有 rsync 时回退的 `cp -a` 原地截断重写同一个 inode，脚本变短即错位。一键升级正是无人值守跑这条路径，因此凡是 `--update` 的运行先把脚本复制成临时副本、由副本继续执行（`LOVE_DEPLOY_REEXEC` 防二次分阶段，`LOVE_REPO_DIR` 把真实仓库目录传回 `SCRIPT_DIR`，cron 写入的 `$SCRIPT_DIR/deploy.sh` 仍指向仓库内文件）；复制失败只警告、不阻断部署。

配套：`docker-publish.yml` 新增"计算版本号"步骤，把 tag 对应的版本经 `APP_VERSION` 构建参数烤进后端镜像（非 tag 触发写 `unknown`，绝不用 `latest` 冒充版本号）。至此版本链路闭合：`VERSION` → Release + 镜像标签 → 运行时 `APP_VERSION` → 后台比对。

## 9. 前端

`/admin/update` 新页（`web/src/views/AdminUpdateView.vue`，沿用 `glass-card section-block` 与 `showMessage`/`parseError` 约定）：当前版本、最新发布版本与更新说明、检查更新按钮、升级/仅重建按钮 + 二次因子输入、任务进度与日志尾、以及 updater 未启用时的手动命令提示（按目标版本生成 `./deploy.sh --update --tag <版本>`）。

轮询要容忍"后端正在重启"：请求失败不报错、按 2s→10s 退避继续；重连后若 `current_version` 已等于任务目标版本则判成功（`started_at` 是 epoch 秒、`updated_at` 是 ISO 串，两种都要能吃，否则时间一律显示 1970）。i18n 三语（zh-CN/en-US/ja-JP）按行插入 `adminUpdate` 节点，不整文件重写。

版本卡片区分三种空态，因为它们的处置动作完全不同：未登录/请求失败（`loadFailed`）、查询失败（`check_status != ok`，给 `checkUnreachable` 等原因且**不给"有新版本/已是最新"徽标**——缓存结果不能当结论播报）、以及查询成功但上游没有 Release（`check_status == ok` 且 `latest` 为空，提示"上游还没发布过版本，推 v* 标签后由 Actions 自动创建"）。最后一种是新仓库的默认状态，写成"再查一次"只会让人白跑。

## 10. 验收

已跑通：

- 后端 `server/tests/test_system_update_api.py`（32 项，全部通过）：版本解析与预发布序、tag 字符集守卫、state 契约、visitor 403/未登录 401、节流 429、stale-on-error 保留已知版本、**成功但确实无发布时清除长期副本且不再推荐升级**（同时确认失败条目仍回落到最后已知发布）、二次因子缺失/口令错误 403、目标版本与服务端缓存不一致 400、无 release 信息 400、updater 未配置 409 且**失败路径必须释放单飞锁**、并发 409、成功 202 + 审计日志、`redeploy` 不要求目标版本、请求体多余字段 422；另有任务存储侧的单飞锁、遗留 running 判 aborted、成功后释放锁并使版本缓存失效。（TestClient + StaticPool 内存 sqlite + `dependency_overrides`；本机若有常驻 Redis，夹具会显式清掉锁与缓存键，否则用例之间互相污染。）
- updater `tools/updater/selfcheck.py`（62 项，本机全部通过）：argv 白名单与非法动作/非法版本（含 `; && $() `` ` 与前导 v）拒绝、`/healthz` 免鉴权但字段只有 `ok`、缺/错令牌的 GET+POST 全 401 且不落任何任务状态、非法任务 id 400、未知任务 404、单飞 409、遗留 running 改判 aborted、令牌过短与缺 `deploy.sh` 时拒绝启动、**连续两次写状态失败后监控线程仍走到终态并释放单飞位**。终态写不进盘那条用例把两条补写路径分开断言：卷仍不可写时按 task_id 读到的是终态而非遗留 `running`、且读取失败不会误清待落盘队列；把卷修好后**不再调用任何读取**、只等后台重试线程，断言它自己把终态补写落盘并清空队列，之后读取走磁盘记录仍是同一终态（重试间隔在测试里从 15s 压到 0.2s，全局函数在 `finally` 里统一还原）。
- 后端全量回归：`pytest -q` → 427 passed / 5 skipped（新增功能未破坏任何既有用例）。
- 前端：`npx vitest run`（20 files / 266 tests 通过，含 `locales/parity.test.js` 三语键一致）、`eslint`、`stylelint`、`vite build` 均通过。
- `deploy.sh`：`bash -n` 通过；`--help`、`--tag`（缺值 / 非法值）、未知参数四条分支实测；`IMAGE_TAG` 回写在"已存在该键 / 缺该键且文件无尾换行 / 有注释行与重复行"三种情形下逐一验证（仅目标行变化）；源码地址选择在"默认 main+master / `BRANCH` 覆盖 / `--tag` 只取 tag"三种输入下逐一实测。自更新覆盖脚本一项做了对照实跑（临时目录 + 真实下载上游源码包 + 无 rsync 走 `cp -a`）：跳过副本时脚本在 line 723 报 `syntax error near unexpected token '('`（本地 976 行被上游 857 行覆盖后错位），启用副本后同一场景正常走到 `.env` 检查。
- 工作流：`release.yml`、`docker-publish.yml` 均通过 YAML 解析；标签→版本推导（`refs/tags/v1.0.5` → `1.0.5`，其余 → `unknown`）与 CHANGELOG 小节抽取（现有版本抽到内容、缺失版本返回空）本地实跑确认。

未在本机验证（受环境限制，需在部署机或 CI 上确认）：

- updater 真实 fork `deploy.sh` 到终态的链路：本机 `bash` 命中 Windows 的 WSL 占位程序而非可用 bash，自检按设计跳过该项（Linux 上会执行）。
- 完整的端到端升级（真机 compose 重建、后端重启后页面续上任务）：需要有一台已部署主栈的机器。

## 11. 刻意不做

- 不在后端容器内执行任何特权命令，不给 backend 挂 docker.sock 或宿主根目录。
- 不暴露匿名版本端点，不做自动静默升级（无人确认的版本跳跃会与不可逆迁移叠加）。
- 不自动 downgrade 数据库（沿用 deploy.sh 的既有边界：备份 + 镜像回滚，迁移不回退）。
- 本轮不动 Android/iOS/鸿蒙客户端；接口里不含设备端字段。
