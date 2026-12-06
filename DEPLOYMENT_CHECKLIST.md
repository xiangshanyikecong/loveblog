# 🚀 Love Journal 部署检查清单

## 部署前检查 ✅

### 服务器准备
- [ ] 服务器满足最低配置要求（2核4GB）
- [ ] 已安装 Docker 20.10+
- [ ] 已安装 Docker Compose 2.0+
- [ ] 防火墙已配置（开放 80、443、22 端口）
- [ ] 域名已解析到服务器 IP

### 配置文件
- [ ] 已复制 `.env.production.example` 为 `.env.production`
- [ ] 已设置强密码：`POSTGRES_PASSWORD`
- [ ] 已设置强密码：`REDIS_PASSWORD`
- [ ] 已生成 JWT 密钥：`JWT_SECRET_KEY`（64位以上）
- [ ] 已生成独立 Cookie Vault 密钥：`COOKIE_VAULT_KEY`（64位以上）
- [ ] `COOKIE_SECURE=true`
- [ ] 已设置首次初始化令牌：`BOOTSTRAP_SETUP_TOKEN`
- [ ] 已配置域名：`DOMAIN`
- [ ] 已配置 CORS：`CORS_ORIGINS`
- [ ] 已配置前端 API 地址：`VITE_API_BASE_URL`

### 目录结构
- [ ] 已创建 `nginx/ssl/` 目录
- [ ] 已创建 `server/uploads/` 目录
- [ ] 已创建 `server/backups/` 目录

---

## 部署步骤 📋

### 1. 初始部署
```bash
# 克隆项目
git clone <repo-url> love-journal
cd love-journal

# 配置环境
cp .env.production.example .env.production
nano .env.production

# 执行部署
chmod +x deploy.sh
./deploy.sh
```

### 2. 验证部署
- [ ] 所有容器都在运行：`docker-compose -f docker-compose.prod.yml ps`
- [ ] 后端就绪检查通过：`curl https://yourdomain.com/health/ready`
- [ ] 前端可以访问：`curl -k https://localhost`
- [ ] 数据库连接正常
- [ ] Redis 连接正常

### 3. 首次登录
- [ ] 访问前端页面
- [ ] 使用 `BOOTSTRAP_SETUP_TOKEN` 完成首位 Partner 初始化
- [ ] 使用刚创建的 Partner 账号登录
- [ ] 如果后来补充了另一位 Partner，立即修改其密码
- [ ] 配置站点设置（恋爱开始日期等）

---

## SSL/HTTPS 配置 🔒

### 自动申请（推荐）
- [ ] `.env.production` 中已配置 `ACME_EMAIL`（Let's Encrypt 通知邮箱）
- [ ] 域名已解析到本机公网 IP，防火墙/安全组已放行 80 与 443 端口
- [ ] 执行 `./deploy.sh`，确认输出包含「自动申请 SSL 证书」且最终成功
- [ ] 证书已生成：`nginx/ssl/fullchain.pem` 与 `nginx/ssl/privkey.pem` 非空

### 手动放置证书（可选，已有证书时）
把 `fullchain.pem` 和 `privkey.pem` 放到 `nginx/ssl/`，部署脚本检测到有效证书
会自动跳过申请。

### 验证 HTTPS
- [ ] HTTPS 可以访问：`https://yourdomain.com`
- [ ] HTTP 自动重定向到 HTTPS
- [ ] SSL 证书有效
- [ ] 浏览器显示安全锁图标

### 自动续期
- [ ] 首次部署时脚本已自动安装每周续期定时任务（日志：`nginx/ssl/ssl-renew.log`）
- [ ] 已确认 `crontab -l` 包含 `deploy.sh --renew-ssl` 一行
- [ ] 证书剩余不足 30 天时，`./deploy.sh --renew-ssl` 会自动续期并重载 nginx

---

## 安全加固 🛡️

### 密码安全
- [ ] 已修改所有默认密码
- [ ] 密码长度 ≥ 16 位
- [ ] 密码包含大小写字母、数字、特殊字符
- [ ] JWT 密钥长度 ≥ 64 位

### 访问控制
- [ ] 已限制 `/docs` 端点访问（生产环境）
- [ ] 已配置防火墙规则
- [ ] 已禁用不必要的端口
- [ ] 已配置 Fail2ban（可选）

