# ============================================
# Love Journal 生产环境部署脚本 (Windows / PowerShell)
# deploy.sh 的 Windows 等价版本。需安装 Docker Desktop for Windows。
# 用法: powershell -ExecutionPolicy Bypass -File deploy.ps1 [-Build] [-AllowHairpinBypass]
#       或双击 deploy.bat
#   -Build   在本机构建应用镜像（默认拉取 ghcr.io 预构建镜像）
#   -AllowHairpinBypass  公网直连校验失败时，以本机回环校验通过为准继续（云服务器 NAT 不支持 hairpin 时显式开启）
# ============================================

param(
    # 在本机构建应用镜像（默认拉取 GHCR 预构建镜像）
    [switch] $Build,
    # 公网直连校验失败时，允许以本机回环校验（curl.exe --resolve）通过为准跳过失败退出；
    # 默认关闭：回环检查只作为诊断信息，公网验证失败仍退出 1
    [switch] $AllowHairpinBypass
)

$ErrorActionPreference = "Stop"

# PowerShell 7.3+ 可开启"原生命令非零退出触发 ErrorAction"；本脚本按退出码判断，统一关闭
if (Get-Variable -Name PSNativeCommandUseErrorActionPreference -ErrorAction SilentlyContinue) {
    $PSNativeCommandUseErrorActionPreference = $false
}

# 兼容旧版 Windows PowerShell 5.1：明确启用 TLS 1.2（否则访问 HTTPS 校验证书可能报安全通道错误）
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch { }

# 切换到脚本所在目录，保证相对路径与 docker-compose 上下文正确
Set-Location -LiteralPath $PSScriptRoot

Write-Host "🚀 开始部署 Love Journal..." -ForegroundColor Cyan

# -------------------- 检查必需文件 --------------------
Write-Host "📋 检查配置文件..."
if (-not (Test-Path -LiteralPath ".env.production")) {
    Write-Host "❌ 错误：.env.production 文件不存在" -ForegroundColor Red
    Write-Host "请复制 .env.production.example 并填写配置：" -ForegroundColor Yellow
    Write-Host "    copy .env.production.example .env.production" -ForegroundColor Yellow
    exit 1
}

# -------------------- 检查 Docker 环境 --------------------
Write-Host "🔍 检查 Docker 环境..."
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Write-Host "❌ 错误：未安装 Docker（请安装 Docker Desktop for Windows）" -ForegroundColor Red
    exit 1
}

$DockerReady = $true
try {
    $dockerVersion = (& docker info --format '{{.ServerVersion}}' | Out-String).Trim()
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($dockerVersion)) {
        $DockerReady = $false
    }
} catch {
    $DockerReady = $false
}
if (-not $DockerReady) {
    Write-Host "❌ 错误：无法连接 Docker 守护进程" -ForegroundColor Red
    Write-Host "  请启动 Docker Desktop 并等待其进入 Running 状态后重试" -ForegroundColor Yellow
    exit 1
}

# 检测 compose 命令：优先 `docker compose`（插件），回退 `docker-compose`
$ComposeArgs = $null
try {
    docker compose version *> $null
    if ($LASTEXITCODE -eq 0) { $ComposeArgs = @("compose") }
} catch { }
if (-not $ComposeArgs) {
    if (Get-Command docker-compose -ErrorAction SilentlyContinue) {
        $ComposeArgs = @()  # 表示使用独立的 docker-compose 可执行文件
    } else {
        Write-Host "❌ 错误：未安装 Docker Compose" -ForegroundColor Red
        Write-Host "  请在 Docker Desktop 设置中启用 Compose 插件，或安装 docker-compose" -ForegroundColor Yellow
        exit 1
    }
}

# 提示信息中展示实际可用的 compose 命令（只有独立 docker-compose 时不能提示 docker compose）
if ($ComposeArgs.Count -gt 0) { $cc = "docker compose" } else { $cc = "docker-compose" }

