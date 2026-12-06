# 公共工具函数：ASAR 版本解析、汉化指纹检测、SHA-256 校验、状态与日志管理
Set-StrictMode -Version Latest

$script:ZhMarker = 'Antigravity 2.0 Chinese Localization Engine'
$script:DefaultAsarPath = Join-Path $env:LOCALAPPDATA 'Programs\antigravity\resources\app.asar'
$script:DefaultExePath = Join-Path $env:LOCALAPPDATA 'Programs\antigravity\Antigravity.exe'
$script:DefaultRepoDir = Join-Path $env:USERPROFILE '.gemini\antigravity\scratch\Antigravity-Chinese-Localization'
$script:DefaultRepoUrl = 'https://github.com/liominsb/Antigravity-Chinese-Localization.git'

function Get-ZhDataDir([string]$OverrideDir) {
  $dir = if (-not [string]::IsNullOrWhiteSpace($OverrideDir)) {
    $OverrideDir
  } elseif (-not [string]::IsNullOrWhiteSpace($env:PLUGIN_DATA)) {
    $env:PLUGIN_DATA
  } else {
    Join-Path (Split-Path -Parent $PSScriptRoot) 'data'
  }
  if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
  }
  return $dir
}

function Write-ZhLog([string]$DataDir, [string]$Message) {
  try {
    $logFile = Join-Path $DataDir 'auto-updater.log'
    $ts = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    Add-Content -LiteralPath $logFile -Value "[$ts] $Message" -Encoding UTF8
    # 控制日志文件体积（保留最近 200 行）
    $item = Get-Item -LiteralPath $logFile -ErrorAction SilentlyContinue
    if ($item -and $item.Length -gt 65536) {
      $tail = Get-Content -LiteralPath $logFile -Tail 200 -Encoding UTF8
      Set-Content -LiteralPath $logFile -Value $tail -Encoding UTF8
    }
  } catch {}
}

function Read-ZhState([string]$DataDir) {
  $statePath = Join-Path $DataDir 'state.json'
  if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) {
    return @{}
  }
  try {
    $raw = [System.IO.File]::ReadAllText($statePath, [System.Text.Encoding]::UTF8)
    $obj = $raw | ConvertFrom-Json
    $map = @{}
    if ($null -ne $obj) {
      foreach ($p in $obj.PSObject.Properties) {
        $map[$p.Name] = $p.Value
      }
    }
    return $map
  } catch {
    return @{}
  }
}

function Write-ZhState([string]$DataDir, [hashtable]$State) {
  $statePath = Join-Path $DataDir 'state.json'
  $tmpPath = "$statePath.tmp.$PID.$([Guid]::NewGuid().ToString('N').Substring(0,6))"
  try {
    $json = $State | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText($tmpPath, $json, (New-Object System.Text.UTF8Encoding($false)))
    if (Test-Path -LiteralPath $statePath -PathType Leaf) {
      [System.IO.File]::Copy($tmpPath, $statePath, $true)
      [System.IO.File]::Delete($tmpPath)
    } else {
      [System.IO.File]::Move($tmpPath, $statePath)
    }
  } catch {
    if (Test-Path -LiteralPath $tmpPath) {
      try { [System.IO.File]::Delete($tmpPath) } catch {}
    }
  }
}

function Normalize-AsarVersion([string]$Ver) {
  if ([string]::IsNullOrWhiteSpace($Ver)) { return '' }
  $v = $Ver.Trim()
  if ($v.Length -gt 128 -or $v -match '[\x00-\x1f\x7f]') { return '' }
  return ($v -replace '^[vV]', '')
}

function Read-ExactBytes([System.IO.FileStream]$Stream, [int]$Count, [int64]$Offset) {
  if ($Offset -lt 0 -or $Count -lt 0 -or ($Offset + $Count) -gt $Stream.Length) {
    throw 'Truncated ASAR range'
  }
  [void]$Stream.Seek($Offset, [System.IO.SeekOrigin]::Begin)
  $buf = New-Object byte[] $Count
  $readTotal = 0
  while ($readTotal -lt $Count) {
    $n = $Stream.Read($buf, $readTotal, $Count - $readTotal)
    if ($n -le 0) { throw 'Truncated ASAR data' }
    $readTotal += $n
  }
  return $buf
}