### 数据安全
- [ ] 已配置自动备份
- [ ] 已测试备份恢复流程
- [ ] 已设置远程备份（推荐）
- [ ] uploads 目录权限正确（755）

---

## 备份配置 💾

### 自动备份
在管理员备份页配置并启用；确认重建 backend 容器后计划和历史仍存在。

### 手动备份测试
```bash
# 备份数据库
docker-compose -f docker-compose.prod.yml exec postgres pg_dump -U love love_node > test_backup.sql

# 备份上传文件
tar -czf test_uploads.tar.gz server/uploads/

# 测试恢复
cat test_backup.sql | docker-compose -f docker-compose.prod.yml exec -T postgres psql -U love love_node
```

- [ ] 数据库备份成功
- [ ] 文件备份成功
- [ ] 恢复测试成功
- [ ] 备份文件可以下载

---

## 监控设置 📊

### 日志检查
```bash
# 查看所有日志
docker-compose -f docker-compose.prod.yml logs -f

# 检查错误日志
docker-compose -f docker-compose.prod.yml logs | grep -i error
```

- [ ] 无严重错误日志
- [ ] 无数据库连接错误
- [ ] 无权限错误

### 性能监控
```bash
# 查看资源使用
docker stats

# 查看磁盘空间
df -h
```

- [ ] CPU 使用率 < 80%
- [ ] 内存使用率 < 80%
- [ ] 磁盘空间充足（> 20% 剩余）

---

## 功能测试 🧪

### 基础功能
- [ ] 用户登录/登出
- [ ] 创建文章
- [ ] 上传图片
- [ ] 创建相册
- [ ] 添加纪念事件
- [ ] 发布留言
- [ ] 时光胶囊

### 权限测试
- [ ] Partner A 可以访问所有内容
- [ ] Partner B 可以访问所有内容
- [ ] 访客只能看到公开内容
- [ ] 未登录用户只能看到公开内容

### 数据持久化
- [ ] 重启容器后数据不丢失
- [ ] 上传的文件不丢失
- [ ] 数据库数据完整

---

## 性能优化 ⚡

### 前端优化
- [ ] 已启用 Gzip 压缩
- [ ] 静态资源已设置缓存
- [ ] 图片已优化（压缩、懒加载）

### 后端优化
- [ ] 数据库连接池配置合理
- [ ] Redis 缓存正常工作
- [ ] API 响应时间 < 500ms

### Nginx 优化
- [ ] 已配置缓存
- [ ] 已启用 HTTP/2（HTTPS）
- [ ] 已配置 keepalive

---

## 维护计划 🔧

### 日常维护
- [ ] 每天检查日志
- [ ] 每周检查磁盘空间
- [ ] 每月检查备份完整性

### 定期更新
- [ ] 每月更新系统包
- [ ] 每季度更新 Docker 镜像
- [ ] 及时应用安全补丁

### 监控告警
- [ ] 配置磁盘空间告警（可选）
- [ ] 配置服务宕机告警（可选）
- [ ] 配置备份失败告警（可选）

---

## 推送通知（可选）📣

- [ ] 如需 Android 推送：`FCM_PUSH_ENABLED=true` 与 `FCM_SERVICE_ACCOUNT_JSON` 已配置，`GET /v1/push/status` 返回 `fcm.runtime_ready=true`
- [ ] Android 客户端已通过应用内向导（设置 → 通知与推送）导入 google-services.json 并注册设备

## 文档记录 📝

### 部署信息
- 服务器 IP: _______________
- 域名: _______________
- 部署日期: _______________
- 部署人员: _______________

### 账号信息（不要写在这里 ⚠️）
> 数据库/Redis 密码、JWT 密钥这类**配置密钥**只应存在于服务器上的
> `.env.production`（600 权限）中。Partner / 管理员的**登录口令不属于该文件**：
> 初始化与口令找回都只用 `.env.production` 里的 `BOOTSTRAP_SETUP_TOKEN` 作为凭据
> （见「部署前检查 → 配置文件」与「部署步骤 → 3. 首次登录」），口令本身由表单提交、
> 数据库仅存哈希，写进环境文件只会多留一份无用的明文。两类信息都请存放于密码管理器，
> **不要**抄写到本清单或任何可能被同步/分享的文档里；需要交接时用密码管理器的
> 安全分享功能，而非明文文档。
- 密码管理器条目已创建: _______________
- `.env.production` 权限已确认为 600: _______________
- 已确认 `.env.production` 中没有账号口令，只有 `BOOTSTRAP_SETUP_TOKEN=<初始化令牌占位值>`: _______________

