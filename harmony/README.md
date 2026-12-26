# LoveJournal HarmonyOS（ArkTS 客户端）

恋爱记的 HarmonyOS NEXT 原生客户端。设计令牌、页面结构、交互与 iOS 版（`feat/ios-client` 的 `ios/`）对齐，
协议与 Web / Android / iOS 共用同一套 `/v1` 与 WebSocket 契约。工程基于 ArkTS + ArkUI Stage 模型，
`compatibleSdkVersion` 为 `5.0.0(12)`，运行时零第三方依赖。

## 功能覆盖

- 认证与账号：服务器地址归一化与连通性测试、登录（含 TOTP 二次验证）、首次初始化（Bootstrap）、恢复令牌改密、
  Cookie 会话（`AssetStoreKit` 加密落盘）、改密 / 撤销其他会话、TOTP 启用与关闭、登录设备管理、站点设置、
  头像上传、昵称修改、邀请另一半（PartnerB）。
- 主 Tab 对齐 iOS：首页（恋爱时钟、统计、那年今日、近期纪念日）、纪念日、文章、相册、小屋。
- 内容：文章列表 / 详情 / 编辑（`If-Match` 乐观并发与冲突处理、历史版本回滚、评论、AI 润色 / 续写 / 校对）、
  相册与图库上传、留言板、时间线（含回忆、图片、评论）、时间胶囊、全文 / AI 语义搜索、通知中心。
- 小屋：E2EE 悄悄话（PBKDF2-HMAC-SHA256 210000 轮 + AES-256-GCM，与 Web/Android/iOS 的线格式一致，
  支持收藏、撤回、置顶、定时消息、离线暂存）、心情打卡、报备、心愿单、每日一问（AI 出题）、
  成就与情侣等级、一起听（网易云搜索 / 榜单 / 历史 / 本地 / 队列 / 歌词 / 进度同步 / 停滞恢复）、
  一起看（片库、上传、书签、同步播放与邀请）、五种棋牌（五子棋 / 井字棋 / 黑白棋 / 记忆翻牌 / 连连看）、
  你画我猜、协作画板（实时同步 / 画廊 / 作品回放）、兑换券、提醒、共同计划、情侣账本、月报年报、
  恋爱足迹、生理期关怀、客户端加密保险箱（初始化 / 解锁 / 改密 rekey / 重置）、隐私中心、安全中心、回收站。
- 客户端能力：离线 outbox（报备 / 心愿 / 心情 / 留言 / 动态 / 悄悄话，`Idempotency-Key` + 账号 scope +
  指数退避与死信）、动态深浅色设计令牌、认证媒体加载（Cookie 不泄漏给外部图床）、
  所有实时连接带 25s PING、指数退避重连与 4401/4403 终态停止。

## 工程结构

```
harmony/
  AppScope/                         # 应用级 bundleName / 图标 / 应用名
  entry/src/main/ets/
    entryability/EntryAbility.ets  # Stage 入口
    pages/                         # 36 个路由页面
    components/                    # 登录、主 Tab 与画板组件
    design/                        # LoveTheme 对应的颜色资源与通用组件
    app/                           # AppEnv / SessionStore / ServerSettings / CookieJar / Outbox
    net/                           # ApiClient / WebSocket / MediaService / AVPlayer 封装
    core/                          # DTO、纯逻辑（地址归一化、离线队列、格式化、E2EE）
  entry/src/main/resources/        # string / color / dark / en_US / ja_JP / 图标
  scripts/check.mjs                # 工程结构、资源引用与 ArkTS 约束静态检查
  tests/                           # Node 原生单测（纯 TS 逻辑）
```

## 开发与构建

1. 安装 DevEco Studio 5.0 及以上（HarmonyOS NEXT SDK API 12+）。
2. 在 DevEco Studio 中打开 `harmony/`，等待 Sync 完成。
3. 在 **File > Project Structure > Signing Configs** 配置调试签名（工程不提交证书），
   然后运行 `entry` 模块即可安装到模拟器或真机。
