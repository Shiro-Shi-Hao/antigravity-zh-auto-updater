---
name: zh-auto-updater
description: 管理 Antigravity 汉化自动更新守护插件：检查当前汉化与自动更新状态、立即拉取匹配当前客户端版本的中文补丁、立刻重启应用汉化、查看守护日志或还原官方英文原版。当用户询问汉化状态、要求“立即应用汉化”“更新汉化”“查看汉化自动更新日志”或“还原英文版”时使用。
---

# Antigravity 汉化自动更新守护操作指南

本插件脚本位于 `$env:USERPROFILE\.gemini\config\plugins\zh-auto-updater\scripts\auto-worker.ps1`。

## 常用操作命令

### 1. 查询当前状态与最近日志（只读）
```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.gemini\config\plugins\zh-auto-updater\scripts\auto-worker.ps1" -Mode Status
```

### 2. 仅拉取并校验匹配版本的最新补丁（不重启）
```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.gemini\config\plugins\zh-auto-updater\scripts\auto-worker.ps1" -Mode SyncOnly
```

### 3. 立即应用汉化并自动重启客户端
仅在用户**明确要求立即重启应用**时执行（将延迟 2 秒后关闭 Antigravity、备份原版、原子替换 `app.asar` 并自动重启）：
```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.gemini\config\plugins\zh-auto-updater\scripts\auto-worker.ps1" -Mode ApplyNow
```

### 4. 还原官方英文版（需先退出 Antigravity）
```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\.gemini\config\plugins\zh-auto-updater\scripts\auto-worker.ps1" -Mode Restore
```

## 工作原理说明
- 官方更新会覆盖整个 `resources\app.asar`，但**不会**覆盖 `~/.gemini/config/plugins/` 下的原生插件。
- 本插件通过根目录 `hooks.json` 的 `SessionStart` 钩子自动检测 `app.asar` 是否被覆盖：
  - 平时已汉化：对比文件大小与修改时间缓存，毫秒级直接放行（0 网络、0 Token）。
  - 官方升级失效时：自动拉起后台隐藏进程拉取匹配当前客户端版本的最新社区补丁，并在用户下次正常关闭 Antigravity 时自动备份原版并静默写入，无需手动操作。
