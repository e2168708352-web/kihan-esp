<#
  build.ps1 — 一键构建（仓库根）

  依次执行：
    1) tools\espd\build.ps1       → espd-arm64 / espd-arm（NDK 交叉编译）
    2) scoverlay\build.ps1        → scoverlay.dex（javac + d8）
    3) module\build-module.ps1    → dist\esp_local-module.zip（刷机模块）

  用法：
    powershell -ExecutionPolicy Bypass -File build.ps1
    powershell -ExecutionPolicy Bypass -File build.ps1 -NoModule
    powershell -ExecutionPolicy Bypass -File build.ps1 -Abi arm64

  依赖：
    ANDROID_HOME  指向 Android SDK（需 ndk / build-tools / platforms）
    javac 17+     在 PATH
#>
param(
  [switch]$NoModule,
  [ValidateSet('arm64','arm','all')]
  [string]$Abi = 'all'
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot

function Step([string]$title, [scriptblock]$body) {
  Write-Host ''
  Write-Host "===== $title =====" -ForegroundColor Cyan
  & $body
}

$t0 = Get-Date

Step '1/3 espd（NDK）' {
  & (Join-Path $root 'tools\espd\build.ps1') -Abi $Abi
}

Step '2/3 ScOverlay（dex）' {
  & (Join-Path $root 'scoverlay\build.ps1')
}

if (!$NoModule) {
  Step '3/3 模块 zip' {
    & (Join-Path $root 'module\build-module.ps1')
  }
}

Write-Host ''
Write-Host '===== 产物 =====' -ForegroundColor Cyan
$artifacts = @(
  (Join-Path $root 'tools\espd\dist\espd-arm64'),
  (Join-Path $root 'scoverlay\dist\scoverlay.dex'),
  (Join-Path $root 'dist\esp_local-module.zip')
)
foreach ($a in $artifacts) {
  if (Test-Path $a) {
    $i = Get-Item $a
    $h = (Get-FileHash $a -Algorithm SHA256).Hash.Substring(0, 16).ToLower()
    Write-Host ("  {0,-42} {1,9:N0} B  sha256:{2}…" -f $i.Name, $i.Length, $h)
  } else {
    Write-Host ("  {0,-42} 缺失" -f (Split-Path $a -Leaf)) -ForegroundColor Yellow
  }
}
Write-Host ''
Write-Host ("耗时 {0:N1}s" -f ((Get-Date) - $t0).TotalSeconds)