# 统一的 compose 调用封装。-AllowFailure 时不抛异常，返回退出码由调用方处理。
function Invoke-Compose {
    param(
        [Parameter(ValueFromRemainingArguments = $true)] [string[]] $ComposeCommand,
        [switch] $AllowFailure
    )
    if ($ComposeArgs.Count -gt 0) {
        $allArgs = @("--env-file", ".env.production", "-f", "docker-compose.prod.yml") + $ComposeCommand
        & docker @($ComposeArgs + $allArgs)
    } else {
        & docker-compose --env-file .env.production -f docker-compose.prod.yml @ComposeCommand
    }
    if ($LASTEXITCODE -ne 0 -and -not $AllowFailure) {
        throw "Docker Compose 命令失败（退出码 $LASTEXITCODE）：$($ComposeCommand -join ' ')"
    }
}

function Test-DockerImage {
    param([string] $Image)
    try {
        & docker image inspect $Image *> $null
        return ($LASTEXITCODE -eq 0)
    } catch {
        return $false
    }
}

# 构建版本号取源码 VERSION，不能靠 IMAGE_TAG 兜底：compose 里写的是
# ${APP_VERSION_BUILD:-${IMAGE_TAG:-unknown}}，而 IMAGE_TAG 描述的是"镜像叫什么"，
# 不是"镜像里装的是哪版代码"。配置里残留 IMAGE_TAG=1.0.4 时，本地构建出的
# 1.0.5 镜像会被烤进 APP_VERSION=1.0.4，后台「系统更新」据此比较，永远说
# 你已是最新（resolve_version() 优先返回注入值）。与 deploy.sh 同源同逻辑。
# 必须放在两个本地构建入口之前：除了显式 -Build，默认路径在"拉取失败且本地缺镜像"
# 时也会自动回退到本机构建，漏掉那一条就等于回退路径继续用错的版本号烤镜像。
function Set-BuildVersionFromSource {
    if (-not (Test-Path -LiteralPath "VERSION")) {
        Write-Host "⚠️  未找到 VERSION 文件，本地构建的镜像不会带可靠版本号" -ForegroundColor Yellow
        return
    }
    $appVersionBuild = ((Get-Content -LiteralPath "VERSION" -TotalCount 1) -join "").Trim()
    if ($appVersionBuild) {
        $env:APP_VERSION_BUILD = $appVersionBuild
        Write-Host "   构建版本号 APP_VERSION_BUILD=$appVersionBuild（取自 VERSION）"
    } else {
        Write-Host "⚠️  VERSION 文件为空，镜像版本将由 IMAGE_TAG 兜底（可能显示 unknown）" -ForegroundColor Yellow
    }
}

# -------------------- 加载环境变量 --------------------
# 与 deploy.sh 的逐行解析等价：写入当前进程环境，供 docker compose 的 ${VAR} 插值使用。
# 兼容 Windows 记事本保存的 UTF-8 BOM 与 CRLF。
Write-Host "📦 加载环境变量..."
foreach ($line in Get-Content -LiteralPath ".env.production") {
    $trimmed = $line.Trim().TrimStart([char]0xFEFF).Trim()
    if ($trimmed -eq "" -or $trimmed.StartsWith("#")) { continue }
    $idx = $trimmed.IndexOf("=")
    if ($idx -lt 1) {
        Write-Host "❌ 错误：.env.production 包含无效行（缺少 = 或变量名为空）：$trimmed" -ForegroundColor Red
        exit 1
    }
    $key = $trimmed.Substring(0, $idx).Trim()
    $value = $trimmed.Substring($idx + 1).Trim()
    if ($key -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') {
        Write-Host "❌ 错误：.env.production 中包含无效变量名：$key" -ForegroundColor Red
        exit 1
    }
    # 去除可选的成对引号
    if ($value.Length -ge 2 -and
        (($value.StartsWith('"') -and $value.EndsWith('"')) -or
         ($value.StartsWith("'") -and $value.EndsWith("'")))) {
        $value = $value.Substring(1, $value.Length - 2)
    }
    Set-Item -Path "Env:$key" -Value $value
}

# -------------------- 校验必需变量 --------------------
$RequiredVars = @("POSTGRES_PASSWORD", "REDIS_PASSWORD", "JWT_SECRET_KEY", "COOKIE_VAULT_KEY", "CORS_ORIGINS", "BOOTSTRAP_SETUP_TOKEN", "DOMAIN", "COOKIE_SECURE")
foreach ($var in $RequiredVars) {
    $val = (Get-Item -Path "Env:$var" -ErrorAction SilentlyContinue).Value
    if ([string]::IsNullOrEmpty($val)) {
        Write-Host "❌ 错误：环境变量 $var 未设置" -ForegroundColor Red
        exit 1
    }
    if ($val -match "请设置|请生成|yourdomain\.com") {
        Write-Host "❌ 错误：环境变量 $var 仍是模板占位值" -ForegroundColor Red
        exit 1
    }
}

