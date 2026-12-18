#requires -Version 5.1
<#
.SYNOPSIS
    claude-code-accounts-win 的冒烟测试。用假 claude（fake-claude.cmd）+ 临时根目录跑一遍全流程。

.DESCRIPTION
    不依赖真实 claude 安装。跑：
        powershell -NoProfile -ExecutionPolicy Bypass -File .\test-claude-code-accounts-win.ps1
    退出码 0 = 全过，1 = 失败。
#>
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}
try { [Console]::InputEncoding = [Text.Encoding]::UTF8 } catch {}

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$script = Join-Path $here 'claude-code-accounts-win.ps1'
$root = Join-Path $env:TEMP 'claude-code-accounts-win-test'
if (Test-Path $root) { Remove-Item -Recurse -Force $root }
$env:CLAUDE_ANYWHERE_ROOT = $root

$fake = Join-Path $env:TEMP 'fake-claude-for-cca-test.cmd'
$fakeBody = @(
    '@echo off'
    'echo CLAUDE_CONFIG_DIR=%CLAUDE_CONFIG_DIR%'
    'echo args=%*'
    'if not "%FAKE_MSG%"=="" echo %FAKE_MSG%'
    'if "%FAKE_EXIT%"=="" (exit /b 0) else (exit /b %FAKE_EXIT%)'
) -join "`r`n"
[IO.File]::WriteAllText($fake, $fakeBody, [Text.Encoding]::ASCII)

$fail = 0
function Check([string]$label, [bool]$ok, [string]$detail = '') {
    if ($ok) { Write-Host "[PASS] $label" -ForegroundColor Green }
    else { Write-Host "[FAIL] $label $detail" -ForegroundColor Red; $script:fail++ }
}

function Run([string[]]$a) {
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $script @a 2>&1
    return ($out -join "`n")
}

$env:FAKE_EXIT = '0'; $env:FAKE_MSG = ''

# 1) 空状态
$o = Run @('list')
Check '空状态 list 提示先 add' ($o -match '还没有账号') $o

# 2) doctor（无 claude）
$o = Run @('doctor')
Check 'doctor 能识别找不到 claude' ($o -match 'FAIL' -and $o -match 'claude') $o

# 3) add 三个账号（-NoLaunch 避免真的调 claude）
$o = Run @('add', 'work', '-NoLaunch', '-ClaudeCmd', $fake)
Check 'add work 成功' ($o -match "已添加账号 'work'") $o
$o = Run @('add', 'personal', '-NoLaunch', '-ClaudeCmd', $fake)
Check 'add personal 成功' ($o -match "已添加账号 'personal'") $o
$o = Run @('add', 'team', '-NoLaunch', '-ClaudeCmd', $fake)
Check 'add team 成功' ($o -match "已添加账号 'team'") $o

# 4) profiles.json 结构
$pj = Get-Content (Join-Path $root 'profiles.json') -Raw | ConvertFrom-Json
Check 'profiles.json 有 3 个账号' ($pj.profiles.Count -eq 3) "count=$($pj.profiles.Count)"
Check 'current 默认第一个账号 work' ($pj.current -eq 'work') "current=$($pj.current)"

# 5) 重复 add 应拒绝
$o = Run @('add', 'work', '-NoLaunch', '-ClaudeCmd', $fake)
Check '重复 add 被拒绝' ($o -match '已存在') $o

# 6) 每个账号目录存在
$okDirs = $true
foreach ($n in @('work', 'personal', 'team')) { if (-not (Test-Path (Join-Path $root "profiles\$n"))) { $okDirs = $false } }
Check '三个账号目录都已创建' $okDirs

# 7) run 透传 CLAUDE_CONFIG_DIR 与参数
$o = Run @('run', '--print', 'hello world', '-ClaudeCmd', $fake)
Check 'run 把 CLAUDE_CONFIG_DIR 指向 work 目录' ($o -match [regex]::Escape("CLAUDE_CONFIG_DIR=" + (Join-Path $root 'profiles\work'))) $o
Check 'run 透传 --print 和带空格参数' ($o -match 'args=--print "hello world"') $o

# 8) use 切账号
$o = Run @('use', 'personal')
Check 'use personal' ($o -match "当前账号已切到 'personal'") $o
$o = Run @('list')
Check 'list 标记当前账号 personal' ($o -match 'personal' -and $o -match '\*') $o

# 9) auto：FAKE_EXIT=1 + 限额文案 → 切到 team
$env:FAKE_EXIT = '1'; $env:FAKE_MSG = 'Error: rate limit reached'
$o = Run @('auto', '-ClaudeCmd', $fake)
Check 'auto 识别限额并切账号' ($o -match '命中限额关键词') $o
$pj = Get-Content (Join-Path $root 'profiles.json') -Raw | ConvertFrom-Json
Check 'auto 后当前账号换成了别的' ($pj.current -ne 'personal') "current=$($pj.current)"

# 10) auto：非限额失败 → 不切换
$env:FAKE_MSG = 'Error: something else'
$before = (Get-Content (Join-Path $root 'profiles.json') -Raw | ConvertFrom-Json).current
$o = Run @('auto', '-ClaudeCmd', $fake)
$after = (Get-Content (Join-Path $root 'profiles.json') -Raw | ConvertFrom-Json).current
Check 'auto 非限额失败不切换' ($before -eq $after -and $o -match '不是限额导致的退出') "$before -> $after | $o"

# 11) 成功退出 → 不再继续
$env:FAKE_EXIT = '0'; $env:FAKE_MSG = ''
$o = Run @('auto', '-ClaudeCmd', $fake)
Check 'auto 成功退出就停' ($o -notmatch '命中限额关键词') $o

# 12) remove
$o = Run @('remove', 'team')
Check 'remove team' ($o -match "已从清单移除 'team'") $o
$pj = Get-Content (Join-Path $root 'profiles.json') -Raw | ConvertFrom-Json
Check 'remove 后剩 2 个账号' ($pj.profiles.Count -eq 2) "count=$($pj.profiles.Count)"

# 13) remove -Purge 删目录
$o = Run @('remove', 'personal', '-Purge')
Check 'remove -Purge 删除目录' (-not (Test-Path (Join-Path $root 'profiles\personal'))) $o

# 14) JSON 输出
$o = Run @('list', '-JSON')
Check 'list -JSON 输出合法 JSON' ($o.TrimStart().StartsWith('[') -or $o.TrimStart().StartsWith('{')) $o

if ($fail -eq 0) { Write-Host "`nALL PASS" -ForegroundColor Green; exit 0 }
else { Write-Host "`n$fail 项失败" -ForegroundColor Red; exit 1 }
