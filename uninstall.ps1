<#
.SYNOPSIS
  一键卸载 Antigravity 汉化自动更新守护插件（zh-auto-updater）
#>
param(
  [string]$TargetDir = (Join-Path $env:USERPROFILE '.gemini\config\plugins\zh-auto-updater')
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

if (Test-Path -LiteralPath $TargetDir -PathType Container) {
  Remove-Item -LiteralPath $TargetDir -Recurse -Force
  Write-Host "[成功] 已卸载插件目录: $TargetDir" -ForegroundColor Green
} else {
  Write-Host "[提示] 未找到插件目录: $TargetDir（可能已卸载）" -ForegroundColor Yellow
}
