<#
  build-module.ps1 (v3) — 把 module/ 打成可刷入的 KernelSU/Magisk 模块 zip

  架构（v2.0.0+ 起）：进程外只读。
    espd（C 守护）读游戏内存 → UDP 127.0.0.1 → ScOverlay（SurfaceControl 悬浮窗）

  v3 相对 v2 的变化：
    - 悬浮窗产物从 esp.apk 换成 scoverlay.dex（SurfaceControl，无 APK / 无包名）
    - 新增 bin/scoverlay-watch.sh：游戏在才建窗、退出销毁
    - esp.apk 变成可选 legacy（-AllowNoApk 已无意义，缺省不再报错）
    - 校验清单按新方案重写，防止「打包成功但刷进去画不出线」

  用法：
    powershell -ExecutionPolicy Bypass -File module\build-module.ps1
    powershell -ExecutionPolicy Bypass -File module\build-module.ps1 -Out dist\my.zip
    powershell -ExecutionPolicy Bypass -File module\build-module.ps1 -AllowNoOverlay

  依赖：
    scoverlay\dist\scoverlay.dex   悬浮窗（scoverlay\build.ps1 产出）
    tools\espd\dist\espd-arm64     守护进程（tools\espd\build.ps1 产出）
#>
param(
  [string]$Out = '',
  [switch]$AllowNoApk,        # legacy：允许没有 esp.apk（现在缺省就不需要）
  [switch]$AllowNoEspd,
  [switch]$AllowNoOverlay
)

$ErrorActionPreference = 'Stop'
$repo  = Split-Path $PSScriptRoot -Parent
$dist  = Join-Path $repo 'dist'
$stage = Join-Path $dist '_stage'
$bin   = Join-Path $PSScriptRoot 'bin'

if (!$Out) { $Out = Join-Path $dist 'esp_local-module.zip' }
New-Item -ItemType Directory -Force $dist | Out-Null

# -------- 1. espd 二进制：始终以 tools\espd\dist 为准同步 --------
# 不能写成「只有缺失才拷」——重编译后打包出去的永远是旧二进制，
# zip 里 34,936 B、dist 里 35,376 B，肉眼看不出来。
$espd  = Join-Path $bin 'espd-arm64'
$built = Join-Path $repo 'tools\espd\dist\espd-arm64'
if (Test-Path $built) {
  $stale = $true
  if (Test-Path $espd) {
    $stale = (Get-FileHash $espd -Algorithm MD5).Hash -ne (Get-FileHash $built -Algorithm MD5).Hash
  }
  if ($stale) {
    New-Item -ItemType Directory -Force $bin | Out-Null
    Copy-Item $built $espd -Force
    Write-Host '[1/4] 同步 espd-arm64 <- tools\espd\dist'
  } else {
    Write-Host '[1/4] espd-arm64 已是最新'
  }
} elseif (!(Test-Path $espd)) {
  if (!$AllowNoEspd) {
    throw "缺少 $espd。自 v2.0.0 起预编译二进制不入库，请先执行：`n" +
          "  powershell -ExecutionPolicy Bypass -File tools\espd\build.ps1`n" +
          "或者临时加 -AllowNoEspd 跳过（模块将不含守护进程）。"
  }
}

# -------- 2. 悬浮窗：scoverlay.dex 同步进 bin --------
$dexOut    = Join-Path $bin 'scoverlay.dex'
$dexBuilt  = Join-Path $repo 'scoverlay\dist\scoverlay.dex'
if (Test-Path $dexBuilt) {
  $staleDex = $true
  if (Test-Path $dexOut) {
    $staleDex = (Get-FileHash $dexOut -Algorithm SHA256).Hash -ne (Get-FileHash $dexBuilt -Algorithm SHA256).Hash
  }
  if ($staleDex) {
    Copy-Item $dexBuilt $dexOut -Force
    Write-Host '[2/4] 同步 scoverlay.dex <- scoverlay\dist'
  } else {
    Write-Host '[2/4] scoverlay.dex 已是最新'
  }
} elseif (!(Test-Path $dexOut)) {
  if (!$AllowNoOverlay) {
    throw "缺少 scoverlay.dex。请先执行：`n" +
          "  powershell -ExecutionPolicy Bypass -File scoverlay\build.ps1`n" +
          "或加 -AllowNoOverlay 跳过（模块将没有悬浮窗，只看得到 daemon 状态）。"
  }
  Write-Warning '没有 scoverlay.dex —— 模块不含悬浮窗'
}