# 解析 ASAR 内嵌 package.json 的版本号（只读，允许共享读写锁）
function Get-AsarVersion([string]$AsarPath) {
  if ([string]::IsNullOrWhiteSpace($AsarPath) -or -not (Test-Path -LiteralPath $AsarPath -PathType Leaf)) {
    return $null
  }
  $utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)
  $fs = $null
  try {
    $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
    $fs = New-Object System.IO.FileStream($AsarPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
    $archiveSize = $fs.Length
    if ($archiveSize -lt 16) { return $null }

    $prefix = Read-ExactBytes -Stream $fs -Count 8 -Offset 0
    $sizePickle = [System.BitConverter]::ToUInt32($prefix, 0)
    $headerSize = [System.BitConverter]::ToUInt32($prefix, 4)
    if ($sizePickle -ne 4 -or $headerSize -lt 8 -or $headerSize -gt (4 * 1024 * 1024) -or ($headerSize % 4) -ne 0 -or $headerSize -gt ($archiveSize - 8)) {
      return $null
    }

    $header = Read-ExactBytes -Stream $fs -Count ([int]$headerSize) -Offset 8
    $payloadSize = [System.BitConverter]::ToUInt32($header, 0)
    $jsonSize = [System.BitConverter]::ToInt32($header, 4)
    $alignedSize = 8 + [int]([Math]::Ceiling($jsonSize / 4.0) * 4)
    if ($payloadSize -ne ($headerSize - 4) -or $jsonSize -le 0 -or $jsonSize -gt ($headerSize - 8) -or $alignedSize -ne $headerSize) {
      return $null
    }

    $tree = ($utf8Strict.GetString($header, 8, $jsonSize)) | ConvertFrom-Json
    if ($null -eq $tree -or $null -eq $tree.files) { return $null }
    $pkgProp = $tree.files.PSObject.Properties['package.json']
    if ($null -eq $pkgProp -or $null -eq $pkgProp.Value) { return $null }
    $entry = $pkgProp.Value
    if ($null -eq $entry.size) { return $null }
    $pkgSize = [int64]$entry.size
    if ($pkgSize -lt 1 -or $pkgSize -gt (1024 * 1024)) { return $null }

    $offset = [int64]$entry.offset
    $pos = [int64]8 + [int64]$headerSize + $offset
    if ($offset -lt 0 -or $pkgSize -gt ($archiveSize - $pos)) { return $null }
    $pkgBytes = Read-ExactBytes -Stream $fs -Count ([int]$pkgSize) -Offset $pos
    $meta = ($utf8Strict.GetString($pkgBytes)) | ConvertFrom-Json
    if ($null -eq $meta -or ($meta.version -isnot [string])) { return $null }
    return (Normalize-AsarVersion $meta.version)
  } catch {
    return $null
  } finally {
    if ($null -ne $fs) { $fs.Dispose() }
  }
}

