<#
.SYNOPSIS
  Antigravity 汉化自动更新后台引擎（拉取匹配版本补丁、退出时静默应用、或立即重启应用）
#>
param(
  [ValidateSet('Status', 'SyncOnly', 'WatchOnExit', 'ApplyNow', 'Restore')]
  [string]$Mode = 'Status',
  [string]$AsarPath = '',
  [string]$RepoDir = '',
  [string]$DataDir = '',
  [string]$ExePath = '',
  [int]$MaxWaitHours = 24,
  [switch]$NoRelaunch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

. (Join-Path $PSScriptRoot 'asar-common.ps1')

if ([string]::IsNullOrWhiteSpace($AsarPath)) { $AsarPath = $script:DefaultAsarPath }
if ([string]::IsNullOrWhiteSpace($RepoDir)) { $RepoDir = $script:DefaultRepoDir }
if ([string]::IsNullOrWhiteSpace($ExePath)) { $ExePath = $script:DefaultExePath }
$DataDir = Get-ZhDataDir $DataDir

# 封装外部 git 调用：避免 PowerShell 5.1 在 Stop 模式下将 git 正常的 stderr 进度信息误判为致命异常
function Invoke-Git([string[]]$GitArgs) {
  $prevPref = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  try {
    $output = @(& git @GitArgs 2>&1 | ForEach-Object { "$_" })
    return @{ exitCode = $LASTEXITCODE; output = $output }
  } finally {
    $ErrorActionPreference = $prevPref
  }
}

function Ensure-PatchRepo([string]$Dir) {
  if (-not (Test-Path -LiteralPath (Join-Path $Dir '.git') -PathType Container)) {
    $parent = Split-Path -Parent $Dir
    if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    Write-ZhLog $DataDir "本地仓库不存在，开始克隆: $script:DefaultRepoUrl"
    $res = Invoke-Git @('clone', '--depth', '1', $script:DefaultRepoUrl, $Dir)
    if ($res.exitCode -ne 0) { throw "git clone 汉化仓库失败: $($res.output -join ' ')" }
  }
}

# 从远端 tags 中选择与客户端版本完全匹配的最高修订 tag（如 2.38.0 -> 优先 v2.38.0.1 > v2.38.0）
function Find-BestMatchingTag([string]$Dir, [string]$ClientVer) {
  $res = Invoke-Git @('-C', $Dir, 'ls-remote', '--tags', 'origin')
  if ($res.exitCode -ne 0) {
    throw "无法查询远端 GitHub 标签: $($res.output -join ' ')"
  }
  $escaped = [regex]::Escape($ClientVer)
  $candidates = @()
  foreach ($line in $res.output) {
    if ($line -match 'refs/tags/([^\s\^]+)$') {
      $tag = $Matches[1]
      if ($tag -match "^[vV]?$escaped(\.\d+)*$") {
        $norm = ($tag -replace '^[vV]', '')
        $parts = @($norm.Split('.') | ForEach-Object { [int]$_ })
        # 构造可排序键（补齐 5 段，每段 6 位）
        $sortKey = (($parts + @(0,0,0,0,0))[0..4] | ForEach-Object { $_.ToString('D6') }) -join '.'
        $candidates += [PSCustomObject]@{ tag = $tag; sortKey = $sortKey }
      }
    }
  }
  if ($candidates.Count -eq 0) { return $null }
  return ($candidates | Sort-Object -Property sortKey -Descending | Select-Object -First 1).tag
}

function Sync-PatchForVersion([string]$Dir, [string]$ClientVer) {
  Ensure-PatchRepo $Dir
  $readyPath = Join-Path $Dir 'app.asar.ready'

  # 若本地 app.asar.ready 已匹配客户端版本且含汉化指纹，顺带检查远端是否有更新的修订版
  $localReadyVer = if (Test-Path -LiteralPath $readyPath) { Get-AsarVersion $readyPath } else { $null }
  $localReadyOk = ($localReadyVer -eq $ClientVer) -and (Test-AsarLocalized $readyPath)

  $bestTag = $null
  try {
    $bestTag = Find-BestMatchingTag -Dir $Dir -ClientVer $ClientVer
  } catch {
    Write-ZhLog $DataDir "远端 tag 检查失败: $($_.Exception.Message)"
    if ($localReadyOk) {
      Write-ZhLog $DataDir "离线回退：复用本地已匹配的 v$ClientVer 补丁"
      return @{ ok = $true; tag = 'local-cache'; readyPath = $readyPath }
    }
    return @{ ok = $false; reason = 'network_error'; error = $_.Exception.Message }
  }

  if ([string]::IsNullOrEmpty($bestTag)) {
    if ($localReadyOk) {
      return @{ ok = $true; tag = 'local-cache'; readyPath = $readyPath }
    }
    return @{ ok = $false; reason = 'waiting_upstream'; error = "社区尚未发布适配 v$ClientVer 的汉化标签" }
  }

  # 拉取最优 tag 并更新 app.asar.ready
  $state = Read-ZhState $DataDir
  $alreadyOnBestTag = ($localReadyOk -and ($state['syncedTag'] -eq $bestTag))
  if (-not $alreadyOnBestTag) {
    Write-ZhLog $DataDir "匹配到远端标签 $bestTag，开始拉取..."
    $fetchRes = Invoke-Git @('-C', $Dir, 'fetch', '--depth', '1', 'origin', 'tag', $bestTag)
    if ($fetchRes.exitCode -eq 0) {
      [void](Invoke-Git @('-C', $Dir, 'checkout', '-f', 'FETCH_HEAD', '--', 'app.asar.ready'))
    } else {
      Write-ZhLog $DataDir "git fetch 失败 (code=$($fetchRes.exitCode)): $($fetchRes.output -join ' ')"
    }

    # 校验提取后的 app.asar.ready；若无效则兜底从 GitHub Releases 下载
    $vAfter = Get-AsarVersion $readyPath
    $okAfter = ($vAfter -eq $ClientVer) -and (Test-AsarLocalized $readyPath)
    if (-not $okAfter) {
      Write-ZhLog $DataDir "标签内 app.asar.ready 校验未通过，尝试从 Release 下载 $bestTag/app.asar..."
      $dlUrl = "https://github.com/antigravity-cn-community/Antigravity-Chinese-Localization/releases/download/$bestTag/app.asar"
      $dlTmp = Join-Path $Dir "app.asar.dl.$PID"
      try {
        Invoke-WebRequest -Uri $dlUrl -OutFile $dlTmp -UseBasicParsing -TimeoutSec 60
        if ((Get-AsarVersion $dlTmp) -eq $ClientVer -and (Test-AsarLocalized $dlTmp)) {
          [System.IO.File]::Copy($dlTmp, $readyPath, $true)
        }
      } finally {
        if (Test-Path -LiteralPath $dlTmp) { try { [System.IO.File]::Delete($dlTmp) } catch {} }
      }
    }
  }

  $finalVer = Get-AsarVersion $readyPath
  if ($finalVer -eq $ClientVer -and (Test-AsarLocalized $readyPath)) {
    return @{ ok = $true; tag = $bestTag; readyPath = $readyPath }
  }
  return @{ ok = $false; reason = 'patch_invalid'; error = "拉取后的补丁版本(v$finalVer)与客户端(v$ClientVer)不一致或无指纹" }
}

function Update-StateSnapshot([hashtable]$Extra) {
  $state = Read-ZhState $DataDir
  if (Test-Path -LiteralPath $AsarPath -PathType Leaf) {
    $item = Get-Item -LiteralPath $AsarPath
    $state['asarLength'] = $item.Length
    $state['asarMtimeTicks'] = $item.LastWriteTimeUtc.Ticks
    $state['version'] = Get-AsarVersion $AsarPath
    $state['localized'] = Test-AsarLocalized $AsarPath
  }
  foreach ($k in $Extra.Keys) {
    $state[$k] = $Extra[$k]
  }
  $state['updatedAt'] = (Get-Date).ToString('o')
  Write-ZhState $DataDir $state
  return $state
}

switch ($Mode) {
  'Status' {
    $exists = Test-Path -LiteralPath $AsarPath -PathType Leaf
    $ver = if ($exists) { Get-AsarVersion $AsarPath } else { $null }
    $loc = if ($exists) { Test-AsarLocalized $AsarPath } else { $false }
    $readyPath = Join-Path $RepoDir 'app.asar.ready'
    $readyVer = if (Test-Path -LiteralPath $readyPath) { Get-AsarVersion $readyPath } else { $null }
    $state = Read-ZhState $DataDir
    $workerAlive = Test-ZhWorkerAlive $state['workerPid']
    $logFile = Join-Path $DataDir 'auto-updater.log'
    # 强制转纯字符串数组，避免 PowerShell 5.1 Get-Content 附带的 PSDrive/PSPath 元数据导致 JSON 膨胀
    $recentLogs = [System.Collections.ArrayList]::new()
    if (Test-Path -LiteralPath $logFile) {
      foreach ($ln in (Get-Content -LiteralPath $logFile -Tail 10 -Encoding UTF8)) {
        [void]$recentLogs.Add([string]$ln)
      }
    }

    $res = [PSCustomObject]@{
      asarExists = $exists
      clientVersion = $ver
      localized = $loc
      localPatchVersion = $readyVer
      workerAlive = $workerAlive
      workerStatus = $state['workerStatus']
      syncedTag = $state['syncedTag']
      dataDir = $DataDir
      recentLogs = $recentLogs.ToArray()
    }
    [Console]::Out.WriteLine(($res | ConvertTo-Json -Depth 4))
    exit 0
  }

  'SyncOnly' {
    $ver = Get-AsarVersion $AsarPath
    $loc = Test-AsarLocalized $AsarPath
    if ($loc) {
      Update-StateSnapshot @{ workerStatus = 'already_localized'; workerPid = $null } | Out-Null
      [Console]::Out.WriteLine((@{ status = 'already_localized'; version = $ver } | ConvertTo-Json -Compress))
      exit 0
    }
    $sync = Sync-PatchForVersion -Dir $RepoDir -ClientVer $ver
    if ($sync.ok) {
      Update-StateSnapshot @{ workerStatus = 'synced'; syncedTag = $sync.tag; lastError = $null } | Out-Null
      [Console]::Out.WriteLine((@{ status = 'synced'; version = $ver; tag = $sync.tag; readyPath = $sync.readyPath } | ConvertTo-Json -Compress))
      exit 0
    } else {
      Update-StateSnapshot @{ workerStatus = $sync.reason; lastError = $sync.error } | Out-Null
      [Console]::Out.WriteLine((@{ status = $sync.reason; version = $ver; error = $sync.error } | ConvertTo-Json -Compress))
      exit 2
    }
  }

  'WatchOnExit' {
    $ver = Get-AsarVersion $AsarPath
    if ([string]::IsNullOrEmpty($ver)) {
      Write-ZhLog $DataDir "无法解析客户端版本，退出守护"
      exit 1
    }
    if (Test-AsarLocalized $AsarPath) {
      Update-StateSnapshot @{ workerStatus = 'already_localized'; workerPid = $null } | Out-Null
      exit 0
    }

    Update-StateSnapshot @{ workerStatus = 'syncing'; workerPid = $PID; lastError = $null } | Out-Null
    $sync = Sync-PatchForVersion -Dir $RepoDir -ClientVer $ver
    if (-not $sync.ok) {
      Write-ZhLog $DataDir "拉取 v$ver 补丁未就绪 ($($sync.reason)): $($sync.error)"
      Update-StateSnapshot @{ workerStatus = $sync.reason; workerPid = $null; lastError = $sync.error } | Out-Null
      exit 2
    }

    Write-ZhLog $DataDir "v$ver 补丁 ($($sync.tag)) 已就绪，等待 Antigravity 退出后自动静默应用..."
    Update-StateSnapshot @{ workerStatus = 'ready_on_exit'; workerPid = $PID; syncedTag = $sync.tag; lastError = $null } | Out-Null

    $deadline = (Get-Date).AddHours($MaxWaitHours)
    while ((Get-Date) -lt $deadline) {
      # 如果已经有别的流程完成了汉化，直接退出
      if (Test-AsarLocalized $AsarPath) {
        Write-ZhLog $DataDir "检测到客户端已汉化，退出等待循环"
        Update-StateSnapshot @{ workerStatus = 'already_localized'; workerPid = $null } | Out-Null
        exit 0
      }

      $procs = @(Get-Process -Name 'Antigravity' -ErrorAction SilentlyContinue)
      if ($procs.Count -eq 0) {
        Start-Sleep -Milliseconds 1500
        # 二次确认已完全退出
        if (@(Get-Process -Name 'Antigravity' -ErrorAction SilentlyContinue).Count -eq 0) {
          try {
            $applyRes = Invoke-SafeAsarInstall -AsarPath $AsarPath -ReadyPath $sync.readyPath -DataDir $DataDir
            Update-StateSnapshot @{ workerStatus = $applyRes.status; workerPid = $null; syncedTag = $sync.tag; lastError = $null } | Out-Null
            Write-ZhLog $DataDir "退出后自动汉化完成: $($applyRes.status) (v$($applyRes.version))"
            exit 0
          } catch {
            Write-ZhLog $DataDir "退出后自动写入失败: $($_.Exception.Message)"
            Update-StateSnapshot @{ workerStatus = 'apply_failed'; workerPid = $null; lastError = $_.Exception.Message } | Out-Null
            exit 1
          }
        }
      }
      Start-Sleep -Seconds 5
    }

    Write-ZhLog $DataDir "等待客户端退出超时（$MaxWaitHours 小时），守护自动退出"
    Update-StateSnapshot @{ workerStatus = 'watch_timeout'; workerPid = $null } | Out-Null
    exit 0
  }

  'ApplyNow' {
    $ver = Get-AsarVersion $AsarPath
    if (Test-AsarLocalized $AsarPath) {
      [Console]::Out.WriteLine((@{ status = 'already_localized'; version = $ver } | ConvertTo-Json -Compress))
      exit 0
    }
    $sync = Sync-PatchForVersion -Dir $RepoDir -ClientVer $ver
    if (-not $sync.ok) {
      Update-StateSnapshot @{ workerStatus = $sync.reason; lastError = $sync.error } | Out-Null
      [Console]::Out.WriteLine((@{ status = $sync.reason; version = $ver; error = $sync.error } | ConvertTo-Json -Compress))
      exit 2
    }

    # 如果当前没有 Antigravity 在运行，直接就地替换
    if (@(Get-Process -Name 'Antigravity' -ErrorAction SilentlyContinue).Count -eq 0) {
      $applyRes = Invoke-SafeAsarInstall -AsarPath $AsarPath -ReadyPath $sync.readyPath -DataDir $DataDir
      Update-StateSnapshot @{ workerStatus = $applyRes.status; workerPid = $null; syncedTag = $sync.tag } | Out-Null
      [Console]::Out.WriteLine(($applyRes | ConvertTo-Json -Compress))
      exit 0
    }

    # 若 Antigravity 正在运行，生成分离式一次性应用脚本（延迟 2 秒后关闭进程、备份替换并重启）
    $runnerPath = Join-Path $DataDir 'apply-now-runner.ps1'
    $commonPath = Join-Path $PSScriptRoot 'asar-common.ps1'
    $relaunchFlag = if ($NoRelaunch) { '$false' } else { '$true' }
    $runnerCode = @"
`$ErrorActionPreference = 'Stop'
. '$($commonPath -replace "'","''")'
`$DataDir = '$($DataDir -replace "'","''")'
`$AsarPath = '$($AsarPath -replace "'","''")'
`$ReadyPath = '$($sync.readyPath -replace "'","''")'
`$ExePath = '$($ExePath -replace "'","''")'
`$Relaunch = $relaunchFlag
Start-Sleep -Seconds 2
Write-ZhLog `$DataDir 'ApplyNow: 正在关闭 Antigravity 以应用汉化补丁...'
Get-Process -Name 'Antigravity','language_server*' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
for (`$i = 0; `$i -lt 20; `$i++) {
  if (@(Get-Process -Name 'Antigravity' -ErrorAction SilentlyContinue).Count -eq 0) { break }
  Start-Sleep -Milliseconds 500
}
Start-Sleep -Milliseconds 800
try {
  `$res = Invoke-SafeAsarInstall -AsarPath `$AsarPath -ReadyPath `$ReadyPath -DataDir `$DataDir
  `$item = Get-Item -LiteralPath `$AsarPath
  `$st = Read-ZhState `$DataDir
  `$st['asarLength'] = `$item.Length
  `$st['asarMtimeTicks'] = `$item.LastWriteTimeUtc.Ticks
  `$st['version'] = `$res.version
  `$st['localized'] = `$true
  `$st['workerStatus'] = 'applied'
  `$st['workerPid'] = `$null
  `$st['updatedAt'] = (Get-Date).ToString('o')
  Write-ZhState `$DataDir `$st
} catch {
  Write-ZhLog `$DataDir "ApplyNow 失败: `$(`$_.Exception.Message)"
}
if (`$Relaunch -and (Test-Path -LiteralPath `$ExePath -PathType Leaf)) {
  Start-Process -FilePath `$ExePath
}
"@
    # 使用 UTF-8 with BOM 写入，确保中文 Windows PowerShell 5.1 绝不按 GBK 误解析
    [System.IO.File]::WriteAllText($runnerPath, $runnerCode, (New-Object System.Text.UTF8Encoding($true)))
    $cmdLine = "powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$runnerPath`""
    $runnerPid = Start-DetachedPowerShell -CommandLine $cmdLine
    Write-ZhLog $DataDir "ApplyNow: 已脱离拉起重启应用进程 PID=$runnerPid (v$ver / $($sync.tag))"
    [Console]::Out.WriteLine((@{ status = 'scheduled_restart'; version = $ver; tag = $sync.tag; runnerPid = $runnerPid } | ConvertTo-Json -Compress))
    exit 0
  }

  'Restore' {
    $bakPath = Join-Path (Split-Path -Parent $AsarPath) 'app.asar.bak'
    if (-not (Test-Path -LiteralPath $bakPath -PathType Leaf)) {
      throw "未找到原版备份文件: $bakPath"
    }
    if (Test-AsarLocalized $bakPath) {
      throw "备份文件含汉化指纹，已拒绝还原"
    }
    if (@(Get-Process -Name 'Antigravity' -ErrorAction SilentlyContinue).Count -gt 0) {
      throw "请先退出 Antigravity 客户端后再执行还原"
    }
    [System.IO.File]::Copy($bakPath, $AsarPath, $true)
    Update-StateSnapshot @{ workerStatus = 'restored'; workerPid = $null } | Out-Null
    [Console]::Out.WriteLine((@{ status = 'restored'; version = (Get-AsarVersion $AsarPath) } | ConvertTo-Json -Compress))
    exit 0
  }
}