# -------- 3. 组装 staging --------
Write-Host '[3/4] 组装 staging ...'
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
New-Item -ItemType Directory -Force $stage | Out-Null

Copy-Item (Join-Path $PSScriptRoot 'module.prop') $stage
Copy-Item (Join-Path $PSScriptRoot 'META-INF') $stage -Recurse
Copy-Item (Join-Path $PSScriptRoot 'service.d') $stage -Recurse
Copy-Item $bin (Join-Path $stage 'bin') -Recurse

# legacy APK 只在真的存在时才带（新方案不需要，刷进去纯属多一个可枚举包）
$apk = Join-Path $repo 'legacy\overlay\dist\esp.apk'
if (Test-Path $apk) {
  $espStage = Join-Path $stage 'esp'
  New-Item -ItemType Directory -Force $espStage | Out-Null
  Copy-Item $apk $espStage
  Write-Host '      附带 legacy esp.apk（仅当 scoverlay.dex 缺失时 supervisor 才用它）'
}

# -------- 4. 打包（entry 用 '/' 且无顶层目录） --------
if (Test-Path $Out) { Remove-Item $Out -Force }
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$zip = [System.IO.Compression.ZipFile]::Open($Out, 'Create')
try {
  $root = (Resolve-Path $stage).Path
  Get-ChildItem $stage -Recurse -File | ForEach-Object {
    $rel = $_.FullName.Substring($root.Length + 1).Replace('\', '/')
    $entry = $zip.CreateEntry($rel, [System.IO.Compression.CompressionLevel]::Optimal)
    $es = $entry.Open()
    $fs = [System.IO.File]::OpenRead($_.FullName)
    try { $fs.CopyTo($es) } finally { $fs.Dispose(); $es.Dispose() }
  }
} finally { $zip.Dispose() }

Remove-Item $stage -Recurse -Force

# -------- 校验：内容清单必须自洽 --------
Write-Host '[4/4] 校验 ...'
$zip2 = [System.IO.Compression.ZipFile]::OpenRead($Out)
try {
  $names = @($zip2.Entries | ForEach-Object { $_.FullName })

  $bad = @($names | Where-Object { $_ -match '97_esp_module|libhw\.so\.gz|libhw\.config' })
  if ($bad.Count -gt 0) { $badList = $bad -join ', '; throw "legacy files still in zip: $badList" }

  $need = @('module.prop','service.d/97_espd.sh','bin/espd-arm64','bin/espd-supervisor.sh',
            'bin/espd.conf','bin/desk-watch.sh','bin/espd_boot.sh','bin/scoverlay-watch.sh')
  if (!$AllowNoEspd)    { $need += 'bin/espd-arm64' }
  if (!$AllowNoOverlay) { $need += 'bin/scoverlay.dex' }
  foreach ($n in ($need | Select-Object -Unique)) {
    if ($names -notcontains $n) { throw "missing required file in zip: $n" }
  }

  # 关键：可执行脚本不该带 CRLF（Android 的 sh 会因 \r 报 "not found"）
  foreach ($n in @('service.d/97_espd.sh','bin/espd-supervisor.sh','bin/espd_boot.sh',
                   'bin/desk-watch.sh','bin/scoverlay-watch.sh')) {
    if ($names -notcontains $n) { continue }
    $e = $zip2.GetEntry($n)
    $sr = New-Object System.IO.StreamReader($e.Open())
    $txt = $sr.ReadToEnd(); $sr.Dispose()
    if ($txt -match "`r`n") { throw "CRLF in shell script: $n（用 .gitattributes 保证 LF）" }
  }
} finally { $zip2.Dispose() }

$item = Get-Item $Out
$md5 = (Get-FileHash $Out -Algorithm MD5).Hash.ToLower()
Write-Host ''
Write-Host ("OK  {0}  {1:N0} B  md5={2}" -f $item.FullName, $item.Length, $md5)
Write-Host '刷入后：service.d → supervisor → espd daemon + scoverlay-watch → 开游戏自动画线。'
