<#
  build.ps1 — 编译 ScOverlay（纯 SurfaceControl 悬浮窗，无 APK）

  产物：dist/scoverlay.dex
  依赖：JDK 17+ (javac)、Android build-tools (d8)、android.jar

  用法：
    powershell -ExecutionPolicy Bypass -File scoverlay\build.ps1
    powershell -ExecutionPolicy Bypass -File scoverlay\build.ps1 -Api 35
    powershell -ExecutionPolicy Bypass -File scoverlay\build.ps1 -AndroidJar D:\path\android.jar

  说明：
    - 内部类（ScOverlay$Target / ScOverlay$Self）必须一起传给 d8，
      否则报 nest mates / NoClassDefFoundError。
    - 本脚本只做「编译 + 转 dex」，不做签名打包（本方案不需要 APK）。
#>
param(
  [int]$Api = 35,
  [string]$AndroidJar = ''
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$src  = Join-Path $root 'src'
$out  = Join-Path $root 'dist'
$cls  = Join-Path $root 'build\classes'

# ---------- 1. 定位 javac / d8 ----------
$javac = (Get-Command javac -ErrorAction SilentlyContinue).Source
if (!$javac) { throw '找不到 javac，请安装 JDK 17+ 并加入 PATH' }

$sdk = $env:ANDROID_HOME
if (!$sdk) { $sdk = $env:ANDROID_SDK_ROOT }
if (!$sdk) { throw '未设置 ANDROID_HOME / ANDROID_SDK_ROOT' }

# build-tools 取版本号最大的一个。
# 只认纯 x.y.z 的目录名：预览版叫 "36.0.0-rc1" 之类，以前用
# [version]($name -replace '[^0-9.]','') 会在脚本块里直接抛异常，整个构建挂掉。
$btRoot = Join-Path $sdk 'build-tools'
if (!(Test-Path $btRoot)) { throw "找不到 build-tools：$btRoot" }
$btDirs = Get-ChildItem $btRoot -Directory
$bt = ($btDirs |
  Where-Object { $_.Name -match '^\d+(\.\d+){1,2}$' } |
  ForEach-Object { [pscustomobject]@{ Dir = $_.FullName; Ver = [version]$_.Name } } |
  Sort-Object Ver -Descending |
  Select-Object -First 1 -ExpandProperty Dir)
if (!$bt) {
  # 全是不规范的目录名：退回字符串排序，至少给出一个明确的候选
  $bt = ($btDirs | Sort-Object Name -Descending | Select-Object -First 1).FullName
}
if (!$bt) { throw "找不到 build-tools：$btRoot" }
$d8 = Join-Path $bt 'd8.bat'
if (!(Test-Path $d8)) { $d8 = Join-Path $bt 'd8' }
if (!(Test-Path $d8)) { throw "找不到 d8：$bt" }

# ---------- 2. 定位 android.jar ----------
if (!$AndroidJar) {
  $cand = Join-Path $sdk "platforms\android-$Api\android.jar"
  if (!(Test-Path $cand)) {
    $platRoot = Join-Path $sdk 'platforms'
    if (!(Test-Path $platRoot)) { throw "找不到 platforms 目录：$platRoot" }
    # 只认 android-<数字> 形态：预览版 platform 目录名里可能没有纯数字，
    # 直接 [int] 转换会得到 0 甚至抛异常。
    $plat = (Get-ChildItem $platRoot -Directory |
             Where-Object { $_.Name -match '^android-(\d+)$' } |
             ForEach-Object { [pscustomobject]@{ Dir = $_.FullName; Api = [int]($_.Name -replace '^android-','') } } |
             Sort-Object Api -Descending |
             Select-Object -First 1 -ExpandProperty Dir)
    if (!$plat) { throw "在 $platRoot 下没有 android-<数字> 形态的平台目录，请用 -AndroidJar 指定" }
    $cand = Join-Path $plat 'android.jar'
  }
  if (!(Test-Path $cand)) { throw '找不到 android.jar，请用 -AndroidJar 指定' }
  $AndroidJar = $cand
}

Write-Host "[info] javac  = $javac"
Write-Host "[info] d8     = $d8"
Write-Host "[info] jar    = $AndroidJar"

# ---------- 3. 清理 ----------
foreach ($d in @($out, $cls)) {
  if (Test-Path $d) { Remove-Item $d -Recurse -Force }
  New-Item -ItemType Directory -Force $d | Out-Null
}

# ---------- 4. javac ----------
$javaSrc = Join-Path $src 'ScOverlay.java'
if (!(Test-Path $javaSrc)) { throw "找不到源码：$javaSrc" }

Write-Host '[build] javac ...'
& $javac --release 17 -encoding UTF-8 -cp $AndroidJar -d $cls $javaSrc
if ($LASTEXITCODE -ne 0) { throw "javac 失败：$LASTEXITCODE" }

# ---------- 5. d8（内部类必须一起传） ----------
$classFiles = Get-ChildItem $cls -Recurse -Filter '*.class' | ForEach-Object { $_.FullName }
if ($classFiles.Count -eq 0) { throw '没有生成任何 .class' }
Write-Host "[build] d8   ($($classFiles.Count) 个 class)"

& $d8 --lib $AndroidJar --min-api 24 --output $out @classFiles
if ($LASTEXITCODE -ne 0) { throw "d8 失败：$LASTEXITCODE" }

# d8 输出固定名为 classes.dex，改名为 scoverlay.dex
$produced = Join-Path $out 'classes.dex'
$final    = Join-Path $out 'scoverlay.dex'
if (!(Test-Path $produced)) { throw "d8 未生成 classes.dex（检查 --output 目录）" }
Move-Item -Force $produced $final

$item = Get-Item $final
$sha  = (Get-FileHash $final -Algorithm SHA256).Hash.ToLower()
Write-Host ''
Write-Host ("  OK  {0:N0} B  sha256={1}" -f $item.Length, $sha)
Write-Host "产物：$final"
Write-Host ''
Write-Host '部署：'
Write-Host '  adb push dist\scoverlay.dex /data/local/tmp/scoverlay.dex'
Write-Host '  sh ~/espd-all.sh'
