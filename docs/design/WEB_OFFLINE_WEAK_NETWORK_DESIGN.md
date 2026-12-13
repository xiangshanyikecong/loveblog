# Web 端离线与弱网设计（草稿落盘 + 离线写入队列 + 只读缓存）

> 状态：**本文档只是设计稿，代码不在本分支。** P0（草稿）/P1（写队列）/P2（只读缓存）的实现在 `pr/2-android-security`（PR #7，提交 `8b4d614` 起）落地，服务端幂等改造与账号隔离缓存在 `pr/3-critical-fixes`（PR #8）落地，P3 增量同步未立项。因此在本 PR（`pr/1-android-uiux`，基线 `main`）的 diff 里看不到下文引用的 `web/src/lib/offline/`、`sw.js` 运行时缓存与 `idb` 依赖——它们尚未合入这一层。阅读判据时请按「PR #7/#8 合入后的最终形态」理解，各阶段的实际差异在下文按条注明。目标平台 `web/`（Vue 3 + Vite，无 Pinia、无 workbox）。

## 1. 背景与问题

Android 端已有完整的离线优先架构（Room 本地库 + SyncQueue 离线重放），而 Web 端 PWA 只缓存了应用壳和静态资源，**API 数据完全不缓存、没有任何写入队列**。日记/文章写作是本产品核心场景，"写到一半断网/关页丢稿"是 Web 端用户最能感知的痛点。

### 1.1 现状证据

| 现状 | 位置 |
| --- | --- |
| Service Worker 显式排除 `/api/`、`/v1/`，API 请求永不缓存 | `web/public/sw.js:59` |
| SW 仅预缓存 5 个壳文件，静态资源 stale-while-revalidate | `web/public/sw.js:20,76-89` |
| axios 无全局超时、无重试、无离线队列（唯一超时在 logout） | `web/src/lib/api.js:187-240` |
| 编辑器 30s 定时器把未保存内容**直传服务器**，断网时仅置 `saveError`，无本地暂存 | `web/src/views/ArticleEditorView.vue:631-639,560` |
| vditor 自带 localStorage 草稿被显式关闭 | `web/src/components/RichTextEditor.vue:104-106` |
| `utils/editorSave.js` 只防异步保存竞态，不是草稿持久化 | `web/src/utils/editorSave.js:18-28` |
| 全 `web/` 无任何 IndexedDB / localForage / workbox 使用 | 全仓 grep 零命中 |
| 视图每次挂载全量重拉数据，无缓存层 | `TimelineView.vue:121`、`AlbumsView.vue:121` 等 |
| 认证是 cookie 会话（非 token），401 才清会话，已有 `online` 事件重试范式 | `web/src/lib/api.js:187-190`、`web/src/stores/auth.js:63-70,156-161` |
| 媒体一律即时上传，无本地暂存 | `web/src/components/MediaCapture.vue:278-284` |

> 📌 上表是**立项时的现状证据**（对应本 PR 基线 `main` 的代码），P0-P2 落地后已部分失真，不再逐行维护：PR #7 合入后 `sw.js` 才缓存 `API_READONLY_CACHE` 白名单与被应用标记为公开的图片（见 §7.1），`web/src/lib/offline/` 才全面使用 IndexedDB（依赖 `idb`，同样随 PR #7 引入）。表格保留原样以便追溯动机。

### 1.2 服务器端已有的同步基建（利好）

增量同步的地基比预期好，多数模型已具备同步三要素：

| 模型 | `updated_at` | `version` | 软删除 | 幂等键 |
| --- | --- | --- | --- | --- |
| Article | ✅ `server/app/models/article.py:67` | ✅ `:74` | ✅ `:73` | ❌ |
| Moment（时光轴） | ✅ `server/app/models/moment.py:60` | ✅ `:67` | ✅ `:66` | ✅ `client_idempotency_key` `:70` |
| CheckIn | ✅ `server/app/models/checkin.py:79` | ✅ `:86` | ✅ `:85` | ✅ `:88` |
| Album | ✅ `server/app/models/album.py:55` | ❌ | ✅ `:61` | ❌ |

此外，文章编辑已跑通 ETag/If-Match 乐观锁与 409 冲突 UI（`web/src/lib/api.js:827-887`、`ArticleEditorView.vue:536-558`），可直接复用为同步冲突策略；聊天消息 POST 已支持 `Idempotency-Key` 头去重（`server/app/api/v1/cottage_chat.py:287-304`）。

## 2. 目标与非目标

**目标（按优先级）：**

1. **P0 草稿永不丢**：编辑中的日记/文章内容实时落 IndexedDB，断网、关页、崩溃后均可恢复。
2. **P1 离线写入队列**：断网期间的创建/编辑操作有序暂存，恢复联网后自动增量重放，幂等不重发。
3. **P2 只读缓存与弱网优化**：最近日记/时光轴/相册等关键只读数据离线可浏览，二次进入秒开；API 请求有超时与受控重试。
4. 全程不破坏项目隐私红线（见 §8）。

**非目标：**

- 不做"一起听"任何数据缓存（模块自身已声明 R8.4 永不持久化，`web/src/lib/cottageListenAudio.js:24`）。
- 不把**需密码/加密内容**落到本机（术语与判据见 §2.1，实现在 §5/§7.1/§8 三处共用同一个谓词，按资源自身字段判定，而非按请求头）。情侣双方自己的 `private`/`partners_only` 内容不在此列——它是本产品要离线浏览的对象，密级与 Android 端 Room 明文落盘对等（§8）。
- 不做 Admin 管理端离线。
- 不做 Web 端聊天离线队列（Android 已覆盖；Web 聊天 WS 发送在未连接时丢弃是既有行为，`web/src/lib/cottageChatWs.js:159-165`，另行评估）。
- 不引入 workbox / vite-plugin-pwa，保留手写 `sw.js`，避免构建链重构。
- 不做端到端加密的离线草稿（与 Android Room 明文落盘对等即可，见 §8）。

### 2.1 落盘密级术语（下文与 §5/§7/§8 共用）

产品里有两类"不公开"，落盘结论不同，必须区分：

| 术语 | 判据（归一化后） | 能否进本机离线存储（drafts / outbox / snapshots / SW 运行时缓存） |
| --- | --- | --- |
| **需密码内容** | `visibility` 归一化后等于**共享常量** `PROTECTED_VISIBILITY`（`"password_protected"`），或响应带 `requires_password === true`，或载荷任意层级出现非空的访问密码字段（`password` / `access_password` / `content_password`） | ❌ 永不：草稿、快照、运行时缓存、写队列一律拒绝 |
| **加密内容** | `is_encrypted === true`，或 `visibility` 归一化后为 `encrypted`（Moment/Event 的 `Encrypted`） | ❌ 永不：同上 |
| **私有内容** | `visibility` 归一化后为 `private` / `partners_only`（Moment/Event 的 `PartnersOnly`） | ✅ 允许：这是 P2 的目标数据，但只在带当前账号标记时落盘（§7.1） |
| **公开内容** | `visibility` 归一化后为 `public`（`guest_viewable` 不算公开） | ✅ 允许，且是唯一能被登记为可缓存图片的范围（§7.1） |
| **未知取值** | 资源带了 `visibility` 但不属于以上任何已知值 | ❌ 默认拒绝（宁可少缓存一份，不猜密级） |

归一化是必需的一步，**不能只比小写字符串**：文章/相册用 `ContentVisibility`（`server/app/models/content_visibility.py`，值为小写 `private`/`partners_only`/`guest_viewable`/`public`/`password_protected`），而时光轴/纪念日用各自的 `Visibility` 枚举（`server/app/models/moment.py:26`、`server/app/models/event.py:26`，值为 **`Public`/`PartnersOnly`/`Encrypted`**，首字母大写且无下划线），且 Moment/Event 的响应**没有 `is_encrypted` 字段**——加密性只能从 `visibility: "Encrypted"` 读出来。判据见 §7.1。

归一化的具体形态是硬要求：`norm()` 压小写并**去掉下划线/连字符/空格**后再查别名表，返回值属于 `{private, partners_only, guest_viewable, public, password_protected, encrypted}`，认不出的取值返回 `unknown`。因此**已知集合里写的是别名表输出的规范值常量**（`PROTECTED_VISIBILITY === "password_protected"`），而不是把 `"password_protected"` 拿去和 `norm()` 的输出（`"passwordprotected"`）逐字比较——后者永远不相等，等于"密码保护"这一档根本没有判据（`offline/snapshots.js` 的 `VISIBILITY_ALIASES` 是唯一来源，三处强制点共用）。访问密码字段的检查也必须进这条共享判据，不能只留在写请求的表单校验里：快照与写队列存的都是明文 JSON，带 `password` 字段的载荷一旦落盘，泄露的是口令本身，比正文更严。

## 3. 总体架构

新增一个 `web/src/lib/offline/` 模块作为唯一的 IndexedDB 访问层，视图与 api.js 不直接碰 IndexedDB：

```
视图层 (views/)
  │
  ├─ ArticleEditorView ──── offline/drafts.js ────┐
  │                                               │
api.js（新增 queueWrite 包装）── offline/outbox.js ─┼──▶ IndexedDB `love-offline`
  │                                               │      ├─ store: drafts    (草稿)
sw.js（运行时缓存白名单）◀────────────────────────┘      ├─ store: outbox    (写队列)
                                                         ├─ store: snapshots (只读快照)
flush 引擎（online/visibilitychange/focus 触发）─────────┘      └─ store: meta
```

分层职责：

| 层 | 解决的问题 | 落盘内容 |
| --- | --- | --- |
| L2 草稿（drafts） | 写作中断网/关页/崩溃不丢稿 | 编辑器明文内容 |
| L3 写队列（outbox） | 断网期间的写操作不丢、重放幂等 | 待重放的请求描述 |
| L1 快照（snapshots + SW 缓存） | 离线可浏览、二次进入秒开 | 最近列表/详情 JSON、图片 |

## 4. 存储选型与数据库设计

### 4.1 选型

- **`idb`**（~1.4KB gzip，IndexedDB 的 Promise 封装）作为唯一新增依赖。不选 localForage（无索引/游标抽象，队列扫描不便）；不选手写原生 API（回调地狱、升级事务繁琐）。
- 不用 Pinia 管理离线状态：项目无 Pinia（`web/package.json:26-51`），离线状态沿用现有"模块级单例 ref + 组合式函数"模式（对齐 `stores/auth.js` 的写法），导出 `useOffline()`。

### 4.2 数据库 Schema

数据库名 `love-offline`（`OFFLINE_DB_NAME`，`offline/db.js`；版本号 `OFFLINE_DB_VERSION` 随 schema 变更递增，用 `idb` 的 `upgrade` 回调迁移）：

