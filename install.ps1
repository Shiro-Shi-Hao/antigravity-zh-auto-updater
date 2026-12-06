<#
.SYNOPSIS
  一键安装 Antigravity 汉化自动更新守护插件（zh-auto-updater）
#>
param(
  [string]$TargetDir = (Join-Path $env:USERPROFILE '.gemini\config\plugins\zh-auto-updater')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$srcDir = $PSScriptRoot
$itemsToCopy = @('plugin.json', 'hooks.json', 'README.md', 'LICENSE', 'scripts', 'skills')

Write-Host "=====================================================" -ForegroundColor Cyan
Write-Host " Antigravity 汉化自动更新守护插件 (zh-auto-updater) 安装" -ForegroundColor Cyan
Write-Host "=====================================================" -ForegroundColor Cyan
Write-Host "目标目录: $TargetDir"

if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
  Write-Warning "未检测到 git 命令，插件拉取 GitHub 汉化补丁需要 git（https://git-scm.com）。仍将继续完成插件文件安装。"
}

if (-not (Test-Path -LiteralPath $TargetDir -PathType Container)) {
  New-Item -ItemType Directory -Path $TargetDir -Force | Out-Null
}

foreach ($item in $itemsToCopy) {
  $srcPath = Join-Path $srcDir $item
  $dstPath = Join-Path $TargetDir $item
  if (Test-Path -LiteralPath $srcPath) {
    Copy-Item -LiteralPath $srcPath -Destination $dstPath -Recurse -Force
  }
}

Write-Host ""
Write-Host "[成功] 插件已安装至: $TargetDir" -ForegroundColor Green
Write-Host "Antigravity 将自动发现并加载该插件（无需重启，新对话立即生效）。"
Write-Host "可在 Antigravity 设置 -> Customizations 中查看或开关本插件。"