if ($env:POSTGRES_PASSWORD.Length -lt 16 -or $env:REDIS_PASSWORD.Length -lt 16 -or
    $env:JWT_SECRET_KEY.Length -lt 64 -or $env:COOKIE_VAULT_KEY.Length -lt 64) {
    Write-Host "❌ 错误：数据库/Redis 密码至少 16 位，JWT 与 Cookie Vault 密钥至少 64 位" -ForegroundColor Red
    exit 1
}
if ($env:JWT_SECRET_KEY -ceq $env:COOKIE_VAULT_KEY) {
    Write-Host "❌ 错误：COOKIE_VAULT_KEY 必须与 JWT_SECRET_KEY 不同" -ForegroundColor Red
    exit 1
}

# 规范化 DOMAIN：容忍误填的 https:// 前缀、路径、末尾斜杠与大小写
$RawDomain = $env:DOMAIN
$NormalizedDomain = ($RawDomain.Trim() -replace '(?i)^https?://', '')
$NormalizedDomain = (($NormalizedDomain -replace '/.*$', '').TrimEnd('.')).ToLowerInvariant()
if ($NormalizedDomain -ne $RawDomain) {
    Write-Host "ℹ️  已将 DOMAIN 规范化：$RawDomain -> $NormalizedDomain" -ForegroundColor Yellow
    $env:DOMAIN = $NormalizedDomain
}
if ($env:DOMAIN -notmatch '^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$') {
    Write-Host "❌ 错误：DOMAIN 格式无效（应为形如 love.example.com 的域名）：$($env:DOMAIN)" -ForegroundColor Red
    exit 1
}

if ($env:COOKIE_SECURE.ToLowerInvariant() -ne "true") {
    Write-Host "❌ 错误：生产 nginx 强制 HTTPS，COOKIE_SECURE 必须为 true" -ForegroundColor Red
    exit 1
}
$env:COOKIE_SECURE = "true"

foreach ($cert in @("nginx/ssl/fullchain.pem", "nginx/ssl/privkey.pem")) {
    if (-not (Test-Path -LiteralPath $cert) -or (Get-Item -LiteralPath $cert).Length -eq 0) {
        Write-Host "❌ 错误：缺少 TLS 文件 $cert（Windows 部署需先手动放入证书）" -ForegroundColor Red
        Write-Host "  请将证书放到 nginx/ssl/（fullchain.pem、privkey.pem），详见 DEPLOYMENT_GUIDE.md 的 SSL 章节" -ForegroundColor Yellow
        exit 1
    }
}

# 在停止任何现有服务前完成 Compose 配置校验，避免配置错误造成停机。
Write-Host "🔎 校验生产 Compose 配置..."
Invoke-Compose config --quiet

# -------------------- 创建必需的目录 --------------------
Write-Host "📁 创建必需的目录..."
$Dirs = @(
    "server/uploads/albums", "server/uploads/articles", "server/uploads/avatars",
    "server/uploads/timeline", "server/uploads/videos",
    "server/backups", "nginx/ssl", "nginx/conf.d", "nginx/snippets", "nginx/ssl-challenge"
)
foreach ($d in $Dirs) { New-Item -ItemType Directory -Force -Path $d | Out-Null }

