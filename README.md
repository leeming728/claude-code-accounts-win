# claude-code-accounts-win

[![release](https://img.shields.io/github/v/release/leeming728/claude-code-accounts-win?color=blue)](https://github.com/leeming728/claude-code-accounts-win/releases)
[![PowerShell](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE?logo=powershell&logoColor=white)](#)
[![license](https://img.shields.io/github/license/leeming728/claude-code-accounts-win?color=green)](LICENSE)
[![platform](https://img.shields.io/badge/platform-Windows-0078D6?logo=windows&logoColor=white)](#)

**一个在 Windows 上让 Claude Code 用多个账号（CLAUDE_CONFIG_DIR 隔离）、撞限额时自动切换到下一个的纯 PowerShell 脚本 —— 零依赖，装了 Claude Code 就能用。**

一句话：`add work` → 登录 → `auto` → 撞限额自己换号。不装 Python、不装 Node、不装 Electron，系统自带 PowerShell 5.1 直接跑。

## 为什么是"空地方"

按 GitHub 当前"点赞最多但没人做"的需求扫了一遍（2026-12-18，GitHub Search API）：

| Issue | 👍 | 状态 |
|---|---|---|
| [desktop/desktop#1525](https://github.com/desktop/desktop/issues/1525) GitHub Desktop for Linux | 3151 | open，2017 提 |
| [anthropics/claude-code#18435](https://github.com/anthropics/claude-code/issues/18435) 多 Claude 账号切换（Desktop） | 1226 | **open，2026-12-17 还在更新** |
| [warpdotdev/warp#4339](https://github.com/warpdotdev/warp/issues/4339) Warp 接本地模型 | 1238 | open |
| [openai/codex#9203](https://github.com/openai/codex/issues/9203) `/undo` 回来 | 512 | open |
| [astral-sh/uv#5903](https://github.com/astral-sh/uv/issues/5903) `uv run` 当任务运行器 | 724 | open |

"多账号切换"这一条需求是真的（官方 repo 上 1200+ 赞），但社区已经填了一半：

- `realiti4/claude-swap` ⭐5416 — 只管 Claude Code（CLI），自动限额轮换。
- `kaitranntt/ccs` ⭐2918 — CLI 切换多平台账号。
- `SnlperStripes/claude-account-switcher` ⭐102 — 托盘里切 Claude **Desktop** 账号。
- `aaditya-v-more/claude-graft` ⭐141 — Claude Desktop 多开。
- `Zoltak-Dev/ai-multi-instance` ⭐70 — Windows 跑多实例 Claude/Codex。
- `southglory/cc-switch` ⭐4 / `ya-luotao/dotclaude` ⭐2 — 用 `CLAUDE_CONFIG_DIR` 做多个 Claude Code 账号（都是 ⭐0~4 的小项目）。

**还空着的**：一个 Windows 原生、只用系统自带 PowerShell、**装了 Claude Code 就能用**的
"多账号 + 限额自动轮换"脚本。上面那些要么只做 Desktop，要么依赖 Node/Python/Electron 或
第三方工具链，要么是 macOS 优先。`claude-code-accounts-win` 用 Claude Code 官方的
`CLAUDE_CONFIG_DIR` 环境变量做隔离——每个账号一个配置目录，互不干扰；`auto` 在 claude
退出且输出命中限额关键词时切下一个账号。

## 安装

不用 clone，直接下单个脚本（v0.1.1 release 附件）：

```powershell
# 下载到当前目录
Invoke-WebRequest -Uri 'https://github.com/leeming728/claude-code-accounts-win/releases/download/v0.1.1/claude-code-accounts-win.ps1' -OutFile .\claude-code-accounts-win.ps1

# 或 clone 整个仓库（带测试和文档）
git clone https://github.com/leeming728/claude-code-accounts-win.git
```

> 首次运行 PowerShell 可能拦执行策略：`powershell -ExecutionPolicy Bypass -File .\claude-code-accounts-win.ps1 ...`，或 `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` 一次。

## 用法

```powershell
# 添加账号（会启动 claude 让你登录这个账号）
.\claude-code-accounts-win.ps1 add work

# 日常：用当前账号启动（可透传参数）
.\claude-code-accounts-win.ps1 run
.\claude-code-accounts-win.ps1 run --print "hello"

# 切当前账号 / 切下一个账号
.\claude-code-accounts-win.ps1 use personal
.\claude-code-accounts-win.ps1 next

# 遇限额自动切下一个账号
.\claude-code-accounts-win.ps1 auto

# 列账号 / 查状态 / 备注 / 环境自检
.\claude-code-accounts-win.ps1 list
.\claude-code-accounts-win.ps1 status
.\claude-code-accounts-win.ps1 notes work 公司号
.\claude-code-accounts-win.ps1 doctor

# 导出/导入账号清单（换机器时用，不带登录态）
.\claude-code-accounts-win.ps1 export profiles-backup.json
.\claude-code-accounts-win.ps1 import profiles-backup.json

# 移除账号（-Purge 同时删目录）
.\claude-code-accounts-win.ps1 remove old -Purge
```

### 参数

| 参数 | 说明 |
|---|---|
| `-ClaudeCmd <path>` | claude 可执行文件，默认从 PATH 找 `claude`，再试 `%APPDATA%\npm\claude.cmd` |
| `-Root <dir>` | 账号根目录，默认 `%APPDATA%\claude-code-accounts-win` |
| `-NoLaunch` | `add` 时只登记不启动 claude（自动化/测试用） |
| `-NoRetry` | `auto` 不轮换，失败即停 |
| `-RetryOn <regex>` | 自定义"限额"判定正则 |
| `-Purge` | `remove` 时连目录一起删 |
| `-JSON` | `list` / `status` / `export` 输出 JSON |

环境变量 `CLAUDE_CODE_ACCOUNTS_WIN_ROOT` 覆盖根目录（兼容旧名 `CLAUDE_ANYWHERE_ROOT`）。

## 数据放哪

```
%APPDATA%\claude-code-accounts-win\
├── profiles.json          # 账号清单 + current
└── profiles\
    ├── work\              # ← CLAUDE_CONFIG_DIR 指向这里（即该账号的 Claude Code 配置）
    ├── personal\
    └── team\
```

`profiles.json` 结构：

```json
{
  "current": "work",
  "profiles": [
    { "name": "work", "createdAt": "2026-12-18T11:03:49", "lastRun": "2026-12-18T11:03:49", "notes": "" }
  ]
}
```

## 怎么判断"限额"

`auto` 跑一次账号 → 看退出码。非 0 时把 stdout+stderr 合起来匹配正则
（默认 `rate.?limit|usage.?limit|quota|429|too many requests|out of usage|monthly limit|weekly limit|hit your limit|limit reached|you've hit`）。
命中就把 `profiles.json` 的 `current` 改成下一个账号，再跑；不命中就不切换（避免把真 bug 当限额乱切）。

## 验证

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\test-claude-code-accounts-win.ps1
```

用假 claude（`fake-claude.cmd`）+ 临时根目录跑 **29 项断言**：增删改查、目录隔离、参数透传、
next、notes、export/import、**限额轮换、非限额不切换**、JSON 输出、help。当前结果：**ALL PASS**。

## 命令一览

| 命令 | 做什么 |
|---|---|
| `add <名字>` | 登记账号并用它启动 claude（首次登录） |
| `run [claude参数...]` | 用当前账号启动 claude，参数原样透传 |
| `use <名字>` | 切当前账号 |
| `next` | 切到下一个账号 |
| `auto [claude参数...]` | 撞限额自动切下一个账号再跑 |
| `list` / `status` | 列账号 / 当前状态（可 `-JSON`） |
| `notes <名字> <文本>` | 给账号加备注 |
| `remove <名字> [-Purge]` | 移除账号 / 连目录删 |
| `doctor` | 环境自检 |
| `export [file]` / `import <file>` | 导出 / 导入账号清单（账号名+备注，不含登录态） |
| `help` | 用法 |

## 已知限制（剩下 10% 为什么不做）

- **不查"当前账号还剩多少额度"**：Claude Code CLI 没有稳定的本地 usage 接口（桌面端才有），
  所以只能"撞了限额再切"，不能"提前切"。要提前切得解析 `/status` 输出或 ~/.claude 里的
  usage 记录，这部分等真需求再加。
- **不并发**：单进程顺序轮换；不像 claude-swap 那样同时起多个会话。
- **只做 Claude Code（CLI）**：不碰 Claude Desktop（Electron 认证文件）。Desktop 多开已有
  `claude-graft` 等现成方案。
- **`export/import` 只搬账号名与备注，不搬登录态**：登录态在各账号目录里，复制目录请自己用
  `robocopy "%APPDATA%\claude-code-accounts-win\profiles" ...`。

## 测试/真实使用注意

- 第一次 `add` 会真的启动 claude，用浏览器登录那个账号；登录态存在该账号的
  `profiles\<name>\` 里。
- 如果 shell 里已经有 `CLAUDE_CONFIG_DIR`，脚本会覆盖它（`doctor` 会警告）。
- 写 PowerShell 5.1 脚本时注意：**中文必须存成 UTF-8 带 BOM**，否则 5.1 按 ANSI 读会吞字符。
