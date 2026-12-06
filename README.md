# 反重力（Antigravity）汉化自动更新插件 · ZH Auto Updater

![Platform](https://img.shields.io/badge/Platform-Windows-0078D6?style=flat-square)
![Antigravity](https://img.shields.io/badge/Antigravity-Native%20Plugin-4285F4?style=flat-square)
![Zero Node.js](https://img.shields.io/badge/Node.js-Not%20Required-2EA44F?style=flat-square)
![License](https://img.shields.io/badge/License-MIT-yellow?style=flat-square)

一个**原生嵌入 Google Antigravity 插件体系**的中文汉化自动更新插件。  
解决「Antigravity 每次官方自动升级都会覆盖 `resources/app.asar`、必须手动重新跑汉化脚本」的痛点——**一次安装，长期静默自动跟进汉化**。

> **为什么做成 Antigravity 原生插件而不是直接写进 `app.asar`？**  
> Electron 官方更新会整包替换 `resources/app.asar`，写在 `app.asar` 内的任何代码都会在更新瞬间被抹除；而 `~/.gemini/config/plugins/` 下的原生插件**不受客户端升级影响**，且可在 Antigravity 的 **Customizations** 面板里随时一键开关。

---

## 核心特性

- **常态零开销（毫秒级放行）**：通过 `SessionStart` 生命周期钩子，常态仅比对 `app.asar` 文件大小与修改时间戳缓存（实测热路径 `< 200 ms`），**零网络请求、零大文件扫描、零模型 Token 消耗**。
- **自动版本精准匹配**：检测到官方升级导致汉化失效时，后台自动查询 [Antigravity-Chinese-Localization](https://github.com/liominsb/Antigravity-Chinese-Localization) 远端标签，自动匹配当前客户端版本的最高修订版（如 `v2.37.0.1` > `v2.37.0`），并在拉取后执行内置二进制 ASAR 版本解析与汉化引擎指纹校验。
- **关闭即静默生效（不打断工作）**：补丁校验就绪后，后台低开销监听进程退出；当你正常关闭 Antigravity 时自动完成纯净原版备份（`app.asar.bak` + SHA-256 校验）与原子替换，下次打开直接是最新中文界面。
- **零 Token 内联提醒 & 一句话立刻重启**：使用 Antigravity 原生 `metadata.user_markdown` 在对话顶部展示状态卡片（模型不可见、不占上下文）；不想等关闭软件时，在任意对话里说一句 **「立即应用汉化」** 即可自动重启生效。
- **严格防白屏安全门禁**：内置跨版本拦截机制，拒绝用旧版本补丁覆盖新客户端；社区尚未适配刚发布的新版时自动进入冷却等待，后续新对话自动重试。
- **零 Node.js 依赖**：纯 Windows PowerShell 原生实现（仅需系统已安装 `git` 用于拉取补丁）。

---

## 工作原理

```mermaid
flowchart LR
    A["开启新对话 (SessionStart Hook)"] --> B{"app.asar 大小/时间未变\n且上次已汉化?"}
    B -- "是 (< 200ms)" --> C["静默放行 {} (0 网络 / 0 Token)"]
    B -- "否 (疑似官方升级)" --> D{"扫描汉化引擎指纹"}
    D -- "已汉化" --> E["刷新缓存并放行"]
    D -- "汉化失效" --> F["后台异步拉起 auto-worker.ps1\n+ 零 Token 顶部提醒用户"]
    F --> G["匹配并拉取同版本最新 Tag\n(校验 ASAR 版本 + 汉化指纹)"]
    G -- "社区暂未适配" --> H["记录等待状态，15 分钟后新对话重试"]
    G -- "校验通过" --> I["等待用户正常关闭 Antigravity\n(或响应“立即应用汉化”重启)"]
    I --> J["SHA-256 备份纯净原版 app.asar.bak\n原子替换 app.asar"]
```

---

## 快速安装（Windows）

### 方式一：直接 `git clone` 到 Antigravity 插件目录（推荐）

本仓库本身就是标准的 Antigravity 插件结构，直接克隆到全局插件目录即可自动生效，无需重启：

```powershell
git clone https://github.com/Shiro-Shi-Hao/antigravity-zh-auto-updater.git "$env:USERPROFILE\.gemini\config\plugins\zh-auto-updater"
```

### 方式二：下载 ZIP 后一键安装

1. 点击页面右上角 **Code → Download ZIP** 并解压到本地文件夹；
2. 双击运行 **`双击安装插件.bat`**（或在 PowerShell 中运行 `.\install.ps1`）；
3. 安装脚本会自动将插件复制到 `%USERPROFILE%\.gemini\config\plugins\zh-auto-updater\`，下一轮新对话立即自动生效。

### 卸载方式

- **临时关闭**：在 Antigravity 客户端左侧 **Customizations（自定义）** 中找到 **`汉化自动更新插件 (ZH Auto Updater)`** 关闭即可。
- **彻底卸载**：运行仓库内的 `.\uninstall.ps1` 或直接删除 `%USERPROFILE%\.gemini\config\plugins\zh-auto-updater\` 目录。

---

## 使用说明

安装完成后**无需任何额外配置**，日常使用支持以下两种模式：

### 1. 全自动静默模式（默认，无需输入任何指令）
1. 当 Antigravity 官方自动升级后，界面会暂时变回英文；
2. 你只需像平时一样**新建一条任意对话**（正常聊任何工作内容，**不必专门输入汉化指令**）；
3. `SessionStart` 钩子会自动检测到版本升级与汉化失效，在对话顶部弹出不消耗 Token 的状态提示，同时在后台自动拉取匹配当前客户端版本的最新汉化补丁；
4. 补丁校验就绪后，等你**正常关闭 Antigravity 客户端**时，后台进程会在退出瞬间自动备份原版并写入汉化补丁——**下次打开软件直接就是最新中文界面**。

### 2. 一句话立即生效模式（不想等关闭软件）
如果你升级后不想等下次关闭软件，或者升级后一直停留在**旧对话**里没开新对话，直接在任意对话框中输入：

```text
立即应用汉化
```

插件会自动拉取/校验匹配补丁，并在 **2 秒后自动关闭客户端、备份原版、替换补丁并重启 Antigravity**（全程约 4 秒）。

### 3. 常见说明
- **官方刚发新版、社区还没适配怎么办？**：插件内置严格的跨版本防白屏拦截，绝不会用旧补丁覆盖新客户端；遇到社区暂未发布匹配版本时会自动进入冷却，后续新对话会自动重试，社区发版后即自动完成更新。
- **运行环境要求**：Windows 10/11，系统已安装 `git`（用于拉取补丁），**无需安装 Node.js**。

---

## 对话内常用指令

安装后插件自带按需技能 `zh-auto-updater`，在任意对话中直接用自然语言即可管理：

| 你说的话 | 插件执行的操作 |
| :--- | :--- |
| `检查当前汉化状态` | 只读检查客户端版本号、汉化指纹、本地补丁版本与后台守护状态 |
| `更新汉化补丁` / `同步汉化` | 立即检查并拉取匹配当前客户端版本的最新社区补丁（不重启） |
| `立即应用汉化` | 校验补丁无误后，延迟 2 秒自动关闭客户端、备份原版、替换并重启 |
| `查看汉化自动更新日志` | 输出近期自动检测、拉取与安装日志 |
| `还原官方英文版` | 校验原版备份完整性并提示还原步骤 |

---

## 项目结构

```text
antigravity-zh-auto-updater/
├── plugin.json                      # Antigravity 原生插件清单
├── hooks.json                       # SessionStart 生命周期钩子声明
├── install.ps1 / 双击安装插件.bat     # Windows 一键安装入口
├── uninstall.ps1                    # Windows 一键卸载脚本
├── scripts/
│   ├── asar-common.ps1              # 二进制 ASAR 版本解析、指纹扫描、SHA-256 原子替换
│   ├── session-hook.ps1             # SessionStart 毫秒级缓存检查与零 Token 内联提醒
│   └── auto-worker.ps1              # 远端 Tag 匹配拉取、退出静默守护与立即应用引擎
└── skills/
    └── zh-auto-updater/
        └── SKILL.md                 # 按需控制技能（平时零上下文开销）
```

---

## 致谢与免责声明

- 汉化补丁本体与离线预制包由开源社区项目 [liominsb/Antigravity-Chinese-Localization](https://github.com/liominsb/Antigravity-Chinese-Localization)（`antigravity-cn-community`）维护提供，本项目仅作为 Antigravity 原生插件层面的自动检测与安全同步更新封装。
- 本项目与 Google 官方无任何隶属关系，仅供个人学习与效率提升使用，请遵守软件相关使用条款。
