<#
.SYNOPSIS
  Antigravity SessionStart 生命周期钩子：毫秒级检测客户端是否升级导致汉化失效；
  平时已汉化直接零开销放行，失效时后台拉起自动同步与退出静默应用守护进程，并零 Token 内联提醒用户。
#>
param(
  [string]$AsarPath = '',
  [string]$RepoDir = '',
  [string]$DataDir = '',
  [switch]$NoSpawn
)

$ErrorActionPreference = 'SilentlyContinue'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# 吞掉 stdin（遵守钩子 I/O 契约，避免管道阻塞）
try {
  if ([Console]::IsInputRedirected) {
    [void][Console]::In.ReadToEnd()
  }
} catch {}

function Emit-HookJson([hashtable]$Obj) {
  $json = if ($Obj.Count -eq 0) { '{}' } else { $Obj | ConvertTo-Json -Depth 6 -Compress }
  [Console]::Out.WriteLine($json)
}

function Emit-UserNotice([string]$Markdown) {
  Emit-HookJson @{
    injectSteps = @(
      @{
        systemMessage = @{
          systemMessage = ''
          metadata = @{
            user_markdown = $Markdown
          }
        }
      }
    )
  }
}

try {
  . (Join-Path $PSScriptRoot 'asar-common.ps1')

  if ([string]::IsNullOrWhiteSpace($AsarPath)) { $AsarPath = $script:DefaultAsarPath }
  if ([string]::IsNullOrWhiteSpace($RepoDir)) { $RepoDir = $script:DefaultRepoDir }
  $DataDir = Get-ZhDataDir $DataDir

  if (-not (Test-Path -LiteralPath $AsarPath -PathType Leaf)) {
    Emit-HookJson @{}
    exit 0
  }

  $item = Get-Item -LiteralPath $AsarPath
  $state = Read-ZhState $DataDir

  # 极速快路径：文件大小与修改时间未变化，且上次已确认为汉化状态 -> 零扫描直接放行
  if ($state.ContainsKey('asarLength') -and $state.ContainsKey('asarMtimeTicks') -and
      $state['asarLength'] -eq $item.Length -and
      $state['asarMtimeTicks'] -eq $item.LastWriteTimeUtc.Ticks -and
      $state['localized'] -eq $true) {
    Emit-HookJson @{}
    exit 0
  }

  # 文件发生变化或首次检测：扫描实际指纹与版本号
  $isLocalized = Test-AsarLocalized $AsarPath
  $clientVer = Get-AsarVersion $AsarPath

  $state['asarLength'] = $item.Length
  $state['asarMtimeTicks'] = $item.LastWriteTimeUtc.Ticks
  $state['version'] = $clientVer
  $state['localized'] = $isLocalized

  if ($isLocalized) {
    $state['workerStatus'] = 'localized'
    $state['workerPid'] = $null
    $state['updatedAt'] = (Get-Date).ToString('o')
    Write-ZhState $DataDir $state
    Emit-HookJson @{}
    exit 0
  }

  # 检测到未汉化（客户端刚被官方更新覆盖）
  $workerAlive = Test-ZhWorkerAlive $state['workerPid']
  $status = "$($state['workerStatus'])"

  if ($workerAlive) {
    if ($status -eq 'ready_on_exit') {
      Emit-UserNotice "**[汉化自动更新]** 检测到 Antigravity 已升级至 ``v$clientVer``，对应汉化补丁（``$($state['syncedTag'])``）已就绪，**关闭客户端后将自动静默安装**；若想现在生效，可直接回复「立即应用汉化」。"
    } else {
      Emit-UserNotice "**[汉化自动更新]** 检测到 Antigravity 已升级至 ``v$clientVer``，正在后台自动拉取匹配补丁，就绪后关闭客户端将自动安装。"
    }
    exit 0
  }

  # 若 15 分钟内刚确认过社区尚未发布该版本，避免频繁请求 GitHub
  if ($status -eq 'waiting_upstream' -and $state.ContainsKey('updatedAt')) {
    try {
      $lastTime = [DateTimeOffset]::Parse("$($state['updatedAt'])")
      if (([DateTimeOffset]::Now - $lastTime).TotalMinutes -lt 15) {
        Emit-UserNotice "**[汉化自动更新]** 检测到 Antigravity 已升级至 ``v$clientVer``，社区暂未发布对应版本补丁，稍后新对话会自动重试检测。"
        exit 0
      }
    } catch {}
  }

  # 拉起后台守护进程（自动拉取匹配补丁 + 退出时静默替换）
  if (-not $NoSpawn) {
    $workerScript = Join-Path $PSScriptRoot 'auto-worker.ps1'
    $argList = @(
      '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
      '-File', $workerScript,
      '-Mode', 'WatchOnExit',
      '-AsarPath', $AsarPath,
      '-RepoDir', $RepoDir,
      '-DataDir', $DataDir
    )
    $proc = Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -WindowStyle Hidden -PassThru
    $state['workerPid'] = $proc.Id
    $state['workerStatus'] = 'syncing'
    $state['updatedAt'] = (Get-Date).ToString('o')
    Write-ZhState $DataDir $state
    Write-ZhLog $DataDir "SessionStart 检测到 v$clientVer 汉化失效，已拉起后台自动更新进程 PID=$($proc.Id)"
  }

  Emit-UserNotice "**[汉化自动更新]** 检测到 Antigravity 已升级至 ``v$clientVer``（汉化失效），已在后台自动拉取对应补丁；**就绪后关闭客户端将自动静默安装**，也可回复「立即应用汉化」立刻重启生效。"
  exit 0
} catch {
  # 任何异常绝不阻断正常对话
  Emit-HookJson @{}
  exit 0
}
