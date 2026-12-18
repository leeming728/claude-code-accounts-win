# Changelog

## v0.1.1 — 2026-12-18

- 新增 `next`（切到下一个账号）、`notes <name> <text>`（账号备注）、`export [file]`、`import <file>`、`status -JSON`、`help`
- 修 PowerShell 5.1 的 `ConvertTo-Json` 单元素数组问题：`export` 用 `ConvertTo-Json -InputObject @($array)`，`import` 兼容 `[{...},{...}]` 与 `{...}`
- 环境变量改名 `CLAUDE_CODE_ACCOUNTS_WIN_ROOT`（保留旧名 `CLAUDE_ANYWHERE_ROOT` 兼容）
- 默认根目录改成 `%APPDATA%\claude-code-accounts-win`
- 限额正则加 `you've hit`
- 测试从 21 项扩到 **29 项断言**，覆盖 next / notes / export / import / status -JSON / help
- README 事实更新（总断言数、竞品星数、`CLAUDE_CONFIG_DIR` 类小项目）

## v0.1.0 — 2026-12-18

- 首个可用版本：`add` / `run` / `use` / `list` / `status` / `auto` / `remove` / `doctor`
- 用 `CLAUDE_CONFIG_DIR` 做账号隔离；`auto` 撞限额自动切下一个
- 21 项断言冒烟测试（假 claude）