# nginx 配置 include 的片段缺失会让 nginx 启动即崩，提前快速失败并给出修复指引
$SnippetMissing = $false
$ConfFiles = Get-ChildItem -Path (Join-Path $PSScriptRoot "nginx/conf.d") -Filter "*.conf" -File -ErrorAction SilentlyContinue
foreach ($conf in $ConfFiles) {
    $snippetMatches = [regex]::Matches((Get-Content -LiteralPath $conf.FullName -Raw), '/etc/nginx/snippets/([A-Za-z0-9._-]+)')
    foreach ($m in $snippetMatches) {
        $snippetName = $m.Groups[1].Value
        if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot "nginx/snippets/$snippetName"))) {
            Write-Host "❌ 错误：缺少 nginx/snippets/$snippetName（nginx 配置 include 了它，缺失会导致 nginx 启动失败）" -ForegroundColor Red
            Write-Host "  重新执行安装脚本可补全运行文件（.env.production 与数据均保留）" -ForegroundColor Yellow
            $SnippetMissing = $true
        }
    }
}
if ($SnippetMissing) { exit 1 }

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
foreach ($stateFile in @("backup_history.json", "backup_schedule.json")) {
    $oldPath = Join-Path $PSScriptRoot "server/$stateFile"
    $newPath = Join-Path $PSScriptRoot "server/backups/$stateFile"
    if ((Test-Path -LiteralPath $oldPath -PathType Leaf) -and
        -not (Test-Path -LiteralPath $newPath)) {
        Move-Item -LiteralPath $oldPath -Destination $newPath
    } elseif (Test-Path -LiteralPath $oldPath -PathType Container) {
        if (Get-ChildItem -LiteralPath $oldPath -Force | Select-Object -First 1) {
            Write-Host "❌ 错误：$oldPath 本应是文件但现在是非空目录，请先人工检查" -ForegroundColor Red
            exit 1
        }
        Remove-Item -LiteralPath $oldPath
    }
}
if (-not (Test-Path -LiteralPath "server/backups/backup_history.json")) {
    [System.IO.File]::WriteAllText((Join-Path $PSScriptRoot "server/backups/backup_history.json"), "[]`n", $Utf8NoBom)
}
if (-not (Test-Path -LiteralPath "server/backups/backup_schedule.json")) {
    [System.IO.File]::WriteAllText((Join-Path $PSScriptRoot "server/backups/backup_schedule.json"), "{}`n", $Utf8NoBom)
}

# -------------------- 备份旧上传文件 --------------------
if ((Test-Path -LiteralPath "server/uploads") -and (Get-ChildItem -LiteralPath "server/uploads" -Force | Select-Object -First 1)) {
    $timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
    $BackupDir = "backups/uploads_$timestamp"
    Write-Host "💾 备份现有上传文件到 $BackupDir" -ForegroundColor Yellow
    New-Item -ItemType Directory -Force -Path $BackupDir | Out-Null
    Copy-Item -Path "server/uploads/*" -Destination $BackupDir -Recurse -Force
    # 备份轮换：仅保留最近 5 份部署快照
    Get-ChildItem -LiteralPath "backups" -Directory -Filter "uploads_*" -ErrorAction SilentlyContinue |
        Sort-Object -Property Name -Descending | Select-Object -Skip 5 |
        ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction SilentlyContinue }
}

# 先拉取/构建新版本。旧容器保持运行，拉取或构建失败时不会主动制造停机。
if ($Build) {
    # 本地构建（备用选项）：适合网络无法访问 ghcr.io、或自定义了
    # VITE_API_BASE_URL 等构建参数的场景。
    Write-Host "📥 拉取基础镜像..."
    Invoke-Compose pull postgres redis nginx -AllowFailure
    if ($LASTEXITCODE -ne 0) {
        Write-Host "⚠️  基础镜像拉取失败，将尝试使用本地已有镜像继续" -ForegroundColor Yellow
    }

    Write-Host "🔨 在本机构建应用镜像..."
    Set-BuildVersionFromSource
    Invoke-Compose build --no-cache
} else {
    # 默认：拉取 GitHub Actions 预构建镜像（公开包，无需登录），避免在
    # 本机构建（慢、易因环境差异失败）。
    Write-Host "📥 拉取预构建镜像（ghcr.io）..."
    Invoke-Compose pull -AllowFailure
    if ($LASTEXITCODE -ne 0) {
        Write-Host "⚠️  镜像拉取失败（可能是网络无法访问 ghcr.io / Docker Hub）。" -ForegroundColor Yellow
        $imageTag = if ($env:IMAGE_TAG) { $env:IMAGE_TAG } else { "latest" }
        $missingServices = @()
        foreach ($svc in @("backend", "web", "netease")) {
            $img = "ghcr.io/xiangshanyikecong/loveblog-${svc}:${imageTag}"
            if (-not (Test-DockerImage $img)) { $missingServices += $svc }
        }
        if ($missingServices.Count -gt 0) {
            Write-Host "   本地缺少应用镜像（$($missingServices -join ', ')），改为在本机构建（等同 -Build）..." -ForegroundColor Yellow
            # 回退构建同样是"用当前源码烤镜像"，版本号也得取自 VERSION；
            # 只在 -Build 分支设置会让这条路径继续把 IMAGE_TAG 的残留值当成程序版本。
            Set-BuildVersionFromSource
            try {
                Invoke-Compose build @missingServices
            } catch {
                Write-Host "❌ 本机构建失败（基础镜像可能也无法拉取）。" -ForegroundColor Red
                Write-Host "  请检查网络或为 Docker 配置镜像加速后重试" -ForegroundColor Yellow
                exit 1
            }
        } else {
            Write-Host "   将尝试使用本地已有镜像继续；若启动异常可改用：deploy.ps1 -Build"
        }
    }
}