# 流式扫描 ASAR 是否包含汉化引擎特征指纹
function Test-AsarLocalized([string]$AsarPath) {
  if ([string]::IsNullOrWhiteSpace($AsarPath) -or -not (Test-Path -LiteralPath $AsarPath -PathType Leaf)) {
    return $false
  }
  $latin1 = [System.Text.Encoding]::GetEncoding(28591)
  $fs = $null
  try {
    $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
    $fs = New-Object System.IO.FileStream($AsarPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
    $chunkSize = 4 * 1024 * 1024
    $overlap = 128
    $buf = New-Object byte[] ($chunkSize + $overlap)
    $carry = 0
    while ($true) {
      $read = $fs.Read($buf, $carry, $chunkSize)
      if ($read -le 0) { break }
      $total = $carry + $read
      $text = $latin1.GetString($buf, 0, $total)
      if ($text.IndexOf($script:ZhMarker, [System.StringComparison]::Ordinal) -ge 0) {
        return $true
      }
      if ($total -gt $overlap) {
        [System.Array]::Copy($buf, $total - $overlap, $buf, 0, $overlap)
        $carry = $overlap
      } else {
        $carry = $total
      }
    }
    return $false
  } catch {
    return $false
  } finally {
    if ($null -ne $fs) { $fs.Dispose() }
  }
}

function Get-FileSha256([string]$FilePath) {
  $sha = [System.Security.Cryptography.SHA256]::Create()
  $share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
  $fs = New-Object System.IO.FileStream($FilePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share)
  try {
    $hash = $sha.ComputeHash($fs)
    return ([System.BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
  } finally {
    $fs.Dispose()
    $sha.Dispose()
  }
}

# 安全替换目标文件并校验纯净原版备份
function Invoke-SafeAsarInstall([string]$AsarPath, [string]$ReadyPath, [string]$DataDir) {
  if (-not (Test-Path -LiteralPath $AsarPath -PathType Leaf)) {
    throw "未找到客户端文件: $AsarPath"
  }
  if (-not (Test-Path -LiteralPath $ReadyPath -PathType Leaf)) {
    throw "未找到补丁文件: $ReadyPath"
  }
  if (Test-AsarLocalized $AsarPath) {
    return @{ status = 'already_localized'; version = (Get-AsarVersion $AsarPath) }
  }

  $appVer = Get-AsarVersion $AsarPath
  $readyVer = Get-AsarVersion $ReadyPath
  if ([string]::IsNullOrEmpty($appVer) -or [string]::IsNullOrEmpty($readyVer)) {
    throw "无法解析 ASAR 版本（客户端=$appVer, 补丁=$readyVer）"
  }
  if ($appVer -ne $readyVer) {
    throw "版本不匹配拦截（客户端=v$appVer, 补丁=v$readyVer）"
  }
  if (-not (Test-AsarLocalized $ReadyPath)) {
    throw "补丁文件缺少汉化引擎指纹，已拒绝写入"
  }

  $targetDir = Split-Path -Parent $AsarPath
  $bakPath = Join-Path $targetDir 'app.asar.bak'
  $token = "$PID.$([Guid]::NewGuid().ToString('N').Substring(0,8))"
  $bakTmp = Join-Path $targetDir "app.asar.temp.bak.$token"
  $stageTmp = Join-Path $targetDir "app.asar.temp.stage.$token"

  try {
    # 维护纯净原版备份（绝不覆盖进已汉化文件）
    $bakExists = Test-Path -LiteralPath $bakPath -PathType Leaf
    $bakLocalized = $bakExists -and (Test-AsarLocalized $bakPath)
    $bakVer = if ($bakExists) { Get-AsarVersion $bakPath } else { $null }
    $needBak = (-not $bakExists) -or $bakLocalized -or ($bakVer -ne $appVer)

    if ($needBak) {
      [System.IO.File]::Copy($AsarPath, $bakTmp, $true)
      if ((Get-FileSha256 $AsarPath) -ne (Get-FileSha256 $bakTmp)) {
        throw '原版备份 SHA-256 校验失败'
      }
      if ($bakExists) {
        [System.IO.File]::Copy($bakTmp, $bakPath, $true)
        [System.IO.File]::Delete($bakTmp)
      } else {
        [System.IO.File]::Move($bakTmp, $bakPath)
      }
      Write-ZhLog $DataDir "已生成纯净原版备份: $bakPath (v$appVer)"
    }

    # 通过临时文件原子替换 app.asar
    [System.IO.File]::Copy($ReadyPath, $stageTmp, $true)
    if ((Get-FileSha256 $ReadyPath) -ne (Get-FileSha256 $stageTmp)) {
      throw '补丁暂存文件 SHA-256 校验失败'
    }
    try {
      [System.IO.File]::Replace($stageTmp, $AsarPath, $null, $true)
    } catch {
      [System.IO.File]::Copy($stageTmp, $AsarPath, $true)
      [System.IO.File]::Delete($stageTmp)
    }
    Write-ZhLog $DataDir "汉化补丁写入成功: v$appVer"
    return @{ status = 'applied'; version = $appVer; backup = $bakPath }
  } finally {
    if (Test-Path -LiteralPath $bakTmp) { try { [System.IO.File]::Delete($bakTmp) } catch {} }
    if (Test-Path -LiteralPath $stageTmp) { try { [System.IO.File]::Delete($stageTmp) } catch {} }
  }
}

# 通过 WMI Win32_Process.Create 彻底脱离父进程树与 Job Object（零黑框、父命令结束不被回收）
function Start-DetachedPowerShell([string]$CommandLine) {
  try {
    $startup = New-CimInstance -ClassName Win32_ProcessStartup -Property @{ ShowWindow = [uint16]0 } -ClientOnly -ErrorAction Stop
    $res = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{
      CommandLine = $CommandLine
      ProcessStartupInformation = $startup
    } -ErrorAction Stop
    if ($res.ReturnValue -eq 0 -and $res.ProcessId -gt 0) {
      return [int]$res.ProcessId
    }
  } catch {}

  try {
    $res2 = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $CommandLine } -ErrorAction Stop
    if ($res2.ReturnValue -eq 0 -and $res2.ProcessId -gt 0) {
      return [int]$res2.ProcessId
    }
  } catch {}

  # 最终回退：Start-Process
  $proc = Start-Process -FilePath 'cmd.exe' -ArgumentList @('/c', $CommandLine) -WindowStyle Hidden -PassThru
  return [int]$proc.Id
}

# 检查记录的后台 worker PID 是否仍属于本插件脚本
function Test-ZhWorkerAlive([object]$WorkerPid) {
  if ($null -eq $WorkerPid) { return $false }
  $pidInt = 0
  if (-not [int]::TryParse("$WorkerPid", [ref]$pidInt) -or $pidInt -le 0) { return $false }
  try {
    $proc = Get-Process -Id $pidInt -ErrorAction Stop
    if ($proc.ProcessName -notmatch 'powershell|pwsh') { return $false }
    $cim = Get-CimInstance Win32_Process -Filter "ProcessId = $pidInt" -ErrorAction SilentlyContinue
    if ($cim -and $cim.CommandLine -and ($cim.CommandLine -like '*auto-worker.ps1*')) {
      return $true
    }
    return $false
  } catch {
    return $false
  }
}