```js
// store: drafts —— 写作草稿（P0）
{ key: "uid:<love_uid>:article:local:<localId>" | "uid:<love_uid>:article:<aid>",
                                          // 主键。**必须带账号段**，且这段取**编辑器打开时**
                                          // 绑定的 uid（下面的 `ownerUid`），不是写入时现读的
                                          // `love_uid`：不带账号段时，同一浏览器里 A 留下
                                          // 的新建草稿会被 B 打开编辑器时命中并恢复
                                          // （§5.2 的判据只有"键是否存在"）；取写入时的 uid
                                          // 则会跨越一次切号，把 A 的正文存进 B 的作用域。换
                                          // 账号登录不改键，A 的草稿原地留着等 A 回来，B 读不到。
                                          // 拿不到 `love_uid` 时**不落盘也不读**（键为
                                          // null）：共享电脑上宁可少一次自动保存，也不能
                                          // 让下一个人看到上一个人在写什么。
                                          // 未落库的新文章用 `article:local:<localId>` 而
                                          // **不是**共用的 `article:new`：同一账号在两个标
                                          // 签页各写一篇时，共用键会让后一次保存覆盖前一次，
                                          // 重开只能找回一篇。句柄由 `useLocalDraftHandle()`
                                          // 分配，存放在 **sessionStorage**（`love:draft:new-handle`）
                                          // ——内存句柄活不过刷新/崩溃（正是 P0 要防的场景），
                                          // localStorage 又回到跨标签页共用；sessionStorage 天
                                          // 然按标签页隔离，同页刷新后仍找回自己那一篇。拿
                                          // 到服务端 `aid` 后 `releaseLocalDraftHandle()` 释
                                          // 放，从"未提交草稿"列表改选另一篇时 `adoptLocalDraftHandle()`
                                          // 换成被选中那一篇的句柄。旧版本把未落库的新文章
                                          // 统一写成 `article:new`，这类带账号段的遗留键仍能
                                          // 被读出并迁到服务端 id，新写入不再产生；不带账号
                                          // 段的旧键不迁移、不认领，读写草稿时首次触发一次整
                                          // 批删除（同 §4.2 快照的处置）。
  ownerUid: string | null,                // **编辑器打开时**绑定的 uid（`saveArticleDraft({
                                          // sessionUid })`），与键里的账号段同源：A 的编辑器
                                          // 还开着、另一标签页登录了 B，写入时现读的 `love_uid`
                                          // 已是 B，那份正文就会挂到 `uid:<B>:…` 并把 ownerUid
                                          // 记成 B，B 重开编辑器被提示恢复别人的稿。所以账号段
                                          // 取打开那一刻的值，写入时当前 uid 已与它不符即**拒写**
                                          // （返回 false，排队期间再复核一次），与 §6.2 出站队列
                                          // "请求发出时绑定归属"同一条原则。读取时再核对一次，
                                          // 键里的账号段与 ownerUid 不一致一律视为无草稿。
  aid: string | null,
  title: string,
  content: string,                        // markdown 原文（与提交 payload 一致）
  coverUrl: string | null,                // 与 saveArticleDraft({ coverUrl }) 同名
  baseVersion: number | null,             // 打开时的服务端 version，恢复判定的唯一依据（§5.2）
  serverUpdatedAt: string | null,         // 打开时服务端 updated_at，仅作诊断记录
  visibility: string | null,              // 编辑态可见性，§5.1 的落盘准入判据
  isEncrypted: boolean,                   // 同上；Moment/Event 无此字段时按 visibility 判定
  requiresPassword: boolean,              // 同上，且只作判据——口令值本身永不落盘
  excerpt: string | null,                 // 下面几项与标题正文同属编辑态（§5.1）：编辑器每
  tags: string[] | null,                  // 次自动保存都带上，"只改标签""只把草稿改成发布"
  status: string | null,                  // 这类操作也留得下来，不会刷新后回到旧值
  partnerCanEdit: boolean | null,
  isCoCreated: boolean | null,
  updatedAt: number }                     // 本地 Date.now()，仅供 UI 文案"保存于 HH:mm"，
                                          // 禁止与服务端时间比较（跨时钟，§5.2）

// store: outbox —— 离线写队列（P1）
{ id: autoIncrement,
  kind: "moment.create" | "checkin.create" | "article.create"
      | "article.update" | "article.delete" | "moment.delete"
      | "moment.comment",                       // v1 白名单 = QUEUEABLE，见 §6.3
  resourceKey: string,                    // 入队时算好并落库：同一资源严格串行重放的分组键
                                          // （§6.2 队首规则）。取值为最终 URL 的资源段
                                          // （`/v1/articles/:aid` → `article:<aid>`、
                                          // `/v1/timeline/:mid` → `moment:<mid>`），创建类取
                                          // 本地创作句柄 `article:local:<localId>`（与草稿键
                                          // 同一个 sessionStorage 句柄，§4.2），句柄缺失时
                                          // `resourceKeyOf()` 返回 null、**直接拒绝入队**：
                                          // 旧的共享兜底键 `article:local:unknown` 会把两篇都
                                          // 没有句柄的新建归到同一组，第一篇创建成功后第二篇
                                          // 的后续写被改写到第一篇身上（等于用 B 的正文覆盖 A
                                          // 的文章）。宁可直接失败让用户重发，也不能猜是哪一
                                          // 篇。无服务端 id 的 Moment/CheckIn 创建按幂等键分组
                                          // （`moment:new:<key>`、`checkin:new:<key>`），不同创
                                          // 作之间不该互斥。创建项重放拿到服务端 id 后，同句柄
                                          // 的后续写操作会被改写成对既有资源的更新，仍排在同一
                                          // 队列。
  method: "POST" | "PUT" | "PATCH" | "DELETE",
  url: "/v1/...",                        // api.js 相对路径
  body: object | null,
  contentType: string,                   // 重放时复原 Content-Type，默认 application/json
  ifMatch: string | null,                // article.update 的乐观锁版本；重放成功后被
                                         // 本引擎向前推进（§6.2），非"入队即定死"
  baselineKnown: boolean,                // 入队时 ifMatch 是否来自一个**可验证**的服务端版本。
                                         // false 的更新项重放前一律转冲突（§5.2、§6.2）：
                                         // 既不裸 PUT 覆盖，也不"GET 一个当前版本冒充基准"
                                         // ——那等于自己把 If-Match 拆掉
  idempotencyKey: "<uuid>" | null,       // 首次请求发出前由 api.js 请求拦截器生成（或沿用调用方
                                         // 已给的键），入队原样携带、重放原样复用（§6.1）
  ownerUid: string | null,               // **请求发出时**已验证的登录 uid（§6.2 账号绑定），
                                         // 不是入队时刻现读的 uid；无法确定归属的请求一律不入队
  status: "pending" | "conflict" | "dead", // 索引字段，仅 pending 参与派发
  claimedBy: string | null,              // 正在派发这条的标签页 id（§6.2 跨标签页互斥）；
  claimedAt: number,                     // 认领时刻，超过 TTL(90s) 视为持有者已崩溃可被夺回
  createdAt: number, attempts: number,
  nextAttemptAt: number,                 // 退避到点才派发（§6.2）
  lastError: string | null,              // 冲突来源标记见 §6.2
  duplicateOf: string | null }           // 409 idempotency_conflict 命中时记录胜出的资源 id

// store: snapshots —— 只读快照（P2）
{ key: "uid:<love_uid>:timeline:page:1:desc" | "uid:<love_uid>:articles:published"
      | "uid:<love_uid>:article:<aid>" | "uid:<love_uid>:albums" | "uid:<love_uid>:dashboard"
      | "anon:articles:published" | ...,
      // 主键同样**必须带账号段**（§4.2 草稿键同构）。§7.1 的 `love_uid` 查询参数只隔离
      // SW 的 URL 缓存键，隔离不到视图直接 `loadSnapshot(key)` 读的这张表：A 留下私有
      // 快照后切到 B，B 离线打开同一视图就会读到 A 的正文/相册。拿不到 `love_uid`
      // （未登录）时落到 `anon:` 作用域，公开站点的只读快照与登录用户的快照互不串。
  ownerUid: string | null,              // 与键里的账号段同源；读取时再核对一次，
                                        // 不一致一律视为无快照（手改/迁移异常不认领）
  payload: object, fetchedAt: number }
      // 旧版本（键不带账号段）残留的快照**不迁移、不认领，首次写入时整批删除**：
      // 把一份 `timeline` 迁进某个账号，等于把上一个人在共享电脑上的时光轴交给他。

// store: meta —— 游标/计数等杂项（P3 增量同步用）
```

归属账号必须在**请求发出时**就绑死，不能等到失败入队时才现读。理由：A 发出请求 → 用户切到 B（登录页会换掉 `love_outbox_uid`）→ A 的请求这时才失败，若入队时现读当前 uid，A 的内容会被记到 B 名下并用 B 的会话重放出去。所以：

1. `api.js` 请求拦截器在放行**该次**请求前把当时已验证的 uid 抄进 `config.__outboxUid`（取自 `localStorage.love_outbox_uid`，该值只在 `GET /v1/auth/me` 成功后写入；取不到就不写）。
2. `enqueueFailedRequest()` 只认 `config.__outboxUid`：为空即拒绝入队，既不"事后认领"给当前登录账号，也不当匿名放行。于是 A 的记录 `ownerUid` 永远是 A，B 登录期间派发器按 §6.2 的归属校验选不中它，只能等 A 重新登录后由 A 的会话提交。
3. 队列里 `ownerUid` 为空的旧数据（升级前写入）同样一律不派发，理由见 §6.2。

### 4.3 存储配额与存续

- 首次初始化时调用 `navigator.storage.persist()` 申请持久化存储，降低浏览器淘汰风险（ IndexedDB 本身是 best-effort，不承诺强持久——文档与 UI 文案中如实表述"本地草稿保留在本设备"）。
- 预算：快照 + 草稿 + 队列 v1 全 JSON，合计 < 5MB；SW 图片缓存单独限额（§7.1）。

## 5. L2 草稿自动保存（P0，纯前端）

### 5.1 写入时机

- **输入防抖 3s**：监听标题输入与 vditor `input` 事件（vditor 已有关键回调出口，`RichTextEditor.vue:93-232`），内容非空才写。
- **只有正文参与防抖是不够的，编辑态里的"非文本改动"也要触发一次写入**：可见性下拉、加密开关、共同创作/伴侣可编辑开关、状态（草稿↔发布）、标签、摘要都在 `ArticleEditorView.vue` 里被 watch，任一变化立即调一次 `saveArticleDraft()`（不等 3s，也不要求正文非空）。理由同 §5.2 那条最容易丢的编辑：一次"改成仅自己可见"没有正文变化，若只有输入事件驱动落盘，这次改动在关页前根本不在这份草稿里。
- **每次写入都带上全部可编辑字段**（`title/content/coverUrl/visibility/isEncrypted/requiresPassword/excerpt/tags/status/partnerCanEdit/isCoCreated`，见 §4.2）：草稿是"这一刻的编辑态快照"而不是增量。只带正文会让"只改了标签"的那一次自动保存把上一次存的标签覆盖回 null，恢复出来反而丢字段。`password` 不在列表里，值永不落盘。
- **落盘用的账号段是编辑器打开时绑定的那一个**（`saveArticleDraft({ sessionUid })`，§4.2）：防抖写入与强制 flush 都不现读 `love_uid`。A 的编辑器还开着、另一标签页登录了 B 之后，A 这一侧的后续写入一律**拒写**（返回 `false`，排队落地前再复核一次），而不是把 A 的正文存进 `uid:<B>:…`。§8 的切号清库不能替代这条：清库发生在 `/v1/auth/me` 确认换人之后、是异步且可能失败的（无痕/配额/关页竞态），而这一步要求的是"从今往后不再写"。恢复侧同样按打开时的 uid 取键，所以 B 无论何时打开编辑器都看不到 A 的草稿。
- **强制 flush**：`beforeunload`、`visibilitychange → hidden`、路由离开守卫（复用 `ArticleEditorView.vue:622-629` 的现有拦截点）三个时机同步写入（IndexedDB 事务在 unload 前发起即可，浏览器会保证已提交事务完成）。
- 本地草稿与现有 30s 直传自动保存**并存**：本地草稿先落（毫秒级、必成功），网络自动保存失败（`ArticleEditorView.vue:560` 的 `saveError` 分支）时不清本地草稿——这是"关页即丢"问题的直接补丁。
- **需密码/加密文章的草稿同样永不落盘**（§2.1 的第一、二行，与 §8 表同一条判据）。草稿是明文 markdown，"受保护内容不落盘"这条红线涵盖编辑态正文，不只是已保存的响应；否则一篇密码保护文章的全文会以"未同步草稿"的形式躺在本机 IndexedDB 里，绕过 §7.1 的全部缓存判定。具体规则：
  - 写入前判据 = 编辑态的 `visibility` 归一化后属 `password_protected`/`encrypted`，或 `is_encrypted === true`，或本次会话输入过访问密码 → `saveArticleDraft()` 直接拒写并**删除**该键的旧草稿（用户把一篇公开文章改成密码保护时，之前那份明文草稿必须一起消失）。
  - "删除旧草稿"必须排在**它之前已提交的那次写入之后**：判据成立时，防抖写入可能已经在 IndexedDB 里排队，直接 delete 会被随后落地的 `put` 把明文重新填回去。实现是同一草稿键上的写操作串行（`drafts.js` 的 `enqueueDraftWrite` 写链，谁后提交谁说了算），且排进行为本身同步——需要读存储的步骤挪进队列任务里，否则"同一毫秒提交的写入→删除"会倒着落地。
  - 因此 §8 表里"文章草稿正文 ✅ drafts"一行仅适用于**非受保护**内容，两处用同一次判定、同一个实现，不允许各写一份条件。
  - 代价如实写明：这类文章的"关页丢稿"问题不在 P0 范围内解决，编辑器要显式提示"密码保护内容不会在本机留存草稿"，让用户自己备份。端到端加密的离线草稿另见 §2 非目标最后一条。

### 5.2 恢复策略

恢复入口是**三个**挂载分支，缺一不可（`ArticleEditorView.vue` 的 `onMounted`）：

| 分支 | 服务端信息 | 判据 |
| --- | --- | --- |
| 新建路由（`article-editor`，即 `editor/:aid?` 无 `aid` 或 `aid === "new"`） | 无 | 用**本标签页的新建句柄**取键（`useLocalDraftHandle()` → `uid:<love_uid>:article:local:<localId>`，§4.2），存在即提示（`loadArticleDraft()` 还要求记录的 `ownerUid` 与当前 uid 一致，否则视为无草稿）。同页刷新回到同一句柄，所以"写着写着断网刷新"仍找得回；另一个标签页各写各的，不会互相覆盖。另外 `listLocalDrafts()` 会列出当前账号名下所有仍是句柄态的未提交新建，供用户在多篇之间挑选（选中哪篇就 `adoptLocalDraftHandle()` 换成它的句柄），避免"只提示最近一篇、其余永远找不回" |
| 加载文章**成功** | `version` + `updated_at` | 见下方判定式 |
| 加载文章**失败**（网络类错误或 5xx） | 无 | 存在当前账号的 `article:<aid>` 草稿即提示，**不得**直接 `goBack()`；正文按草稿回填，`baseVersion` 未知时按下一段的"基准版本"规则处理 |

加载失败的分支必须先把草稿读出来（`loadArticleDraft(aid)`）再决定去留：离线进编辑器恰好是最需要保住稿子的时刻。5xx 与网络错误同论；只有 401/403/404 这类"服务端明确拒绝"才允许不恢复直接返回。

**未知基准版本不得裸保存。** 恢复出来的草稿若 `baseVersion == null`（离线打开、加载失败），**不能**指望"走既有 If-Match 409 流程"——`updateArticle()` 只在 `ifMatch` 非空时才发这个头（`web/src/lib/api.js`），服务端 `_ensure_if_match` 头缺失即跳过版本检查，重新联网后直接 PUT 会静默覆盖另一方的修改，而不是撞出 409。规则：

- **有可验证基准**（编辑态带着打开时 `GET` 回来的 `version`）→ 照常带 `If-Match` 提交；离线时入队记 `baselineKnown: true`（§4.2），重放即用这个值。
- **基准无法证明**（`baseVersion == null`）→ **不允许用"服务端当前版本"代替基准**。重放前 `GET` 回来的那一版可能已经是别人改过的，拿它当 `If-Match` 提交草稿必然通过版本检查——409 永远撞不出来，乐观锁在这条路径上形同作废，另一人的修改被静默覆盖。规则是把这条更新直接判为冲突：`status = "conflict"`、`lastError = "baseline_unknown"`，进 §6.2 的队首冻结与冲突面板，由用户逐字段比较后选择"覆盖 / 采用服务端 / 保留队列"。
- 只有用户在冲突面板显式选择"覆盖服务端"才是授权：此时读回服务端最新版本写进 `ifMatch` 再重放（`forceOverwrite` 路径），基准由用户的这次点击建立，而不是由一次 `GET` 伪造。
- **本队列自己刚创建的文章**是唯一的例外，但同样不是"允许裸 PUT"：创建项重放成功后，把**创建响应带回的 `version`** 连同服务端 `aid` 一起落到 id 映射（`bindDraftToServerAid(localAid, serverAid, serverVersion)`，§6.2），后续更新一律用它作 `If-Match`。创建与更新之间若有第三方改动，版本已变 → 正常撞 409 进冲突流程。响应没带版本时才补一次 `GET` 定版（`fetchSelfCreatedVersion`）——那一篇确实是本次创作的产物，补到的版本可以当基准。

判定式（`drafts.js` 的 `draftIsWorthRestoring(draft, serverArticle)`）——**只比版本身份，绝不做时钟比较**：

```
服务端信息缺失（新建路由 / 加载失败）
  → 当前账号的草稿存在且非空即提示
否则：
  draft.baseVersion == null（草稿派生自未知的服务端版本）
    → 提示恢复，保存按上面"未知基准版本不得裸保存"处理
  draft.baseVersion !== 服务端当前 version
    → 提示恢复（正文按草稿恢复，后续保存带 If-Match，撞 409 走冲突 UI）
  版本相同
    → norm(draft.visibility) 与服务端当前 visibility 不同 → 仍然提示恢复
    → 否则草稿**实际携带的每一个编辑态字段**都参与比较：tags / status / excerpt /
      partnerCanEdit / isCoCreated 与标题正文同一判据（各自按提交时的归一化形式比，
      标签比数组内容与顺序，布尔比真假，status 忽略大小写）
    → 草稿里为 null/缺省的字段**不参与**比较：缺失是"这次没编辑它"，既不能算"与服务器
      不同"（会永远提示恢复、删不掉），也不能反过来当作"已同步"
    → 全部可比字段逐字相同，才说明这份草稿已经落库，静默删除 draft key
```

版本相同但**只改了可见性**是最容易丢的一种编辑：用户把一篇公开文章改成"仅自己可见"，一个字正文没动，服务端 `version` 也可能仍未推进（改动只在编辑态，尚未提交）。此时若只比标题正文，恢复判据会得出"草稿已落库"的结论并删掉它——那份唯一未同步的改动静默消失，而它恰恰是隐私相关的。所以 `visibility` 参与判定（比较前两边都过 `normalizeVisibility()`，两套枚举拼法不同源），且草稿里的 `visibility` 落库前已按 §5.1 过滤过受保护取值，能比到的只有 `public`/`private`/`partners_only`/`guest_viewable` 这类可落盘的值。服务端没回可见性（字段缺失）时不据此判定"无改动"。同一道理推广到其余元数据：只改标签、只把摘要填上、只把"草稿"切成"发布"，都是正文一个字没动的未同步改动，`serverFields` 逐项比（数组比内容与顺序、布尔比真假、status 忽略大小写），任一项不同就照样提示恢复。

`draftIsWorthRestoring(draft, { serverVersion, savedTitle, savedContent, serverVisibility, serverFields })` 的签名以此为准：**不接受服务端 `updated_at` 作为判据**，它只写进记录里做诊断（§4.2 已把该字段降级）。`serverFields` 是服务端这次响应里可见的元数据（`excerpt/tags/status/partnerCanEdit/isCoCreated`），只比**两侧都知道**的字段：旧版本写的草稿根本没有这些键，硬比会让每次打开都弹恢复提示，而它不可能携带一次没落库的元数据编辑。

`draft.updatedAt` 来自本地 `Date.now()`，服务端 `updated_at` 来自服务器时钟，二者不同源，客户端时钟偏慢时会把"有未同步草稿"误判成"无草稿"、偏快时会反向误判。因此该字段**降级为仅用于恢复条文案"保存于 HH:mm"**，任何分支都不得拿它和服务端时间比大小。

恢复条交互："检测到本地未同步草稿（保存于 12:03），恢复 / 丢弃"；恢复回填 `title`/`content`/`cover` **以及编辑态的 `visibility`**（判据既然把可见性算作未同步改动，恢复就必须把它一起交还给编辑器，否则用户恢复了正文却拿不回那次"改成仅自己可见"），并沿用草稿的 `baseVersion`；丢弃删除 draft key。

### 5.3 清理时机

- 保存成功（含 30s 自动保存、Ctrl+S）**不等于**可以删草稿：只有当"当前编辑态仍与刚提交的那一份完全一致"时才删除对应 draft key。判据用 §5.1 已有的编辑序号——保存请求发出前记 `savedRevision = editRevision`，成功回调里要求 `editRevision === savedRevision` **且** `draftMatchesSaved(stored, { title, content, fields })` 成立（`title`/`content` 与本次提交的 payload 逐字相等，`fields` 传本次真正提交的 `excerpt/tags/status/partnerCanEdit/isCoCreated`，比对规则同 §5.2 的 `serverFields`），才调 `removeArticleDraft(aid)`。只比标题正文会删掉"提交之后又改了标签"的那份草稿。封面不单列在 `fields` 里：换封面走 `markAsModified()`，`editRevision` 已经前进，第一个条件就把它挡住了。
- 条件删除要**在提交后重读一次存储**再比（`loadArticleDraft()` 拿最新那份，而不是用请求发出前缓存的编辑态）：在途期间防抖写入可能已经落库，拿旧快照比对会把更新的草稿判成"已同步"。删除与写入同用 §5.1 的按键写链排队，不会被并发的 `put` 反超。
- 若保存请求在途期间用户继续输入（`editRevision` 已前进或内容有差异），**保留草稿**，只把草稿的 `baseVersion`/`serverUpdatedAt` 更新为本次响应返回的 `version`/`updated_at`，让这份新编辑仍受 §5.2 的保护而不是被静默丢弃。
- 删除动作因此是"条件删除"，不是"保存即删"；自动保存与 Ctrl+S 走同一个 `saveArticle()` 收口，两条路径都适用。
- 文章删除成功后顺带无条件删除 `article:<aid>` 草稿（此时不存在更新的编辑）。

### 5.4 范围

v1 只接 **ArticleEditorView**（核心写作场景）。时光轴发布框、打卡等短输入场景风险低，列为 P1 之后的小增强，复用同一 `drafts.js`。

## 6. L3 离线写入队列（P1）

### 6.1 入队判定（幂等键在 `api.js` 请求拦截器生成，入队收口在错误拦截器）

幂等键的生成时机是硬要求：**在创建类请求首次发出之前就生成并附上**，绝不能等到失败入队时才补。否则首次请求在服务端已经建好了资源、却没带 key，重放时挂一个新 key 只会造出第二条。

```
（请求拦截器，发出前）
kind = matchQueueable(method, url)
把**当前已验证的 uid** 抄进 config.__outboxUid（§4.2，发出时定身份，不等失败）
kind.needsKey 为真（创建类 article.create / moment.create / checkin.create / moment.comment）：
  config.headers["Idempotency-Key"] 已存在（调用方自己带了键）
    → 不生成新键，但把**调用方的键**同样抄进 config.__outboxKey
  否则
    → key = crypto.randomUUID()（无 crypto 时退化为 outbox-<ts>-<rand>）
      同时写 config.headers["Idempotency-Key"] = key 与 config.__outboxKey = key
kind.needsKey 为假（article.update / *.delete）
    → 不加键：更新类的"操作识别"是 §6.3 列出的服务端改造项，尚未落地
kind 为真且非重放自身（config.__outboxSkip）：
  该资源在当前账号名下还有 pending/conflict 队列项 → 本次发送改写进入队路径（§6.2）
```

创建类还必须带上**本地创作句柄** `config.__outboxLocalId`（`article:create` 取自 `useLocalDraftHandle()`，见 §4.2）。资源键推导依赖它（§4.2 `resourceKeyOf`）：漏传的后果不是"少一条队列项"，而是**这篇新建无法与它自己的后续写归到同一组**——所以宁可拒绝入队，也不退化到共享键。因此每个能建文的入口都得把句柄透传到底：`createArticle(payload, { localId })` 这层 helper 接收调用方给的 `localId`，时光轴/文章列表的快捷新建面板（`ArticlesView.vue`）自己调 `createLocalDraftHandle()` 传进去，连发两篇各得一组键。

调用方已经带键时必须把它接进 `__outboxKey`：漏接的话，入队只读 `config.__outboxKey` 会拿到 `null`，重放时挂一个新键，首次请求已经建好的那份资源就没人认领了——结果是同一篇内容入库两次。凡是允许调用方传 `Idempotency-Key` 的封装（如上传/创建类 helper）都受这条约束。

```
（错误拦截器）
请求失败 且 属网络类错误（axios code ERR_NETWORK / ECONNABORTED，
或 !navigator.onLine）
且 method ∈ {POST, PUT, PATCH, DELETE}
且 kind ∈ 白名单（§6.3）
且 请求未携带二进制 FormData（v1 限制，见 §6.4）
且 config.__outboxUid 非空（§4.2 发出时定身份；为空即不入队，不认领给当前账号）
且 载荷未被 §2.1 判为需密码/加密（不看请求头，看数据本身；带访问密码的写入整条拒绝）
且 **正文类写入已由调用方绑定密级**（`config.__outboxProtected === false`，见下）
→ idempotencyKey = config.__outboxKey（原样，不重新生成）
  resourceKey = 按 §4.2 从 url / 本地创作句柄推导
  baselineKnown = 该 PUT/PATCH 是否带着可验证的 If-Match
  写入 outbox，返回特殊 rejection
  （调用方据此 toast"已存入待同步队列，联网后自动发送"，不弹原始报错）
```

重放时（§6.2）从记录里取**同一个** `idempotencyKey` 原样回填请求头，不重新生成。服务端一侧的落库与命中逻辑见 §6.3。

4xx 校验错误不入队（重放也会失败）；401 不入队（应先登录）。

**载荷里没有密级字段 ≠ 内容不敏感**：`article.update` 的保存载荷只带 `visibility`，服务端文章行上的 `is_encrypted` 不在其中（`ArticleEditorView.vue` 的 payload 不引用它）。因此一篇 `is_encrypted = true`、`visibility = private` 的文章，它的正文更新会**通过**上面那条载荷检查——队列与草稿都是明文 JSON 落盘，等于把加密文章的明文留在本机，违反 §2.1 的第一条。所以入队判定不能只看拿得到的数据，必须由**知道编辑态的人**声明：

- `api.js` 的正文类 helper 接一个 `protection` 选项（`createArticle(payload, { localId, protection })`、`updateArticle(aid, payload, { ifMatch, protection })`、`patchArticle(...)` 同理），非空时写进 `config.__outboxProtected`。
- 编辑器按当前编辑态算这一个布尔值，判据与草稿完全同源（`draftContentIsProtected({ visibility, isEncrypted, requiresPassword })`）：`visibility` 取用户正在下拉框里选的值、`isEncrypted` 取加载文章时带回来的服务端标记（所以编辑器必须把 `is_encrypted` 存进自己的 state）、`requiresPassword` 取是否填了访问密码。
- 写队列的三条出路：**`false`**（已确认公开、未加密、不带口令）才允许入队；**`true`** 拒写，联网后由用户重发；**未声明**（helper 没传）同样拒写——未知按受保护处理，与 §2.1 最后一行、§5.2 的未知基准同一套默认拒绝。
- 只有 `article.create` / `article.update` 受这条约束（`PROTECTION_MUST_BE_BOUND`）：`article.delete` 没有正文，挡住它只会让用户的删除凭空丢失。管理面板（`AdminArticlesView.vue` 的 `patchArticle`）改的是别人的文章，列表响应不带 `is_encrypted`，加密状态无法确认 → 一律声明 `protection: true`，离线时不入本机队列。
- 快捷新建面板传的是自己表单里的可见性与密码判据（新建文章不可能已带加密状态，`isEncrypted` 恒为 false）。

### 6.2 重放引擎（`offline/outbox.js`）

- **触发时机**：`window` 的 `online`/`offline` 事件、`visibilitychange → visible`、`focus`、在线状态下每 15s 轻量轮询（对齐 `stores/auth.js` 已有的 online 重试范式）；入队后另有一次约 1s 的补试（瞬断多数能立即重放成功）。监听器全部挂在 `outbox.js` 内，`api.js` 拦截器只负责"首次请求前挂幂等键 + 失败入队"。
- **账号绑定（前置条件，先于任何派发）**：每条记录的 `ownerUid` 取自**请求发出时**抄下的 `config.__outboxUid`（§4.2），不是入队瞬间现读的 `love_outbox_uid`——后者在"A 发请求 → 切到 B → A 的请求失败"这个窗口里已经是 B 的值，现读会把 A 的正文挂到 B 名下重放。派发前逐条走 `belongsToCurrentAccount(item, uid)`：`item.ownerUid === 当前 love_outbox_uid` 才入选；**`ownerUid` 为空的记录（升级前的旧数据）任何情况下都不派发**——既不能当作"匿名"放行（等于跳过校验），也不能认领给当前登录账号（无法证明归属），只能留在队列里由用户手动处理，或随登出清库消失。因此 A 断网期间的写入绝不会用 B 的会话提交出去。换账号时 `love_outbox_uid` 在**新会话建立的那一刻**就被摘掉（`LoginView.vue` 的 `completeLogin` 先抄下旧 `love_uid` 再删两个 key），随后 `/v1/auth/me` 证明确实换成了别人 → `wipeAfterAccountSwitch()` 把本机离线数据整库清掉（§8：主动登出之外唯一允许清库的一条路）。归属校验因此仍然是**纵深防御**而不是唯一屏障：清库是异步的、可能失败（无痕/配额/关页竞态），崩溃在"新会话已建立"与"清库落地"之间时，A 的条目依然只是不派发、绝不认领给 B。选单与真正发出之间还隔着 IndexedDB 的 await，所以发送前按当前 uid 复验一次，把竞态窗口收窄到同一段同步代码之内。
  复验只能缩小窗口，**不能代替服务端判定**：会话是共享 cookie，另一标签页在请求已经发出、尚未落到后端时把登录态换成 B，服务端按 cookie 认出的就是 B，于是 A 离线写的文章以 B 的身份入库、队列项还被当成成功删掉了。所以每条重放请求额外带 `X-Offline-Owner: <item.ownerUid>`，服务端在 `app/api/deps.py::get_current_user` 里把它和认证出来的账号比对，不一致直接 `403 {"detail": {"code": "outbox_owner_mismatch"}}`。客户端把这种响应按"账号已切换"处理：队列项**保留**（不重试、不转死信），当前账号的派发暂停（`authPaused`）等用户回到正确账号或重新登录。带该头的请求才校验，普通在线流量行为不变。
- **身份来源**：`uid` 由 `stores/auth.js` 调 `GET /v1/auth/me` 成功后写入，不是本地自造 id。任何带凭证的重放之前都必须已完成这一次 `/v1/auth/me` 校验；校验未通过（未登录/会话已失效）时不发出任何认证请求。
- **顺序（先定队首，再看它能否派发）**：同一 `resourceKey` 严格串行，保证 `article.create` 先于其 `article.update`、旧更新先于新更新。派发规则三步走（`outbox.js` 的 `nextDispatchable()`）：

  1. **先按账号筛**：只在 `ownerUid === 当前登录 uid` 的记录里选（`ownerUid` 为空的旧数据一律不派发）。这一步必须在分组之前——A 和 B 对同一篇文章都有 pending 项时，若先按资源分组，`id` 最小的 A 项会成为该资源的队首，B 登录时它既过不了归属校验、又把 B 自己的项压住，B 的队列从此永久卡死。
  2. 再按 `resourceKey` 分组，每组取当前账号名下 `id` 最小、且**尚未被冻结**的项作为队首。`conflict` 与 `dead` 项**都占住这个资源的队首**：一条更新被判成冲突说明服务端那一版与本地草稿分叉，用户裁决之前，同一资源的后续项（尤其 `article.delete`）绝不能先执行——否则文章在用户还在处理"要不要覆盖"的时候就已经被删了，冲突参照物都不复存在。死信同理，而且理由更硬：`dead` 代表**那一次写没有落到服务端**，越过它就是把后来的内容盖在一段从未入库的改动之上，用户看到"同步完成"而实际丢了中间那一版——同资源严格串行要的正是这件事。冻结范围只到该 `resourceKey`，其它资源照常派发；解冻只有一条路：用户在面板里对该死信选"重试"（回到 `pending`）或"丢弃"（删项），见 §6.5。
  3. 只在"队首自己 `nextAttemptAt <= now`"的队首里，取 `id` 最小的一条发出。

  关键点是第 2、3 步的先后：**不能**因为第一条正在退避或已转冲突就跳到同一资源的第二条。若越过队首发第二条，一是违反该资源的写入顺序（第二条可能带的是队首推进前的旧 `If-Match`，撞出一个假冲突），二是队首之后重试时会因第二条已推进版本而产生真实冲突，用户看到的是自己踩自己。第一条阻塞时，其余资源的队首照常派发。
  v1 实现为**全局并发 1**（一次只发一条）；"跨资源并发 ≤ 2" 是后续优化，未实施。
- **跨标签页互斥（派发租约）**：上面三步只约束单个标签页。队列在 IndexedDB 里，而 `outbox.js` 的监听器每个标签页各有一份（`online` 事件会同时叫醒它们），同一条 `pending` 项可能被两个标签页同时取出：先到的请求推进版本并删项，后到的撞出一个用户从没制造过的 409，再按下一条规则被判成"外部编辑"——冲突面板里多出一条并不存在的并发冲突，而该资源的队首就此被冻住，后面的 `article.delete` 也发不出去。所以**同一队列项在任一时刻只能由一个标签页派发**，机制是记录上的认领租约：
  - 派发前先认领：把 `claimedBy = <本标签页 id>`、`claimedAt = Date.now()` 写进那条记录，然后才发送。认领与"读出队首"**必须落在同一个 IndexedDB readwrite 事务里**（`db.js` 的 `updateRecord(store, key, mutate)`：`get` → `mutate` → `put`）——`offlineStore()` 每次调用自开一个事务，读和写分属两个事务时另一个标签页完全能挤在中间，两边都"确认没人在用"。`mutate` 是同步函数，返回 `false` 表示"别人持有且未过期 → 什么都不写"。
  - 标签页 id 存 `sessionStorage`（`love:outbox:tab-id`）：同页刷新后仍是同一身份（自己能回收自己留下的旧租约），不同标签页必然不同（这正是要区分的粒度）；存储不可用时退回模块内随机 id。
  - **释放条件**：派发结束（成功、转冲突、转死信、退避皆可）在 `finally` 里把 `claimedBy` 清空；持有者中途崩溃或被关掉时没人执行 `finally`，所以租约带 TTL（`CLAIM_TTL_MS = 90s`，远大于 axios 的请求超时），过期后任何标签页都可以夺回。认领失败时**整个资源本轮让位**（不退回同资源第二条，那正是第 2 步要防的"越过队首"）。
  - **这种 409 的分类**：本标签页从没推进过该资源的版本、而记录上存在另一个标签页的（或刚过期被夺回的）认领痕迹时，不属于 §6.2 末尾说的"真实外部编辑"，而是**同账号自己人的重复派发**。当前实现的处理是：仍按 `external_conflict` 进冲突面板（内容比对已经能证明服务端版本比本地新，用户看到的差异是真的），但队列项保留、不自动覆盖——因为无法区分"另一个标签页发出去了"与"另一人改了"。认领租约的作用是让这种情况**不再发生**，而不是改变它的归类；文档因此把"两个标签页同时派发同一项"列为实现禁止项，而不是待分类的错误。
- **版本推进（关键，勿漏）**：一条 `article.update` 重放成功后，用响应带回的新版本（`data.__etag ?? data.version`，见 `api.js` 对 ETag 的统一抽取）**回写队列中所有后续同 `resourceKey` 的 pending 项的 `ifMatch`**。不做这一步，同一文章排队的第二次更新必然带着已被自己推进掉的旧版本，撞出一个并非真实并发冲突的 409。
  推进有两个边界，都不能越：**只推进 `baselineKnown === true` 的项**——那条更新入队时就没有可验证基准，给它一个版本号等于替它伪造基准，随后它会无锁覆盖掉前一条刚写进去的内容（`requireBaseline` 因此看的是"基准是否可验证"而不是"`ifMatch` 是否非空"，否则推进这一步会自己把下一段的冲突规则拆掉）；**删除类不参与推进**——`article.delete` 不需要 `If-Match`，把版本塞给它反而可能顶成一个 409 死信。用户在冲突面板选"覆盖服务端"是显式授权，那条路径自己 GET 最新版本并**同时置 `baselineKnown`**，否则它会永远退回冲突态、点多少次都发不出去。
- **创建收尾的提交顺序（崩溃必须可恢复）**：`article.create` 重放成功后要做三件事——写「本地句柄 → 服务端 `aid`/`version`」映射（`bindDraftToServerAid()`，同时把草稿键从 `article:local:<handle>` 搬到 `article:<aid>`）、把队列中同句柄的后续写改写成对服务端资源的更新、最后删掉创建项。顺序是硬要求：**映射与草稿搬家必须先落盘，再删创建项**。反过来（先删项后写映射）一旦崩在这两步之间，队列里剩下的那些 `article:local:<handle>` 更新就没人认领了——它们引用的资源在服务端确实存在，客户端却再也对不上号。实现收口在 `outbox.js` 的 `bindResolvedArticle()`：`rememberIdMapping()` + `bindDraftToServerAid()` 都 `await` 完成后才 `markDone(创建项)`。
  未映射的本地句柄**不得静默丢弃**：派发器在选队首之前先跑一次 `retargetResolvedArticle(item)`，凡是 `article:local:<handle>` 形态的 `resourceKey` 且映射已存在（上一次崩溃前写成功了），就把这条记录的资源键与 `ifMatch` 就地改写为服务端资源，然后照常排队。所以恢复路径是"重算键"而不是"承认丢了"：映射在 → 改键继续；映射不在 → 创建项仍在队列里（因为它是最后才删的），重放靠幂等键命中首次创建的那篇，一样收敛。
- **在线直发也排在同一资源的未完成项之后**：队列存在期间，用户网络恢复了，新点的"删除这篇"会先于队列里那条旧更新到达服务端；随后旧更新重放就撞上"文章已删除"。同一资源只能有一个执行顺序，而记录这个顺序的地方只有队列。所以 `api.js` 的**请求**拦截器在放行可入队写请求之前先问一次 `hasUnfinishedForResource(config, uid)`：当前账号在该 `resourceKey` 上还有 `pending`/`conflict`/`dead` 项时，这次"看起来在线"的发送直接改写进入队路径（抛 `OutboxQueuedError`，视图按"已加入待同步队列"提示，不当失败处理）。三条限定：
  - **`dead` 也算未完成**（与上面第 2 步的同一条理由）：死信代表那一次写没落到服务端，让新的在线直发越过它，顺序就散了。冻结只针对该资源，且用户在面板里"重试/丢弃"任一操作都会立刻解除；`blockedResources` 让横幅能说清"有 N 项需要你处理才能继续同步"，不会变成一个看不见的卡死（§6.5）。
  - **重放自身跳过这道闸**（`config.__outboxSkip`），否则派发器会在自己刚取出的那条队列项面前再排一条，队列永远排不空。
  - **只有队列真的收下才算 diverted**：`enqueueFailedRequest()` 返回 null（FormData 载荷、受保护内容、归属不明）时照常发出请求。宁可少一次串行保证，也不能把一次合法的写入静默吞掉。
  跨资源不受影响：别的文章、别的评论照常直发。
- **无基准的更新转冲突，不定版**：`article.update` 若 `ifMatch` 为空且 `baselineKnown !== true`，派发前不发出任何请求，直接置 `status = "conflict"`、`lastError = "baseline_unknown"`（§5.2）。曾经的做法是"先 GET 一次拿服务端最新版本再发 PUT"，那等于自己把乐观锁拆掉：GET 到的版本可能来自另一人刚提交的改动，草稿带着它必然通过检查，覆盖发生且没有任何提示。由本队列创建而来的更新是唯一例外——它的基准就是创建响应带回的那一版（`selfCreated` 项走 `fetchSelfCreatedVersion()` 补版本，那一篇文章没有第三方改动风险）。
- **区分"自己推进"与"真实外部编辑"**：`ifMatch` 只可能由本引擎在上一条成功后向前推进过。因此重放仍返回 409 时，判据是：本引擎推进过（记 `lastError = "replayed_advance"`）→ 说明服务端存在本队列之外的写入者，按真实并发冲突处理；从未推进过而服务端版本更高 → 也是真实冲突。两种情况都归 `external_conflict`，与"响应丢失导致的一次自我撞车"（`replay_self_conflict`，见 §6.3 的操作识别）分开标记，前者进冲突 UI、后者由内容比对直接收敛为成功。
- **退避**：网络失败按 1s/5s/15s/30s/60s/120s 重试（写 `nextAttemptAt`），超过 `OUTBOX_MAX_ATTEMPTS = 8` 次转入死信；恢复在线后立即清掉退避重试一轮。
- **幂等**：重放携带原 `idempotencyKey`，`ifMatch` 按上一条推进。服务端改造见 §6.3。
- **重放请求不得触发全局 401 处理**：重放走 `skipAuthInvalidation: true`。401 已经不清离线数据（§8），但全局处理仍会把界面退回登录页、递增 `authGeneration` 并废弃正在跑的派发——一条重放撞上过期会话，不该让整轮同步和用户正在看的页面一起被打断。队列自己按 §6.2 的"只暂停当前账号"处理这一条。
- **结果处理**：
  - 2xx：删队列项，通知视图刷新对应数据（走既有各视图 onMounted 重拉或事件总线）。
  - 404 且 `kind` 是删除类（`article.delete`/`moment.delete`）：目标已不存在即视为删除早已生效，按成功删项。
  - **409 `idempotency_conflict`**（同一幂等键的并发创建，服务端已创建胜出的那条）：保留队列项、置 `status = "conflict"`、`lastError = "idempotency_conflict"`、`duplicateOf = detail.resource_id`（服务端返回的胜出资源 id），供编辑器把本地草稿重新映射到已存在的文章，而不是重复建文或静默丢弃。
  - **409（article.update 的 If-Match 过期）**：先做 §6.3 的重放识别；确认为真实外部编辑后保留队列项并置 `lastError`，复用既有 `ArticleVersionConflictError` 弹窗流程（`api.js`、`ArticleEditorView.vue`），用户选择"强制覆盖/放弃"后更新 If-Match 重放或删除队列项。
  - 401：**只暂停当前账号的队列**（`authPaused`），提示重新登录（cookie 会话过期）；`resumeOutboxAfterAuth()` 在 `/v1/auth/me` 重新确认身份后自动恢复。**不清空队列**，也不清草稿。
  - 403 且 `detail.code === "outbox_owner_mismatch"`：同上一条处理（保留队列项 + `authPaused`，`lastError = "owner_mismatch"`）。这条路**不能**落进下面的"其余 4xx 转死信"——内容没被服务端拒绝，只是发错了人，转死信等于把用户离线写的东西永久藏起来。
  - 其余 4xx：转死信（见 §6.5）。

### 6.3 幂等服务端改造点

| 端点 | 现状 | 改造 |
| --- | --- | --- |
| `POST /v1/timeline`（Moment） | **已实现**：模型有 `client_idempotency_key` 列 + 唯一约束（`moment.py:70`），路由读取的是 **`Idempotency-Key` 请求头**（不是请求体字段），按 `(author_id, client_idempotency_key)` 命中即返回已存在资源（`timeline.py`） | 无需再改；命中即返回胜出资源，**不发 409**（见下节） |
| `POST /v1/checkins`（CheckIn） | 同上（`checkin.py:88`、`checkins.py` 的 `Idempotency-Key` 头） | 无需再改 |
| `POST /v1/articles` | **已实现**：接受 `Idempotency-Key` 请求头，落 `idempotency_records` 表（`server/app/models/idempotency_record.py`，字段 `user_id` + `idempotency_key` + `resource_type` + `resource_id`），重放返回首次创建的资源 | 无需再改；顺序重放命中路径为 `find_created_resource_id()` → 直接返回，并发抢输路径为 `remember_created_resource()` 抛 `IdempotencyConflict`（见下节），两条都按 `user_id` 隔离（§4.2 的账号绑定因此不是可选项） |
| `PUT/PATCH /v1/articles/:aid` | 已有 If-Match 乐观锁（`articles.py` 的 `_ensure_if_match` → 409 `article_version_conflict`）；**两个端点都不接受 `Idempotency-Key`**（`update_article`/`patch_article` 只读 `If-Match` 头） | **版本锁不等于重放幂等**：If-Match 只防并发覆盖，识别不出"同一个操作被重发"。**改造项（未实施）**：请求带 `Idempotency-Key`（或 `X-Operation-Id`），服务端按 `(user_id, kind, key)` 记录上次成功的 `aid` + 结果 `version`，命中即回放上次结果、不再推进 `content_version`。改造落地前，客户端只有下面这条保守兜底 |
| `POST /v1/articles/:aid/comments`、`POST /v1/timeline/:mid/comments` | **已实现**：两端点均读取 `Idempotency-Key` 并按 `(user_id, "comment", key)` 查 `idempotency_records` 回放首次创建的评论（`articles.py` 经 `services/comments.py#create_comment`，`timeline.py#create_comment`） | 无需再改 |

**"同一幂等键撞上已有资源"的响应形态按端点分两种，不能混为一谈**（下表以 PR #8 合入后的服务端为准）：

| 端点 | 命中同一幂等键时服务端怎么做 | 客户端怎么处理 |
| --- | --- | --- |
| `POST /v1/articles` | **409 + `detail.code = "idempotency_conflict"` + `detail.resource_type` + `detail.resource_id`**（`server/app/services/idempotency.py` 的 `IdempotencyConflict`；`create_article` 在并发插入唯一约束冲突时抛出）。已完成的顺序重放（不是并发）走 200 回放路径：`find_created_resource_id()` 命中即返回首次创建的文章 | 409 时按 §6.2 标 `conflict`、记 `duplicateOf = detail.resource_id`，随后 `GET /v1/articles/:resource_id` 确认资源确实存在可读，确认成功即把本地草稿键/映射重映射到该 `aid` 并按已完成收尾；确认不下来（仍离线、404、无权）保留 `conflict` 让用户可见，不静默丢弃 |
| `POST /v1/timeline`（Moment）、`POST /v1/checkins`（CheckIn） | **无 409**：`IntegrityError` 后回滚，按 `(author_id, client_idempotency_key)` 查回胜出的那条直接返回（`timeline.py` 的 commit 兜底分支、`checkins.py` 同理） | 把响应体当成胜出资源正常收尾，**没有** `duplicateOf` 可记；`idempotency_conflict` 分支对这两个端点是死代码，保留只为兼容服务端将来改造 |
| 评论（`POST /v1/articles/:aid/comments`、`POST /v1/timeline/:mid/comments`） | 同样走 `idempotency_records` 回放首次创建的评论，不返回 409 | 按已完成收尾 |

**重放成功与否不能只看 `title` + `blocks`。** `article.update` 撞 409 后，客户端会先 `GET` 服务端当前内容再比对——但如果这条待重放的更新只改了 `tags`（或 `visibility`/`status`/`cover_url`/`excerpt` 里任意非正文字段），而另一人已推进过版本，服务端那份的标题与 blocks 可能恰好和待写内容一致。只比这两项就会误判"首次请求其实已生效"而删掉队列项，`tags` 的改动静默丢失。规则：

- 比对范围 = 本次 payload **实际携带的每一个字段**（title、excerpt、content/blocks、tags、status、visibility、cover、`partner_can_edit`、`is_co_created` 等，逐字段按提交时的归一化形式比），任一字段不一致就保留队列项并进冲突处理。
- 字段缺失（payload 没带）不等于相等：无法证明该字段已生效时，宁可留在冲突列表让用户裁决。
- 比对的字段必须**在服务端响应里可见**，否则该字段按「无法证明」处理（不收敛为成功）。`cover_url` 原先不在 `ArticleSummaryResponse` 里：既让编辑器加载时拿不到封面（PUT 回来就是 null，改一次正文就抹掉封面），也让这条逐字段比对永远卡在该字段上。服务端已在 `server/app/schemas/article.py` 与 `api/v1/articles.py::_article_to_summary` 补上 `cover_url`（与其他文本字段同样走 `_mask_if_encrypted`），比对因此可以真正逐字段收敛。`password` 字段永不回读，带它的更新一律进冲突。
- 服务端的操作识别（上表 `PUT/PATCH` 行的改造项）落地后，这条路应由服务端返回"该 key 的上次结果版本"来直接判定，内容比对退为辅助。
- 与 §6.2 的 `external_conflict` / `replay_self_conflict` 标记对应：只有逐字段全等才允许收敛为成功。
- **编辑器的 `blocks` 载荷不带 `bid`**（`ArticleEditorView.vue` 把块拍平成 markdown，保存时再拆回来），所以服务端不能只靠 `bid` 认段落。`update_article` 的归属规则：`bid` 命中优先，没命中时按"**内容 + 类型逐字相同**"在本篇**未被认领过**的旧段落里回认一条，命中即视为未改动——沿用原作者并保留原 `bid`；改过内容的段落无从与旧行对应，一律归当前编辑者（宁可少算一次保留，也不能替别人猜署名）。离线重放因此不需要为保住作者归属而回传 `bid`，但要做协作高亮/评论锚点的客户端仍应把服务端回读的 `bid` 带上，那条路更精确。回归见 `server/tests/test_regressions.py::test_article_update_without_bid_keeps_each_block_author`。

### 6.4 媒体与队列边界（v1 决策）

- v1 队列只支持 **JSON 载荷**。带图写入（时光轴配图、打卡配图）断网时不入队，维持现状提示联网重试。
- 理由：图片 Blob 入队需要把 `uploadImageWithCompression` 的产物（`api.js:321-332`）先压缩存 Blob 再在重放时上传——可行性成立（IndexedDB 支持 Blob），但涉及"上传 URL 与消息体两段式入队"，复杂度翻倍；单独作为 P1.5 增强。
- 聊天加密消息不入队（密文+iv 可入队，但优先级低且 Android 端已有同类先例仅存纯文本，`ChatRepository.kt:304-338`）。

### 6.5 死信（dead-letter）

- `attempts` 超限或 4xx 校验失败的项置为 dead 状态，**不计入** `pendingCount`（"待同步 N 项"说的是还会自动跑的东西），但**计入** `blockedResources`：它占住该资源的队首，同资源后面的写在用户处理前一律不派发、也不允许在线直发绕过（§6.2 第 2 步）。少报这一项，用户会以为"没有待同步了"，而实际有一版正文从没落到服务端。
- 在设置页"离线与同步"入口可查看死信列表：显示 kind/摘要/错误，支持"复制内容后丢弃"与"重试"。防止用户内容以不可见方式滞留。
- **两个动作都会解除冻结**：`retryDeadItem()` 把状态放回 `pending`（同时清 `attempts`/`nextAttemptAt`/`lastError`），`dropOutboxItem()` 直接删项。两者都先过 `belongsToCurrentAccount()`——拿别人的会话（或归属不明的旧记录）重试等于替另一个人提交内容，顺手丢弃等于替另一个人决定"这份没同步出去的正文不要了"。
- 派发只挑 `pending` 且租约空闲的队首，所以死信本身不会被自动重发；它唯一的作用是**挡住同资源的后续写入**，直到用户裁决。

### 6.6 全局 UI

- **离线横幅**：`MainLayout` 顶部细条（`navigator.onLine` + SW message 双信号），离线时显示；有待同步项时显示"N 项待同步 · 立即同步"。
- **被冻住的项必须自己撑起可见性**：`blockedResources > 0` 时横幅在线上也显示（文案 `offline.blocked`："N 项需要你处理才能继续同步"），面板顶部再给一条说明（`offline.blockedNote`：同一篇内容必须按顺序同步，请先重试或丢弃，其它内容不受影响）。否则"整队列只剩死信"这种情况在界面上完全隐形——横幅只在 `pendingCount > 0` 时出现，而 `pendingCount` 恰好是 0。
- 面板的"立即同步"按钮只在 `pendingCount > 0` 时出现：队列里只剩冻结项时点它不会有任何事发生，摆一个不动的按钮比不摆更让人怀疑同步坏了。
- 面板列出的条目按当前账号过滤（`listOutboxItems({ ownOnly: true })`）：队列在会话过期后保留，而换账号登录到身份被 `/me` 认出之间有一小段窗口，此时把上一个账号的正文列进面板（还能一键复制）等于当面泄露。计数与派发用同一道归属判定，避免出现"横幅说有 3 项、面板一条都没有"。
- 入队 toast："已保存在本机，联网后自动同步"。
- 设置页新增"离线与同步"卡片：队列概览、死信入口、"清除本地离线数据"按钮。

## 7. L1 只读缓存与弱网优化（P2）

### 7.1 SW 运行时缓存（改 `web/public/sw.js`）

| 匹配 | 策略 | 限额 |
| --- | --- | --- |
| `GET /uploads/*`（图片类 content-type） | cache-first，命中即回，后台不刷新；**默认不缓存**，须同时满足：应用把它登记为公开（URL 带 `love_cache=public`）**且**服务端在同一响应上签名 `X-Love-Media-Cache: public`（判据见下）。HTTP 层只拿到**交验资格**（`max-age=0, must-revalidate`）而不是强缓存：SW 负责断网时回退，ETag 负责联网时每次复验可见性，两者互补（见下第 3 条） | 与只读 API 响应共用 `love-node-runtime-v4`，合计条目 ≤ `RUNTIME_CACHE_MAX_ENTRIES = 300`，超限按最早写入删除 |
| `GET /v1/dashboard`、`/v1/timeline`、`/v1/timeline/memories`、`/v1/articles`、`/v1/articles/:aid`、`/v1/albums`、`/v1/albums/:id`、`/v1/checkins` | network-first，失败回退缓存副本（同时写一份 JSON 进 snapshots store 供视图层标注"离线数据 · HH:mm"）。**只拦截带当前账号标记 `love_uid=<uid>` 的请求**（`api.js` 给这批只读接口统一追加）：缓存键就是完整 URL，未登录/换账号/登出后的请求都对不上上一个账号的条目，既不会被缓存也不会被回退读出 | 单 key 覆盖更新 |

<!-- 缓存名 v2 → v3：旧谓词逐字比较 `"password_protected"`，认不出时光轴/活动用的首字母大写枚举 `"Encrypted"`，那份响应可能已经落盘；靠改名让 SW `activate` 时整份作废（见 §2.1 的枚举归一化）。
     缓存名 v3 → v4：v3 里的 `/uploads/` 图片只凭应用自己追加的 `love_cache=public` 查询参数就被缓存。已登录用户请求一张私有图片同样拿到 200，参数由客户端说了算，等于"想缓存就能缓存"；缓存键又不含账号，切换账号后同一 URL 直接命中上一个人的图片。旧条目无法逐条判定来源是否可信，只能整份作废（`sw.js` 的 `activate` 删除 `love-node-runtime-v1/v2/v3`）。 -->

**排除判据是"资源自身的密级"，不是请求头。** `x-content-password` 只能证明"这一次请求输了密码"，证明不了"这篇内容受保护"：作者本人和伴侣直接访问一篇密码保护文章时根本不会带这个头，正文照样会落盘。三处强制点共用同一个谓词，并且**按 §2.1 的两级密级来写**——把 `private`/`partners_only` 也算成"永不落盘"会和 P2 的目标（情侣私有内容离线可浏览）直接冲突，也和 §8 表里"最近日记/时光轴/相册 JSON 快照 ✅"自相矛盾：

```
// 递归版：数组逐条判，对象逐字段判，深度上限 6
neverPersist(value) =
     norm(value.visibility) ∈ { PROTECTED_VISIBILITY, "encrypted" }  // 比较的是 norm() 的**输出**
  || value.requires_password === true
  || value.is_encrypted === true
  || 任一访问密码字段非空（password / access_password / content_password）  // §2.1
  || (value.visibility 存在但 norm(value.visibility) ∉ 已知集合)   // 未知取值默认拒绝
  || 任一嵌套元素 neverPersist(...)

canRegisterAsPublicAsset(value) =
     norm(value.visibility) === "public"                          // guest_viewable 不算
  && neverPersist(value) === false

norm(v) = 压小写、去掉下划线/连字符/空格后查别名表，输出 {private, partners_only,
          guest_viewable, public, password_protected, encrypted} 之一，或 "unknown"
```

两处易错点写成硬约束：

- **集合里的值必须是归一化之后的形式**。`norm("password_protected")` 输出的是别名表的规范值（实现里由常量 `PROTECTED_VISIBILITY` 提供），如果代码写成 `norm(v) === "password_protected"` 而 `norm` 又去掉了下划线，这条判据恒为假——密码保护内容照样落盘。判据只允许引用 `normalizeVisibility()` 的输出与共享常量，不允许在调用点再手写字面量。
- **访问密码字段属于"整条载荷都受保护"**，不只是"这次请求需要密码"。`neverPersist` 早于写库执行（`saveSnapshot()` 入口、`enqueueWrite()` 入口、SW 写缓存前三处共用同一实现），只含 `password` 字段、没有任何保护标志的写入载荷同样必须被拒绝：outbox 存的是明文 JSON，那等于把口令写进本机。取值判据是"字段存在且为非空字符串"，空串不算（编辑器提交时的占位值）。

`norm()` 不是可选项，服务端两套枚举写法不同：

- 文章/相册：`ContentVisibility`（`server/app/models/content_visibility.py`）= `private` / `partners_only` / `guest_viewable` / `public` / `password_protected`（小写下划线）。
- 时光轴/纪念日：`Visibility`（`server/app/models/moment.py:26`、`server/app/models/event.py:26`）= **`Public` / `PartnersOnly` / `Encrypted`**（驼峰、无下划线）。只比 `"partners_only"` 会把一条 `PartnersOnly` 的时光轴判成"未受保护"，只比 `"encrypted"` 会漏掉 `Encrypted`。
- Moment/Event 响应**没有 `is_encrypted` 字段**，加密性只体现在 `visibility: "Encrypted"` 上；文章/相册才有 `is_encrypted`、`requires_password`（`ArticleSummaryResponse` / `ArticleDetailResponse`，`server/app/schemas/article.py`）。所以三个信号都要看，缺任一都会漏判。
- 带了 `visibility` 却不属于已知集合（新增枚举值、旧客户端、别的资源类型混进来）→ 按受保护处理。默认拒绝的代价只是"这一份没缓存上"，猜错的代价是把私密内容写进本机。

强制点（**逐资源判，不是只判响应首层**）：

1. `snapshots.js` 的 `saveSnapshot(key, payload, { issuedAt })`：入口即递归校验，`payload` 里任一条目命中 `neverPersist` 直接返回 `false` 不写库，并顺手删掉同 key 的旧快照（文章改成密码保护后，本机之前的明文副本不能继续留着），**以及本账号作用域内任何提到这些资源标识的快照**——一篇文章的明文摘要不止在 `article:<aid>` 那一份里，列表、时光轴、仪表盘的 `latest_articles` 各存了一份独立数据，只删详情键等于从列表这条路把明文留下（范围与兜底见下方"公开性会变"规则三件套第 1 条）；视图层（`ArticleDetailView.vue` 等）不得再用 `if (!password)` 这类"本次有没有输密码"的旁路条件代替它。
   **旧响应不得把快照写回来**（提交前校验）。只判载荷自身挡不住这个交错：一篇公开文章的响应还在途中，用户把它改成密码保护，受保护的那次响应先到 → 同 key 快照被删；随后旧响应落地，它带的仍是改动前的**公开**载荷，密级检查放行，明文被重新写入本机。所以密级判定必须绑定"这份数据是什么时候的请求"：
   - 每次识别到受保护内容，就把本机的**封口时刻**推进到 `Date.now()`（内存态，`snapshots.js` 的 `protectionSealedAt`）。
   - 写快照的前提是 `issuedAt > 封口时刻`。`issuedAt` 由各视图在 **fetch 之前**取 `Date.now()` 并透传（`AlbumDetailView`/`AlbumsView`/`ArticleDetailView`/`ArticlesView`/`DashboardView`(dashboard + memories)/`TimelineView` 六个入口七处调用）；没传按"发出时刻未知"处理 → 封窗口内一律拒写，宁可少一份快照也不猜。
   - 封口只在 `SEAL_WINDOW_MS = 5min` 内有效：它要挡的是当时仍在途的那批请求（axios 超时远短于此），过期后继续封口只会让快照永久失效、离线可浏览性白白退化。
   - 同一时刻还调用 `purgeCachedPublicMedia()`：清公开资源登记表并向 SW 发 `LOVE_PURGE_MEDIA_CACHE`，SW 侧的短栅栏挡住仍在途的图片响应把副本写回来（媒体侧靠那道栅栏，不依赖这里的 `issuedAt`）。
2. `sw.js` 写运行时缓存前：路径要在 `API_READONLY_CACHE` 白名单内，且请求带当前账号标记（§7.1 末尾），且**解析响应体后递归判定**——列表响应的首层通常只有 `items`/`total`，`visibility` 在每一条列表项里，只查首层等于没查。任一项受保护就整份不缓存（缓存是整份写入的，切不出"只存公开那几条"）。
3. 携带 `x-content-password` 的请求仍然排除，但只作为**额外一层**，不再作为唯一依据。

**公开性的证明必须由服务端给出，不能由客户端自证。** 应用只能从"自己拿到的响应"推断某张图是否公开，而这条推断天然不可信：已登录用户请求一张**私有**文章配图同样返回 200，此时给 URL 追加 `love_cache=public` 再让 SW 落盘，等于"谁想缓存谁就能缓存"。缓存键又不带账号，切换账号后同一 URL 直接命中上一个人的图片。所以 SW 的媒体准入是**两个独立来源同时点头**：

1. 后端 `serve_upload`（`server/app/main.py`）逐文件鉴权之后，把同一条判据**以匿名身份再走一遍**：只有"未登录也读得到、且背后没有访问口令"的文件（`public` / `guest_viewable` 的文章相册配图、已解开的公开内容）才回 `Cache-Control: public, max-age=0, must-revalidate` + `ETag` + `X-Love-Media-Cache: public`，其余一律 `Cache-Control: private, no-store` + `X-Love-Media-Cache: private`。口令会话（`?access=` / 内容访问 cookie）证明的是"知道密码"，不是"内容公开"，这类文件永远拿不到 public。
   **公开也只给交验缓存（revalidation），不给强缓存**：`max-age=3600` 意味着作者把文章改成私密之后，旧图还会在浏览器里正常显示整整一小时——这段时间服务端刚做的逐文件鉴权一次都不会被触发，"改动即刻生效"的隐私承诺被缓存层悄悄吃掉，共享电脑上等于留了一小时的私密内容。改成 `max-age=0, must-revalidate` 后，每次使用都要问一次后端，后端带着 cookie 重新鉴权：仍公开就 304（只回头、不回正文，代价很小），已不公开就 401/403 并让浏览器作废该 URL 的副本。断网时这条询问发不出去，Service Worker 仍按本机那份回退——收益没丢，只是把"要不要用本机这份"的最终决定权还给服务端。
2. nginx 不再对该 location 无条件 `add_header Cache-Control "private, no-store"`，改为 `map $upstream_http_x_love_media_cache $uploads_cache_control`：`public` → `public, max-age=0, must-revalidate`，其它（含头缺失、401/403）→ `private, no-store`，并 `proxy_hide_header Cache-Control` 保证响应里只有一份取值。`proxy_no_cache` / `proxy_cache_bypass` **保留**——nginx 缓存键不含 Cookie，共享代理层仍然一律不缓存，放行的只是**浏览器自己的** HTTP 缓存。
3. **条件请求排在鉴权之后，不是之前**。`If-None-Match` 命中不能成为绕过可见性变更的通行证：标识（`mtime-size`）没变只说明文件字节没变，不说明"这个人现在还能读它"。所以 `serve_upload` 的顺序是"解析路径 → 逐文件鉴权 → 算公开性 → 最后才比 ETag"，命中 304 时同样带上刚算出的那组 `Cache-Control`/`X-Love-Media-Cache`/`ETag` 头；已变成非公开的条件请求走完整的 401/403 流程，绝不回 304。304 用不带正文的裸响应（Starlette 对 204/304 不写 `Content-Length`，h11 侧安全）。
4. SW 侧不受影响：`sw.js` 的媒体落盘判据看的是 `X-Love-Media-Cache: public` 这个**服务端签名**，不是 `Cache-Control` 的写法，所以把强缓存换成交验缓存不会让离线回退找不到那份副本；命中 304 时浏览器/ SW 继续用本机已存的正文。

- 应用侧登记（`offline/snapshots.js`）：每次拿到文章/相册/时光轴响应，按 §7.1 的 `canRegisterAsPublicAsset()` 求值——**单对象看自身，列表逐条看每一项**，只有确认 `public` 且不需密码、未加密的那几条里出现的 `/uploads/...` 路径才进登记表。登记表是模块级内存 `Set`，页面刷新、账号切换、登出即清空，不跨会话复用，因此不存在"过期白名单误留"。
- 标记随请求走（`api.js`）：渲染时给已登记的路径追加查询参数 `love_cache=public`（`PUBLIC_ASSET_CACHE_PARAM`）。这条**只是"应用希望缓存"的提示**（它同时充当缓存键的一部分），不构成资格。
- SW 落盘条件（`public/sw.js`）：`url.pathname` 以 `/uploads/` 开头 **且** `love_cache=public` **且** `res.status === 200` **且** `content-type` 以 `image/` 开头 **且** 响应带 `X-Love-Media-Cache: public`，五条齐备才 cache-first 写入，缺一即透传不缓存。服务端没签名就绝不落盘，客户端伪造参数最多改变缓存键。
- 没被标记（或没拿到签名）的图片既不写缓存，也不可能被离线回退命中——缓存键就带着标记，天然对不上，所以"私有/受保护文章配图离线时能否显示"这个问题的答案是明确的**否**（隐私优先，宁破图不泄露）。公开配图离线可见才是本节的收益。
- **公开性会变，缓存必须跟着变**（§7.1 的 v3 → v4 就是为这条让路的）。一篇原本公开的文章改成密码保护后，拒写新副本还不够：本机可能已经存着上一次的明文正文与配图，断网时 network-first 仍会把它们交出去。规则三件套：
  1. 判定为受保护的响应在**拒写的同时删除该资源在本机的所有副本**，范围按"标识"而不是按"URL"：运行时缓存里同一 `aid` 可能以多个 `love_uid` 变体存过（按去掉账号标记的资源键归组一起删），**再加上任何正文提到这些资源标识的 JSON 条目**——列表 URL 里的那条摘要与详情 URL 是两份互不相干的缓存副本，只删触发那条 URL 就会把明文留在列表里；IndexedDB 侧同构，`snapshots.js` 的 `purgeSnapshotsReferencing()` 扫本账号作用域的全部快照，载荷里出现同一 `RESOURCE_ID_FIELDS`（`aid`/`alb_id`/`mid`/`eid`/`cid`/`pid`/`jid`）标识即删。一个标识都认不出来时（整份载荷被判受保护、却没有可比对的 id）**整批清理本作用域快照与全部 JSON 副本**：界定不了范围就按最保守的一档来，代价只是重新联网拉一次，而留一份"可能含它"的副本不是折中而是泄漏。它引用的 `/uploads/...` 路径一并删掉。作用域过滤仍然保留：A 的密级变更不该删 B 的公开快照，那超出了本次判定的授权。
  2. 删完给该资源挂**围栏**（`PROTECTED_FENCE_MS = 30000`）：围栏期内任何来源的写入（包括判定之前就已发出、更晚返回的在途请求）一律丢弃，否则"旧请求晚到"会把刚清掉的明文重新填回去。整批清理（登出、应用上报保护变更）时给媒体挂全局围栏；应用发来的 `LOVE_PURGE_MEDIA_CACHE` 带 `ids` 时，`sw.js` 另给**非媒体（API JSON）响应**挂一段同样时长的全局栅栏（`jsonFenceUntil`）——被删掉的列表副本正可能有一份"判定之前发出、判定之后返回"的旧响应在途，只删不拦等于白删。SW 自己判定为受保护的那条路径只删副本、**不**挂这道全局 JSON 栅栏：一条常年含加密项的列表若每次响应都关死 JSON 缓存，离线可浏览性会被永久削掉，而那份响应本来就不会被缓存。围栏有两层：按 URL 的过期时间戳（`protectedFences`，`LOVE_PURGE_MEDIA_CACHE` 与受保护判定都会立栏）和全局版本号（`cacheEpoch`，只在 `LOVE_CLEAR_OFFLINE_CACHE` 即登出/切号清库时 +1）——派发前捕获的 `epoch` 与当前值不等时 `putRuntimeCache()`/`purgeProtectedCopies()` 直接返回，在途请求晚到的结果就写不回来了。围栏不只拦写入：`servePublicMedia()` 的两条兜底分支（复验请求根本发不出去、服务端回 5xx）在交出缓存副本之前同样要看围栏——同一路径的**另一条**请求可能刚刚收到撤权判定并删过副本，那两份"没有判定"的兜底若照旧交缓存，等于把刚收紧权限的图再显示一次；此时宁可用错误响应顶掉这次显示（离线时是一张破图），也不交已撤权的副本。写入本身还要在**提交之后**按栅栏的设立时间补判一次（`fenceRaisedSince()`）：`deleteMediaCopies()` 只删它调用那一刻快照里已有的条目，一条早已通过入口检查的写在清理之后才落盘就会把副本复活，所以提交完发现栅栏是在本次写入期间立起来的话，`putRuntimeCache()` 删掉自己刚写进去的那一条（JSON 一侧按 `jsonFenceUntil` 同理）。
  3. 应用侧登记过、但受保护响应里已经不出现的图片（正文里配图地址被服务端抹掉了，SW 自己抠不出来），由 `snapshots.js`/`drafts.js` 发 `LOVE_PURGE_MEDIA_CACHE` 消息，把登记表里的路径交给 SW 删；拿不到具体路径时按 `*` 清掉全部媒体条目。同一条消息额外带 `ids`（`purgeSnapshotsReferencing()` 抠出的那批资源标识），SW 据此删掉正文提到它们的 JSON 副本。消息发给 `navigator.serviceWorker.controller`，controller 缺席（页面还没被接管）时退到 `getRegistration().active`。

**显式排除（命中即透传，绝不缓存）：** `/v1/listen/**`（R8.4）、`/v1/admin/**`、`/v1/auth/**`、`/v1/push/**`、命中 §7.1 `neverPersist` 的响应（需密码/加密，含密码保护文章及其列表）、**没有当前账号标记 `love_uid` 的只读 API 请求**、**没有 `love_cache=public` 标记或服务端未签名 `public` 的 `/uploads/` 图片**、携带 `x-content-password` 请求头的请求、处于保护围栏内的资源、非 GET。

视图接入顺序：Dashboard → Timeline → Articles 列表/详情 → Albums（每处改动都是"onMounted 拉取失败或无网时读 snapshots + 顶部提示离线数据"，模式统一后逐页铺开）。

### 7.2 弱网微优化（低成本，可并入 P2）

- axios 全局默认超时：普通请求 15s、上传 60s（现状无超时，弱网下请求悬挂）。
- `uploadImageWithCompression` 失败自动重试 1 次（幂等的纯上传）。
- 富文本/相册图片统一 `loading="lazy"`（检查现有 img 标签补齐）。

### 7.3 增量拉取端点（P3，可选，暂不承诺）

若需要真正的"离线浏览全部历史 + 多端一致"，新增 `GET /v1/sync?since=<ISO8601>&scopes=timeline,articles,albums,checkins`：

```json
{ "cursor": "2026-09-27T08:00:00Z",
  "changes": [ { "type": "moment", "id": "...", "op": "upsert|delete",
                 "updated_at": "...", "version": 3, "data": { ... } } ] }
```

服务端依据：所有目标模型已有 `updated_at` + 软删除；**Album 需补 `version` 列**（一次 Alembic 迁移）。客户端把游标存 `meta` store，配合 SW 的 network-first 形成完整离线读。此项独立立项，不阻塞 P0-P2。

## 8. 安全与隐私合规

项目已有明确的持久化红线（`cottageListenAudio.js:24` R8.4），本设计把"什么允许落盘"作为显式决策：

| 数据 | 落盘？ | 说明 |
| --- | --- | --- |
| 文章草稿正文（明文 markdown） | ⚠️ 仅**非受保护**内容 | 与 Android 端 Room 明文落盘对等；键按账号隔离（§4.2）、记录写 `ownerUid`；一旦编辑态被判为需密码/加密即拒写并删旧草稿（§5.1）；登出清除，登录页确认换人同样清除（§8 清库两条路） |
| 离线写队列（明文 JSON 载荷） | ⚠️ 仅非受保护写入 | 入队前按 §2.1 的判据整条拒绝（带访问密码的写入永不入队，outbox 存的是明文）；`ownerUid` 在请求发出时定身份、派发时逐条复验，服务端再按 `X-Offline-Owner` 兜底（§6.2）；登出/换人清除，**401 会话过期保留**给同一个人重新登录（§8 清库两条路） |
| 最近日记/时光轴/相册 JSON 快照 | ✅ snapshots | 情侣双账号的**私有**内容（`private`/`partners_only`），存于本机浏览器 profile；键带账号段（§4.2 `uid:<love_uid>:...`，未登录落 `anon:`）、记录写 `ownerUid` 且读写两头都核对，SW 缓存条目另按 `love_uid` 查询参数隔离（§7.1）；旧的不带账号段快照在首次写入时整批删除 |
| 相册/文章图片 | ⚠️ 仅公开内容 | 判据见 §7.1 的 `canRegisterAsPublicAsset()`：归一化后 `visibility === "public"` 且 `requires_password !== true` 且 `is_encrypted !== true`（`guest_viewable` 不参与登记）；应用按响应数据逐条登记并给 URL 带 `love_cache=public` 标记，**同时**服务端在该文件响应上签名 `X-Love-Media-Cache: public`（匿名也读得到且背后无口令），SW 两个条件齐备才落盘（§7.1）；与 JSON 快照同密级 |
| **一起听**音频/歌词/签名直链 | ❌ 永不 | R8.4 既有红线，SW 排除 + 视图层不写快照 |
| **需密码/加密内容**：归一化 `visibility ∈ {password_protected, encrypted}`，或 `requires_password === true`，或 `is_encrypted === true`（含密码保护文章的正文、配图，以及 Moment/Event 的 `Encrypted`） | ❌ 永不 | 判据是**资源自身的可见性/加密字段**且**逐资源递归判定**，与 §7.1 的 `neverPersist` 同一条式子、同一个实现；`x-content-password` 请求头只是附加一层，永不作为唯一依据。SW 不写运行时缓存，视图层不写快照，`saveSnapshot()` 入口守卫直接返回 `false` 并删同 key 旧副本。未知 `visibility` 取值同样按拒绝处理（§2.1 最后一行） |
| 聊天 E2EE 明文/密钥信封 | ❌ 不新增 | chatCrypto 既有策略不变（仅 publicMeta+proof 进 localStorage） |
| 登录态 | 不变 | cookie 会话，无 token 落盘 |

清理联动（登出即彻底清掉私有副本）：`stores/auth.js` 的 `logout()` 在 `clearAuthState` 的 `wipeOffline` 分支里调 `offline/db.js` 的 `wipeOfflineData()` 删 IndexedDB 四个 store（drafts / outbox / snapshots / meta，`love-offline` 库），再 `postMessage({ type: "LOVE_CLEAR_OFFLINE_CACHE" })`，由 SW 删除**整个运行时缓存 `love-node-runtime-v4`**——里面同时装着只读 API 响应副本和 `/uploads/` 图片，因此"缓存私有响应"在登出后不复存在，后续离线请求也命中不到。删缓存前后各自递增一个内存里的**失效代号**并在写入前复核：清库瞬间仍可能有清库之前发出的读请求在落地，代号对不上就丢弃那次写入，避免"清完又被旧请求填回来"。应用壳缓存 `love-node-v1` 只装公开静态资源，不清理。没有 `offline/wipe.js` 这个文件，清库入口只有 `offline/db.js#wipeOfflineData`。

**"清库"只有两条路，判据都是"这台电脑上换了人"**：

1. **主动登出**（上一条）。含"上次登出没走完"的补救：`initAuth()` 一发现 `LOVE_LOGOUT_PENDING` 就立刻按登出清库，不等接口结果。
2. **登录页换账号成功**（不登出直接以另一个人登录）。`LoginView.vue` 的 `completeLogin()` 在拿到新会话**之前**先把旧 `love_uid` 抄进局部变量，然后删掉 `love_uid` / `love_outbox_uid`；`GET /v1/auth/me` 回来确认 `uid` 与旧值不同 → `stores/auth.js` 的 `wipeAfterAccountSwitch(previousUid, newUid)` 走与登出完全相同的清库路径（`wipeOfflineData()` + `LOVE_CLEAR_OFFLINE_CACHE`）。判定必须建立在 `/me` 的响应上，不能建立在"用户名输入框里填的是谁"：只有服务端能证明这次进来的是另一个人。`previousUid` 为空（首次登录/存储不可用）或两者相同（同一个人过期后重登）都不清。

   这条路的代价如实写明：**A 未同步的草稿与队列项一起消失**。取舍是有意的——共享电脑（图书馆、家里共用的一台机器）上"上一个人的私密内容留在本机"比"自己的稿子丢了"严重得多，而后者在 A 自己的设备上并不会发生（A 登录同一账号 → uid 相同 → 不清）。清库之前 A 的条目本来也只能等 A 回来（§6.2 归属校验），能读到的只有 A 本人。

**会话过期（401）不清库**：`clearAuthState()` 的 `wipeOffline` 默认 `false`，全局 401 处理只把界面退回未登录。同一个人重新登录必须还能拿回他没同步出去的队列与草稿——被动过期就清库，等于把 P0/P1 的全部收益在最常见的失败场景里丢掉。同理，`initAuth()` 里 `/me` 的失败若非 401（离线、5xx）连会话都不清，`love_uid` 也保留：它是聊天草稿的分 key，清掉会让该账号的草稿被当成匿名内容存取、恢复网络后读不回来。

键隔离（§4.2 的 `uid:<love_uid>:...` 前缀、`ownerUid` 两头核对、`love_outbox_uid` 派发校验、只读请求的 `love_uid` 标记）因此是**纵深防御**，不是清库的替代：清库可能失败或根本不适用（未登录态、多标签页竞态、清库与在途写入交错），这些路径上 B 依然读不到 A 的键。公开媒体登记表是内存态，切号即清空，并向 SW 发 `LOVE_PURGE_MEDIA_CACHE` 把本可能继续被离线命中的图片副本一并清掉。

若产品将来要求"换账号前必须先登出"，本节可简化成只剩第 1 条；当前实现允许不登出切换，所以上面两条是硬要求而非优化。

## 9. 实施计划

| 阶段 | 内容 | 依赖 | 服务端改动 | 预估 | 落地位置 |
| --- | --- | --- | --- | --- | --- |
| P0 | `offline/db.js`（IndexedDB 封装 + `wipeOfflineData`）+ `drafts.js` + ArticleEditorView 接入（写入/恢复/清理） | 新依赖 `idb` | 无 | 1-2 天 | PR #7（`pr/2-android-security`） |
| P1 | `outbox.js` 重放引擎 + api.js 入队收口 + 全局横幅 + 设置页入口 + 死信 | P0 | 见右列拆分 | 3-4 天 | PR #7（前端）/ PR #8（服务端） |
| P2 | sw.js 运行时缓存 + snapshots 写入 + 四个视图接入 + 弱网微优化 | 无 | 无 | 2 天 | PR #7 / 账号隔离缓存与公开媒体证明在 PR #8 |
| P3 | `/v1/sync` 增量端点 + 客户端游标 | 可选 | Album version 迁移 + 新端点 | 另行立项 | 未立项 |

P1 的服务端改动不是"一揽子幂等键改造"，按端点已经拆成三种状态（§6.3）：文章创建与两类评论的幂等回放**已实施**（PR #8，`server/app/services/idempotency.py` + `idempotency_records`）；Moment/CheckIn 依赖各自模型上的 `client_idempotency_key` 唯一约束**早已具备**；`PUT/PATCH /v1/articles/:aid` 的操作识别**仍未实施**，重放幂等目前靠 §6.3 的逐字段内容比对保守兜底。

## 10. 测试计划

- **单元（vitest + fake-indexeddb）**：草稿写入/恢复/清理时序（含"保存途中继续输入则草稿保留"、"加载失败仍提示恢复"、"需密码/加密文章的草稿被拒写且旧草稿被删"、"草稿键随账号变化：A 的草稿 B 读不到"、"切号后仍打开的旧编辑器写入被拒（`sessionUid` 与当前 uid 不符即不落盘）"）；outbox 状态机（网络失败退避、409 保留、401 暂停、4xx 死信、幂等键复用——**包括调用方自带键时 `__outboxKey` 仍等于该键**、无 `ownerUid` 记录不派发、`__outboxUid` 在发出时定身份、同资源 `ifMatch` 向前推进、**同资源队首退避时后续项不得越过、其他资源照常派发**、`baselineKnown: false` 的更新**不自动定版而是转冲突**（`lastError: "baseline_unknown"`），且版本推进不会替它补上一个 `ifMatch`）、**在线直发在同资源还有 pending/conflict/dead 项时被改写进队列**（`hasUnfinishedForResource`；重放自身带 `__outboxSkip` 不受影响）、**死信冻住该资源且只冻该资源**（队首是 `dead` 时同资源后面的 pending 项不派发、别的资源照发；`blockedResources` 计入该资源、"重试"或"丢弃"后归零并恢复派发；`pendingCount` 不含它）、**跨标签页派发租约**（同一项被 `claimedBy` 指向别的标签页且未过期时本轮跳过整个资源；TTL 过期后可被夺回；派发结束 `claimedBy` 清空；认领与读队首落在同一事务里）、**正文类写入未声明密级时拒绝入队**（`article.create`/`article.update` 缺 `__outboxProtected` 即拒；显式 `true` 拒；`false` 才入队；`article.delete` 不受该约束）、**创建类缺本地创作句柄时拒绝入队**）；快照封口（受保护响应落地后，`issuedAt` 早于封口时刻的公开载荷写不回同 key 快照；不传 `issuedAt` 时同样拒写；窗口过期后恢复正常写入）；快照的**跨键清理**（一篇改成密码保护后，列表/仪表盘快照里提到同一 `aid` 的那份一起删，没提到的留着；数字/嵌套标识都认得；载荷认不出任何标识时整批清理本作用域；别账号的快照不受影响）；密级判定（`neverPersist` / `canRegisterAsPublicAsset` 对 `password_protected`、`PartnersOnly`、`Encrypted`、`public`、未知取值各判一次，列表项嵌套受保护条目时整份拒绝）；SW 排除规则（用请求构造断言，覆盖账号标记 `love_uid` 缺失、`love_cache=public` 缺失、受保护响应体三类取值、**受保护响应落地后列表 JSON 副本被按标识删除**、`LOVE_PURGE_MEDIA_CACHE` 带 `ids` 时只清提到它的条目、不带 `ids` 时整批清 JSON 并在窗口内暂停 API 落盘）。
- **手工矩阵**（Chrome DevTools）：
  - Offline + 关标签 → 重开恢复草稿；
  - 断网写时光轴 → 恢复网络自动重放 → 服务端恰好一条（幂等验证：抓包确认同一 Idempotency-Key）；
  - 断网连续两次编辑同一文章 → 重放两条都成功、第二条不再撞自己的 409（版本推进验证）；
  - 断网编辑他人已改的文章 → 重放 409 → 冲突弹窗两个选项各自收敛；
  - 会话过期（清 cookie）→ 队列暂停提示登录 → 重新登录自动重放；
  - 换账号登录（A 排队未清、草稿未提交）→ `/v1/auth/me` 确认换了人 → 本机 IndexedDB 四个 store 与 SW 运行时缓存全空（§8 清库两条路的第 2 条），B 看不到 A 的任何草稿、快照、图片；若清库失败（无痕/配额），A 的条目仍**不会**用 B 的会话发出（归属校验兜底，切回 A 也读不到 B 期间的新增内容）；
  - 同一个人过期后重登（uid 相同）→ 队列与草稿**保留**并自动重放（与上一条对照，证明清库判据是"换人"而不是"重新登录"）；
  - 同一浏览器开两个标签页各写一篇新建 → 两份草稿互不覆盖，刷新后各自找得回自己那一篇（sessionStorage 句柄，§4.2）；
  - 断网编辑**只改了标签/可见性/状态**的文章 → 重开编辑器仍提示恢复、恢复后这些字段一起回来（§5.1 的 watch 触发 + §5.2 的逐字段判定）；把一篇公开文章改成密码保护 → 本机那份明文草稿当场被删；
  - 断网打开一篇已有文章（拿不到 version）→ 改标题离线保存 → 恢复网络 → 该更新进冲突列表（`baseline_unknown`），**不会**自动定版覆盖；用户在面板选"覆盖服务端"才带最新版本发出（§5.2）；
  - 断网编辑**只改了标签**的文章，另一人同时改了正文 → 重放 409 → 内容比对逐字段判不等 → 保留为冲突，标签改动不丢（§6.3）；
  - 弱网（Slow 3G）→ 请求 15s 超时而非悬挂；
  - 登出 → IndexedDB 四个 store 与 SW 运行时缓存 `love-node-runtime-v4`（API 副本 + `/uploads/` 图片）全空；登出瞬间仍在途的响应不得把缓存重新填回来（失效代号）；
  - owner 直接打开一篇密码保护文章 → 正文、草稿与配图都不进 drafts / snapshots / 运行时缓存（未带 `x-content-password` 也要成立）；
  - 时光轴里有一条 `PartnersOnly`、一条 `Encrypted` → 列表快照与运行时缓存整份拒写；把其中一条改成 `Public` 后它的图片才可能被登记进 `love_cache=public`（枚举大小写判据，§2.1/§7.1）；
  - 公开文章的配图：首次响应带 `X-Love-Media-Cache: public` + `ETag` + `Cache-Control: public, max-age=0, must-revalidate`；再次访问回 **304 只回头**（DevTools Network 里确认不是 200 全量重传）；把这篇文章改成"仅伴侣可见"后再刷新，**同一张图的条件请求必须变成 401/403**，而不是 304 让浏览器继续用本机那份（§7.1 第 3 条）；
  - 同一张图配到一篇密码保护文章上 → 即使刚输过口令、能读到内容，响应也带 `X-Love-Media-Cache: private`，SW 不落盘，断网后不破图之外也别把私密图留在本机；断网时公开配图仍能看（SW 副本），非公开配图看不到（登记与签名两个条件缺一即不缓存）；
  - 回归：一起听全流程无 IndexedDB 写入（可加一条自动化断言）。
