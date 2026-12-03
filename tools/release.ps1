<#
  release.ps1 — 发布/清理 GitHub Release 附件（用 REST API，不依赖 gh CLI）

  需要环境变量 GITHUB_TOKEN（Personal access token，至少 repo 权限）。
  token 只从环境变量读，不写盘、不回显。

  用法：
    # 1) 看当前所有 release 与附件（含 id，删附件要用）
    powershell -ExecutionPolicy Bypass -File tools\release.ps1 -List

    # 2) 删掉 v2.0.0 里那个已废弃的 APK 附件
    powershell -ExecutionPolicy Bypass -File tools\release.ps1 -Tag v2.0.0 -DeleteAsset esp.apk

    # 3) 用当前构建产物发新 release（espd-arm64 + scoverlay.dex + 模块 zip）
    powershell -ExecutionPolicy Bypass -File tools\release.ps1 -Tag v2.3 -Create -Upload

  产物来源：
    tools\espd\dist\espd-arm64
    scoverlay\dist\scoverlay.dex
    dist\esp_local-module.zip
#>
param(
  [string]$Repo = 'e2168708352-web/kihan-esp',
  [string]$Tag = '',
  [switch]$List,
  [switch]$Create,
  [switch]$Upload,
  [string]$DeleteAsset = '',
  [string]$Notes = '',
  [switch]$Draft
)

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent

function Get-Token {
  $t = $env:GITHUB_TOKEN
  if (!$t) { $t = $env:GH_TOKEN }
  if (!$t) {
    throw "未设置 GITHUB_TOKEN。生成方式：GitHub → Settings → Developer settings → " +
          "Personal access tokens → Fine-grained token（仓库选 $Repo，权限 Contents: Read and write），" +
          "然后在当前 PowerShell 里 `$env:GITHUB_TOKEN='...'` 再重跑本脚本。"
  }
  return $t
}

function Api([string]$method, [string]$path, $body = $null) {
  $token = Get-Token
  $uri = "https://api.github.com$path"
  $h = @{
    'Authorization'        = "Bearer $token"
    'Accept'               = 'application/vnd.github+json'
    'User-Agent'           = 'kihan-esp-release'
    'X-GitHub-Api-Version' = '2022-11-28'
  }
  if ($body) {
    return Invoke-RestMethod -Method $method -Uri $uri -Headers $h -Body ($body | ConvertTo-Json -Depth 6) -ContentType 'application/json'
  }
  return Invoke-RestMethod -Method $method -Uri $uri -Headers $h
}

function Get-Releases { return @(Api GET "/repos/$Repo/releases?per_page=100") }

if ($List) {
  $rels = Get-Releases
  if ($rels.Count -eq 0) { Write-Host '（没有任何 release）'; return }
  foreach ($r in $rels) {
    Write-Host ("=== {0}  draft={1} prerelease={2}  {3}" -f $r.tag_name, $r.draft, $r.prerelease, $r.published_at)
    if ($r.assets.Count -eq 0) { Write-Host '    （无附件）' }
    foreach ($a in $r.assets) {
      Write-Host ("    [id={0}] {1,-28} {2,10:N0} B  downloads={3}" -f $a.id, $a.name, $a.size, $a.download_count)
    }
  }
  return
}

if (!$Tag) { throw '缺少 -Tag（-List 之外的操作都需要指定 tag）' }

$rels = Get-Releases
$rel = $rels | Where-Object { $_.tag_name -eq $Tag } | Select-Object -First 1

if ($DeleteAsset) {
  if (!$rel) { throw "找不到 release $Tag" }
  $asset = $rel.assets | Where-Object { $_.name -eq $DeleteAsset } | Select-Object -First 1
  if (!$asset) {
    Write-Host "release $Tag 里没有附件 $DeleteAsset（可能已经删过）"
    return
  }
  Api DELETE "/repos/$Repo/releases/assets/$($asset.id)" | Out-Null
  Write-Host "已删除：$Tag / $DeleteAsset（id=$($asset.id)）"
  return
}

if ($Create) {
  if ($rel) { Write-Host "release $Tag 已存在，跳过创建（如需重发先手动删掉）" }
  else {
    $body = @{
      tag_name         = $Tag
      name             = $Tag
      body             = $(if ($Notes) { $Notes } else { "自动发布：espd + ScOverlay（无 APK）" })
      draft            = [bool]$Draft
      prerelease       = $false
      generate_release_notes = $true
    }
    $rel = Api POST "/repos/$Repo/releases" $body
    Write-Host "已创建 release $Tag（id=$($rel.id)）"
  }
}

if ($Upload) {
  if (!$rel) { throw "release $Tag 不存在，先加 -Create" }
  $files = @(
    (Join-Path $root 'tools\espd\dist\espd-arm64'),
    (Join-Path $root 'scoverlay\dist\scoverlay.dex'),
    (Join-Path $root 'dist\esp_local-module.zip')
  )
  $token = Get-Token
  foreach ($f in $files) {
    if (!(Test-Path $f)) { Write-Warning "缺少产物，跳过：$f（先跑 build.ps1）"; continue }
    $name = Split-Path $f -Leaf
    if ($rel.assets | Where-Object { $_.name -eq $name }) {
      Write-Host "已存在同名附件，跳过：$name"
      continue
    }
    $uri = "https://uploads.github.com/repos/$Repo/releases/$($rel.id)/assets?name=$name"
    $h = @{ 'Authorization' = "Bearer $token"; 'Accept' = 'application/vnd.github+json'; 'User-Agent' = 'kihan-esp-release' }
    $r = Invoke-RestMethod -Method POST -Uri $uri -Headers $h -InFile $f -ContentType 'application/octet-stream'
    $sha = (Get-FileHash $f -Algorithm SHA256).Hash.ToLower()
    Write-Host ("已上传 {0}  {1:N0} B  sha256={2}" -f $name, (Get-Item $f).Length, $sha)
  }
  Write-Host ''
  Write-Host "提醒：把上面的 sha256 写进 release notes 与 SECURITY.md 的产物清单。"
}