4. 没有本机 SDK 时可以只跑仓库自带的静态检查与纯逻辑测试：

```bash
cd harmony
npm test          # 42 个 Node 单测：地址归一化、Cookie 解析、离线队列持久化/保序/隔离、格式化、Base64
npm run check     # 校验 JSON/JSON5、页面注册、import 解析、颜色/字符串资源与 AGPL 头
```

> CI 目前运行上述静态检查与纯逻辑测试（`.github/workflows/harmony.yml`）。完整 HAP 编译需要
> DevEco Studio 的 HarmonyOS SDK 与签名材料，在本地或带 SDK 的构建机执行。
>
> 本分支已在 OpenHarmony 5.0.0.71（API 12）SDK 上通过 Debug 与 Release 两种模式的 `assembleHap`
> 编译验证（验证副本把 `runtimeOS` 设为 `OpenHarmony`、`deviceTypes` 设为 `default`，以便在没有
> DevEco 的环境里使用开源 SDK）；仓库内工程保持 `HarmonyOS` + `phone/tablet` 配置，未在真机/模拟器上
> 执行运行时验证。Debug 构建允许私有地址 HTTP 自托管，Release 构建通过 `BuildProfile.DEBUG` 关闭明文回退。

## 网络与安全

- 会话 Cookie 按服务器归属绑定并由 `CookieJar` 通过 `AssetStoreKit` 加密持久化（不写明文首选项）；
  迟到响应不能改绑或回填 Cookie，401（除 `/auth/login`、`/auth/logout`）会清空本地会话、历史页面栈并回到登录页。
- 上传的受保护媒体通过带 Cookie 的 HTTP 拉取并转为 `PixelMap`，外部封面域名不携带会话 Cookie。
- 悄悄话与保险箱共用 `ChatCrypto` 线格式：salt/iv/ciphertext 均为标准 Base64，`ciphertext = base64(ct‖tag)`；
  服务端只保存校验值，解锁在本地完成。密钥仅驻内存，锁屏页 / 冷启动需重新输入口令。
- 离线的 6 类写操作进入 outbox，入队等待持久化确认，重放沿用原始 `Idempotency-Key`，队列按 `apiBase|uid` 归属并校验代次，
  切换账号时使旧重放失效并清理旧队列，同一心情记录的后续更新不会越过待重试的旧更新。

## 已知差距与后续规划

对齐 iOS 基线时保留的差距与建议的下一步功能：

1. **推送**：服务端当前只有 FCM / Web Push，尚无 HarmonyOS Push Kit 通道；当前依赖前台 WebSocket 与手动刷新。
   接入 Push Kit 需要服务端新增推送 provider 与 AGC 配置。
2. **服务卡片与实况窗**：尚未实现 FormExtensionAbility 服务卡片（对齐 iOS Widget 的恋爱天数 / 敲一敲）
   与实况窗（见面倒计时、一起听正在播放）。建议优先补「恋爱天数 + 轻触回应」卡片。
3. **后台播放与系统媒体控制**：一起听目前使用前台 AVPlayer，尚未接入 AVSession、后台长时任务与音频焦点策略；
   一起看目前未做画中画。
4. **大视频流式上传**：一起看视频上传当前在内存中组装 multipart，限制 256MB；iOS 已按 4MiB 分块流式上传（2GB 上限）。
   后续应改用 `request.uploadFile` 或分块上传以对齐。
5. **多语言**：应用名支持中 / 英 / 日，界面文案目前为简体中文；iOS 已有 zh-Hans / en / ja 全量文案，需补齐三语资源。
6. **相机与系统集成**：相册 / 动态 / 报备仅支持系统图库 Picker，尚未接入应用内拍照、分享面板与快捷方式。
7. **上架材料**：当前图标为代码生成的占位品牌图，应用签名、隐私声明、应用市场截图与版本号仍需补齐。
8. **与 main 新功能同步**：本分支基于 `feat/ios-client`，main 上的见面计划（timezone / meetup）与勿扰窗口
   尚未进入 iOS 客户端；iOS 与 HarmonyOS 后续应同步接入。
