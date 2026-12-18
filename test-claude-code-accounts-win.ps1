#requires -Version 5.1
<#
.SYNOPSIS
    claude-code-accounts-win 的冒烟测试。用假 claude（fake-claude.cmd）+ 临时根目录跑一遍全流程。
#>
$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}
try { [Console]::InputEncoding = [Text.Encoding]::UTF8 } catch {}

$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$script = Join-Path $here 'claude-code-accounts-win.ps1'
$root = Join-Path $env:TEMP 'claude-code-accounts-win-test'
if (Test-Path $root) { Remove-Item -Recurse -Force $root }
$env:CLAUDE_CODE_ACCOUNTS_WIN_ROOT = $root
Remove-Item Env:CLAUDE_ANYWHERE_ROOT -ErrorAction SilentlyContinue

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
function Current {
    return (Get-Content (Join-Path $root 'profiles.json') -Raw | ConvertFrom-Json).current
}

$env:FAKE_EXIT = '0'; $env:FAKE_MSG = ''

# 1) 空状态
$o = Run @('list')
Check '空状态 list 提示先 add' ($o -match '还没有账号') $o

# 2) doctor（无 claude）
$o = Run @('doctor')
Check 'doctor 能识别找不到 claude' ($o -match 'FAIL' -and $o -match 'claude') $o

# 3) add
$o = Run @('add', 'work', '-NoLaunch', '-ClaudeCmd', $fake)
Check 'add work 成功' ($o -match "已添加账号 'work'") $o
$o = Run @('add', 'personal', '-NoLaunch', '-ClaudeCmd', $fake)
Check 'add personal 成功' ($o -match "已添加账号 'personal'") $o
$o = Run @('add', 'team', '-NoLaunch', '-ClaudeCmd', $fake)
Check 'add team 成功' ($o -match "已添加账号 'team'") $o

# 4) profiles.json
$pj = Get-Content (Join-Path $root 'profiles.json') -Raw | ConvertFrom-Json
Check 'profiles.json 有 3 个账号' ($pj.profiles.Count -eq 3) "count=$($pj.profiles.Count)"
Check 'current 默认第一个账号 work' ($pj.current -eq 'work') "current=$($pj.current)"

# 5) 重复 add 拒绝
$o = Run @('add', 'work', '-NoLaunch', '-ClaudeCmd', $fake)
Check '重复 add 被拒绝' ($o -match '已存在') $o

# 6) 目录
$okDirs = $true
foreach ($n in @('work', 'personal', 'team')) { if (-not (Test-Path (Join-Path $root "profiles\$n"))) { $okDirs = $false } }
Check '三个账号目录都已创建' $okDirs

# 7) run 隔离 + 透传
$o = Run @('run', '--print', 'hello world', '-ClaudeCmd', $fake)
Check 'run 把 CLAUDE_CONFIG_DIR 指向 work 目录' ($o -match [regex]::Escape("CLAUDE_CONFIG_DIR=" + (Join-Path $root 'profiles\work'))) $o
Check 'run 透传 --print 和带空格参数' ($o -match 'args=--print "hello world"') $o

# 8) use
$o = Run @('use', 'personal')
Check 'use personal' ($o -match "当前账号已切到 'personal'") $o
$o = Run @('list')
Check 'list 标记当前账号 personal' ($o -match 'personal' -and $o -match '\*') $o

# 9) next：personal -> team
$o = Run @('next')
Check 'next 切到下一个账号 team' ((Current) -eq 'team') "current=$(Current) | $o"

# 10) notes
$o = Run @('notes', 'team', 'team-account')
Check 'notes 写入备注' ($o -match '已更新') $o
$pj = Get-Content (Join-Path $root 'profiles.json') -Raw | ConvertFrom-Json
$t = $pj.profiles | Where-Object { $_.name -eq 'team' }
Check 'profiles.json 里 team.notes 已更新' ($t.notes -eq 'team-account') "notes=$($t.notes)"

# 11) auto：限额 -> 切号
$env:FAKE_EXIT = '1'; $env:FAKE_MSG = 'Error: rate limit reached'
$o = Run @('auto', '-ClaudeCmd', $fake)
Check 'auto 识别限额并切账号' ($o -match '命中限额关键词') $o
Check 'auto 后当前账号换了' ((Current) -ne 'team') "current=$(Current)"

# 12) auto：非限额失败 -> 不切
$env:FAKE_MSG = 'Error: something else'
$before = Current
$o = Run @('auto', '-ClaudeCmd', $fake)
$after = Current
Check 'auto 非限额失败不切换' ($before -eq $after -and $o -match '不是限额导致的退出') "$before -> $after"

# 13) auto 成功 -> 停
$env:FAKE_EXIT = '0'; $env:FAKE_MSG = ''
$o = Run @('auto', '-ClaudeCmd', $fake)
Check 'auto 成功退出就停' ($o -notmatch '命中限额关键词') $o

# 14) export -> 导入到新根目录
$ex = Join-Path $env:TEMP 'cca-export.json'
$o = Run @('export', $ex)
Check 'export 写出文件' (Test-Path $ex) $o
$oldRoot = $root
$root2 = Join-Path $env:TEMP 'claude-code-accounts-win-test2'
if (Test-Path $root2) { Remove-Item -Recurse -Force $root2 }
$env:CLAUDE_CODE_ACCOUNTS_WIN_ROOT = $root2
$o = Run @('import', $ex)
Check 'import 导入到新根目录' ($o -match '已导入 3 个新账号') $o
$pj2 = Get-Content (Join-Path $root2 'profiles.json') -Raw | ConvertFrom-Json
Check 'import 后账号数是 3' ($pj2.profiles.Count -eq 3) "count=$($pj2.profiles.Count)"
$env:CLAUDE_CODE_ACCOUNTS_WIN_ROOT = $oldRoot
Check 'import 不覆盖原根目录' ((Current) -ne $null)

# 15) remove
$o = Run @('remove', 'team')
Check 'remove team' ($o -match "已从清单移除 'team'") $o
$pj = Get-Content (Join-Path $root 'profiles.json') -Raw | ConvertFrom-Json
Check 'remove 后剩 2 个账号' ($pj.profiles.Count -eq 2) "count=$($pj.profiles.Count)"
$o = Run @('remove', 'personal', '-Purge')
Check 'remove -Purge 删除目录' (-not (Test-Path (Join-Path $root 'profiles\personal'))) $o

# 16) JSON
$o = Run @('list', '-JSON')
Check 'list -JSON 输出合法 JSON' ($o.TrimStart().StartsWith('[') -or $o.TrimStart().StartsWith('{')) $o
$o = Run @('status', '-JSON')
Check 'status -JSON 输出合法 JSON' ($o.TrimStart().StartsWith('{')) $o

# 17) help
$o = Run @('help')
Check 'help 列出用法' ($o -match 'add <名字>') $o

if ($fail -eq 0) { Write-Host "`nALL PASS" -ForegroundColor Green; exit 0 }
else { Write-Host "`n$fail 项失败" -ForegroundColor Red; exit 1 }
