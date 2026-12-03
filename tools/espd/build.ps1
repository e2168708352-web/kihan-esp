<#
  build.ps1 — 用本地 NDK 交叉编译 espd（arm64-v8a / armeabi-v7a）

  不需要 cmake，源码直编。NDK 28.2 自带 clang 19。
  生成两个产物：dist/espd-arm64（主用）、dist/espd-arm（兼容 32 位设备）
  并顺带在本机编一个 x86_64 版本做投影数学自测（如果 host clang 可用）。

  用法：
    powershell -ExecutionPolicy Bypass -File tools\espd\build.ps1
    powershell -ExecutionPolicy Bypass -File tools\espd\build.ps1 -Abi arm64
#>
param(
  [ValidateSet('arm64','arm','all')]
  [string]$Abi = 'all',
  # 额外编译数学往返测试（push 到设备跑，验证投影/四元数没有算反）
  [switch]$WithTest
)

$ErrorActionPreference = 'Stop'

$ndkRoot = Join-Path $env:ANDROID_HOME 'ndk'
if (!(Test-Path $ndkRoot)) { throw "找不到 NDK：$ndkRoot（ANDROID_HOME=$env:ANDROID_HOME）" }

# 按数值选最新 NDK，不能按目录名字符串排序：
# 同时装了 9.x 和 28.x 时，字符串降序会把 "9.0.x" 排在 "28.2.x" 前面。
function Get-NdkVersion([string]$n) {
  $m = [regex]::Match($n, '^(\d+)\.(\d+)\.(\d+)')
  if (!$m.Success) { return $null }
  return [version]("{0}.{1}.{2}" -f $m.Groups[1].Value, $m.Groups[2].Value, $m.Groups[3].Value)
}
$ndk = Get-ChildItem $ndkRoot -Directory |
  ForEach-Object { [pscustomobject]@{ Dir = $_.FullName; Ver = (Get-NdkVersion $_.Name) } } |
  Where-Object { $_.Ver } |
  Sort-Object Ver -Descending |
  Select-Object -First 1 -ExpandProperty Dir
if (!$ndk) { throw "在 $ndkRoot 下找不到可用的 NDK（目录名应为 版本号，如 28.2.13676358）" }
Write-Host "[info] NDK = $ndk"

$hostTag = 'windows-x86_64'
$clang   = Join-Path $ndk "toolchains\llvm\prebuilt\$hostTag\bin\clang.exe"
$sysroot = Join-Path $ndk "toolchains\llvm\prebuilt\$hostTag\sysroot"
$strip   = Join-Path $ndk "toolchains\llvm\prebuilt\$hostTag\bin\llvm-strip.exe"
if (!(Test-Path $clang)) { throw "找不到 clang：$clang" }

$dist = Join-Path $PSScriptRoot 'dist'
New-Item -ItemType Directory -Force $dist | Out-Null

$sources = @(
  (Join-Path $PSScriptRoot 'main.c'),
  (Join-Path $PSScriptRoot 'vm.c'),
  (Join-Path $PSScriptRoot 'scan.c'),
  (Join-Path $PSScriptRoot 'util.c'),
  (Join-Path $PSScriptRoot 'project.c'),
  (Join-Path $PSScriptRoot 'udp.c')
)

$abis = if ($Abi -eq 'all') { @('arm64','arm') } else { @($Abi) }
foreach ($a in $abis) {
  $target = if ($a -eq 'arm64') { 'aarch64-linux-android24' } else { 'armv7a-linux-androideabi24' }
  $out = Join-Path $dist "espd-$a"
  Write-Host "[build] $a -> $out"
  & $clang --target=$target --sysroot=$sysroot -O2 -fPIE -pie -Wall -Wextra `
    -o $out @sources -lm
  if ($LASTEXITCODE -ne 0) { throw "clang ($a) failed: $LASTEXITCODE" }
  if (Test-Path $strip) { & $strip --strip-all $out }
  $item = Get-Item $out
  $md5 = (Get-FileHash $out -Algorithm MD5).Hash.ToLower()
  Write-Host ("  OK  {0:N0} B  md5={1}" -f $item.Length, $md5)

  if ($WithTest) {
    # 数学往返测试：把投影/四元数往返算一遍，专门防「线画歪/方向反」这类回归。
    $t = Join-Path $dist "espd-math-test-$a"
    Write-Host "[test ] $a -> $t"
    & $clang --target=$target --sysroot=$sysroot -O1 -fPIE -pie -Wall -Wextra `
      -o $t (Join-Path $PSScriptRoot 'test_math.c') (Join-Path $PSScriptRoot 'project.c') -lm
    if ($LASTEXITCODE -ne 0) { throw "clang test_math ($a) failed: $LASTEXITCODE" }
  }
}
Write-Host '完成。产物在 tools\espd\dist\'
if ($WithTest) { Write-Host '把 dist\espd-math-test-arm64 push 到设备直接跑，期望 "ALL PASS"。' }