# -------------------- 启动服务 --------------------
Write-Host "🚀 启动服务..."
Invoke-Compose up -d --remove-orphans

# web/backend 重建后 IP 变化，nginx 需 reload 才会重新解析 upstream；
# 刚启动的 nginx 可能尚未就绪，短暂重试直到 reload 成功。
# reload 最终失败时必须终止：后续健康检查只走 /health/ready，无法发现前端 upstream 未刷新。
$ReloadOk = $false
for ($reloadTry = 1; $reloadTry -le 5; $reloadTry++) {
    try {
        Invoke-Compose exec -T nginx nginx -s reload *> $null
        if ($LASTEXITCODE -eq 0) { $ReloadOk = $true; break }
    } catch { }
    Start-Sleep -Seconds 1
}
if (-not $ReloadOk) {
    Write-Host "❌ 错误：nginx reload 失败（已重试 5 次），上游可能仍指向旧容器 IP，前端可能返回 502" -ForegroundColor Red
    Write-Host "  请检查 nginx 日志并重启 nginx 后重试：" -ForegroundColor Yellow
    Write-Host "  $cc --env-file .env.production -f docker-compose.prod.yml logs --tail=50 nginx" -ForegroundColor Yellow
    Write-Host "  $cc --env-file .env.production -f docker-compose.prod.yml restart nginx" -ForegroundColor Yellow
    exit 1
}

# -------------------- 等待服务启动 --------------------
Write-Host "⏳ 等待服务启动..."
Start-Sleep -Seconds 10

# -------------------- 健康检查 --------------------
Write-Host "🏥 执行健康检查..."
$MaxRetries = 60
$RetryCount = 0
$Healthy = $false
while ($RetryCount -lt $MaxRetries) {
    try {
        # Traverse TLS termination and nginx routing, not only backend HTTP.
        Invoke-Compose exec -T nginx wget --no-check-certificate --quiet --tries=1 --spider https://127.0.0.1/health/ready *> $null
        Write-Host "✅ Nginx HTTPS 路由与后端服务健康" -ForegroundColor Green
        $Healthy = $true
        break
    } catch { }
    $RetryCount++
    Write-Host "等待后端启动... ($RetryCount/$MaxRetries)"
    Start-Sleep -Seconds 2
}

if (-not $Healthy) {
    Write-Host "❌ Nginx HTTPS 路由或后端服务启动失败" -ForegroundColor Red
    Write-Host "查看日志："
    Invoke-Compose logs nginx backend
    exit 1
}

# Do not bypass certificate validation here: this verifies public DNS, trust,
# hostname and expiry in addition to the reverse-proxy route checked above.
$HttpsPort = if ($env:HTTPS_PORT) { $env:HTTPS_PORT } else { "443" }
$PublicOrigin = "https://$($env:DOMAIN)"
if ($HttpsPort -ne "443") {
    $PublicOrigin = "${PublicOrigin}:${HttpsPort}"
}

$PublicOk = $false
$PublicErr = ""
for ($attempt = 1; $attempt -le 3; $attempt++) {
    try {
        Invoke-WebRequest -UseBasicParsing -Uri "$PublicOrigin/health/ready" -TimeoutSec 15 | Out-Null
        $PublicOk = $true
        break
    } catch {
        $PublicErr = $_.Exception.Message
        if ($attempt -lt 3) {
            Write-Host "⏳ 公网验证未通过，5 秒后重试..." -ForegroundColor Yellow
            Start-Sleep -Seconds 5
        }
    }
}