### 备份信息
- 备份位置: _______________
- 备份频率: _______________
- 保留天数: _______________

---

## 应急预案 🚨

### 服务宕机
```bash
# 1. 查看服务状态
docker-compose -f docker-compose.prod.yml ps

# 2. 查看日志
docker-compose -f docker-compose.prod.yml logs --tail=100

# 3. 重启服务
docker-compose -f docker-compose.prod.yml restart

# 4. 如果无法恢复，回滚到上一个版本
git checkout <previous-commit>
./deploy.sh
```

### 数据丢失
```bash
# 1. 停止服务
docker-compose -f docker-compose.prod.yml down

# 2. 恢复数据库
cat backup.sql | docker-compose -f docker-compose.prod.yml exec -T postgres psql -U love love_node

# 3. 恢复文件
tar -xzf uploads_backup.tar.gz -C server/

# 4. 重启服务
#    手敲之前先清掉 shell 里可能残留的同名变量：--env-file 的优先级低于进程环境，
#    残留的旧值会无声盖掉 .env.production 里的新值（./deploy.sh 逐行 export，不受影响）
unset POSTGRES_PASSWORD POSTGRES_USER POSTGRES_DB JWT_SECRET_KEY COOKIE_VAULT_KEY REDIS_PASSWORD FCM_PUSH_ENABLED FCM_SERVICE_ACCOUNT_JSON
docker-compose --env-file .env.production -f docker-compose.prod.yml up -d
```

> 第 4 步优先写 `./deploy.sh`，但**站点若首次部署用的是源码构建、或自定义过 `VITE_API_BASE_URL`，
> 这里必须写成 `./deploy.sh --build`**：不带 `--build` 时脚本先 `pull` GHCR 预构建镜像，其中 Web
> 镜像的接口地址已在 Actions 里固化成 `/api`（见 `docker-compose.prod.yml` 中 `web` 服务上方注释），
> 于是备份恢复完成的同时，Web 也被换成了访问错误地址的版本。
>
> 手敲第 4 步那条 `--env-file` 命令有**两个**独立前提。一是 `.env.production` 本身要干净：每行都带
> `=`、变量名合法、值首尾无空白、未加引号或双引号的值里不含 `$`、未加引号的值后不带 ` # 注释`、
> 引号值里不含反斜杠、引号成对且闭合引号后没有多余内容——`deploy.sh` 按字面取值，而 Compose 会展开
> `$`、剪掉空白、切掉 ` #` 之后的内容、吞掉 `\'` 或展开 `\t` 这类转义、把没有 `=` 的行改从进程环境
> 继承、对未闭合的引号直接报错，两边读出的密码可能根本不是同一个（`docker-compose.prod.yml:23` 与
> `:136` 都取 `${POSTGRES_PASSWORD}`），而 `up -d` 不重建数据库容器：数据库按脚本那串初始化，
> backend 拿到的却是另一串。二是当前 shell 里不能残留同名变量——上面那行 `unset` 就是为这件事加的，
> 进程环境的优先级高于 `--env-file`。逐条判据与自检命令（只打印变量名，不打印值）见
> `DEPLOYMENT_GUIDE.md` 的「服务端配置（FCM / Android）」一节。

### 磁盘空间不足
```bash
# 1. 清理 Docker 缓存
docker system prune -a

# 2. 清理旧备份
find server/backups/ -name "*.zip" -mtime +30 -delete

# 3. 清理日志
docker-compose -f docker-compose.prod.yml logs --tail=0 -f > /dev/null
```

---

## 完成确认 ✅

- [ ] 所有检查项已完成
- [ ] 应用运行正常
- [ ] 备份配置完成
- [ ] 监控设置完成
- [ ] 文档已记录
- [ ] 团队成员已培训

**部署完成日期**: _______________

**签名**: _______________

---

**祝你的恋爱记录网站运行顺利！💕**