# 公网直连失败时的回环兜底：多数云服务器 NAT 不支持从主机内部访问自身公网 IP
# （hairpin）。用 curl.exe --resolve 在 127.0.0.1:443 完成完整的 SNI + 证书链
# + 反向代理校验：若通过则服务本身健康，问题只在云厂商网络侧。
$HairpinBypass = $false
if (-not $PublicOk) {
    $curlCmd = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($curlCmd) {
        Write-Host "⏳ 公网直连未通过，尝试本机回环校验（云服务器常无法回环访问自身公网 IP）..." -ForegroundColor Yellow
        try {
            & $curlCmd.Source --fail --silent --show-error --max-time 15 --resolve "$($env:DOMAIN):${HttpsPort}:127.0.0.1" "$PublicOrigin/health/ready" *> $null
            if ($LASTEXITCODE -eq 0) { $HairpinBypass = $true }
        } catch { }
    }
}

if ($PublicOk) {
    Write-Host "✅ 公网 HTTPS、DNS 与证书校验通过" -ForegroundColor Green
} elseif ($HairpinBypass -and $AllowHairpinBypass) {
    Write-Host "✅ 本机 SNI/证书链校验通过，服务健康" -ForegroundColor Green
    Write-Host "⚠️  -AllowHairpinBypass 已启用：公网直连失败但本机校验通过，跳过失败判定" -ForegroundColor Yellow
    Write-Host "   请从外部设备访问 $PublicOrigin 确认可达，并检查安全组已放行 $HttpsPort 端口" -ForegroundColor Yellow
} else {
    Write-Host "❌ 公网 HTTPS、DNS 或证书校验失败：$PublicErr" -ForegroundColor Red
    Write-Host "  可能原因："
    Write-Host "    1. DNS 未生效（检查域名是否已解析到本机 IP）"
    Write-Host "    2. TLS 证书不匹配或未受信任"
    Write-Host "    3. 防火墙/安全组未开放 $HttpsPort 端口"
    Write-Host "    4. 网络波动"
    if ($HairpinBypass) {
        Write-Host ""
        Write-Host "  说明：本机回环校验已通过（服务本身健康），但公网直连失败。" -ForegroundColor Yellow
        Write-Host "  若确认是云厂商 NAT 不支持 hairpin 且外部可正常访问，可加 -AllowHairpinBypass 重试。" -ForegroundColor Yellow
    }
    Write-Host ""
    Write-Host "  内部服务日志（供排查）："
    Invoke-Compose logs --tail=30 nginx backend
    exit 1
}

# -------------------- 服务状态 --------------------
Write-Host ""
Write-Host "📊 服务状态："
Invoke-Compose ps

Write-Host ""
Write-Host "📝 最近日志："
Invoke-Compose logs --tail=20

# -------------------- 完成提示 --------------------
Write-Host ""
Write-Host "✅ 部署完成！" -ForegroundColor Green
Write-Host ""
Write-Host "🌐 访问地址："
Write-Host "   前端: $PublicOrigin"
Write-Host "   API:  $PublicOrigin/api"
Write-Host "   API 文档: 生产环境默认不公开（本地开发访问 /docs）"
Write-Host ""
Write-Host "📋 常用命令（PowerShell）："
Write-Host "   查看日志: $cc -f docker-compose.prod.yml logs -f"
Write-Host "   重启服务: $cc -f docker-compose.prod.yml restart"
Write-Host "   停止服务: $cc -f docker-compose.prod.yml down"
Write-Host "   进入后端: $cc -f docker-compose.prod.yml exec backend bash"
Write-Host ""
Write-Host "⚠️  提醒：" -ForegroundColor Yellow
Write-Host "   1. 请定期验证自动备份可以实际恢复"
Write-Host "   2. Windows 无自动证书续期：请为证书设置续期提醒，续期后替换 nginx/ssl 并重启 nginx"
Write-Host "   3. 请修改默认管理员密码"
Write-Host "   4. 网易云「一起听」依赖社区上游镜像，如遇登录异常可执行："
Write-Host "      $cc -f docker-compose.prod.yml pull netease 拉取最新版后重启"
Write-Host ""
