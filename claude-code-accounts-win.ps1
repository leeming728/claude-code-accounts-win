#requires -Version 5.1
<#
.SYNOPSIS
    claude-anywhere — 在 Windows 上让 Claude Code 用多个账号（profile），并自动切换到下一个还没撞限额的账号。

.DESCRIPTION
    "空地方"：Claude Code 官方只认一个登录。realiti4/claude-swap 做了自动轮换（⭐5.4k）但只
    管 Claude Code、且对 Windows 的兼容要自己配；Windows 上还在缺一个"装了就能用、不依赖
    Python/Node"的版本。这个脚本就是那个空白的 MVP：纯 PowerShell，一个 .ps1 + 一个 profiles.json。

    每个账号是独立的 CLAUDE_CONFIG_DIR 目录（Windows 上 Claude Code 认这个变量），
    登录态互不干扰；CLAUDE_CONFIG_DIR + 账号目录 = 一套完整的 Claude Code 配置。

    使用：
        .\claude-anywhere.ps1 add work             # 添加账号：会用 work 配置启动 claude，首次启动请你登录
        .\claude-anywhere.ps1 run                  # 用当前账号启动 claude（默认 work）
        .\claude-anywhere.ps1 use work             # 把 work 设为当前账号
        .\claude-anywhere.ps1 next                 # 手动切到下一个账号
        .\claude-anywhere.ps1 auto                 # 自动循环：遇到限额（rate limit / usage limit）就切下一个再跑
        .\claude-anywhere.ps1 list                 # 列出所有账号 + 目录存在性 + 最近一次用到的日期
        .\claude-anywhere.ps1 status               # 显示当前账号 + 该账号的限额/额度提示（若 claude 支持 /status）
        .\claude-anywhere.ps1 remove work          # 删除账号（仅从 profiles.json 移除，不删目录，除非加 --purge）
        .\claude-anywhere.ps1 doctor               # 环境自检：claude 是否在 PATH、目录是否可写、profiles.json 完整性

    参数（全局）：
        -ClaudeCmd <path>     claude 可执行文件路径，默认从 PATH 找 "claude"
        -Root <dir>           账号根目录，默认 %APPDATA%\claude-anywhere
        -NoRetry              停在第一个账号，不自动轮换
        -RetryOn <pattern>    判定"限额"的正则，默认匹配 rate.?limit|usage.?limit|quota|429|too many requests|out of usage|monthly limit|weekly limit

    环境变量：
        CLAUDE_ANYWHERE_ROOT    覆盖 -Root
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Command = 'run',
    [Parameter(Position = 1)]
    [string]$Name = '',
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$ClaudeArgs = @(),
    [string]$ClaudeCmd = '',
    [string]$Root = '',
    [switch]$NoRetry,
    [switch]$NoLaunch,
    [switch]$Purge,
    [string]$RetryOn = 'rate.?limit|usage.?limit|quota|429|too many requests|out of usage|monthly limit|weekly limit|hit your limit|limit reached',
    [switch]$JSON
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}
try { [Console]::InputEncoding = [Text.Encoding]::UTF8 } catch {}
$script:LastStderr = ''
$script:LastStdout = ''

# ------------------------------------------------------------------ 配置路径

function Get-Root {
    if ($Root) { return $Root }
    if ($env:CLAUDE_ANYWHERE_ROOT) { return $env:CLAUDE_ANYWHERE_ROOT }
    $base = if ($env:APPDATA) { $env:APPDATA } else { Join-Path $HOME 'AppData\Roaming' }
    return (Join-Path $base 'claude-anywhere')
}

function Get-ProfilesFile { Join-Path (Get-Root) 'profiles.json' }

function Initialize-Root {
    $r = Get-Root
    if (-not (Test-Path $r)) { New-Item -ItemType Directory -Force -Path $r | Out-Null }
}

function Read-Profiles {
    $f = Get-ProfilesFile
    if (-not (Test-Path $f)) { return @{ current = ''; profiles = @() } }
    try {
        $raw = Get-Content $f -Raw -Encoding UTF8
        $obj = $raw | ConvertFrom-Json
        $list = @()
        if ($obj.profiles) { $list = @($obj.profiles) }
        return @{ current = [string]$obj.current; profiles = $list }
    } catch {
        Write-Warning "profiles.json 解析失败（$($_.Exception.Message)），当作空配置处理"
        return @{ current = ''; profiles = @() }
    }
}

function Save-Profiles($p) {
    Initialize-Root
    $json = $p | ConvertTo-Json -Depth 6
    $f = Get-ProfilesFile
    [IO.File]::WriteAllText($f, $json, [Text.UTF8Encoding]::new($false))
}

function Get-ClaudeCmd {
    if ($ClaudeCmd) { return $ClaudeCmd }
    $c = Get-Command claude -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    # Windows 上常见安装点
    foreach ($p in @("$env:APPDATA\npm\claude.cmd", "$env:LOCALAPPDATA\Programs\claude\claude.exe")) {
        if ($p -and (Test-Path $p)) { return $p }
    }
    return ''
}

function Get-ProfileDir([string]$n) {
    return (Join-Path (Join-Path (Get-Root) 'profiles') $n)
}

# ------------------------------------------------------------------ 基础操作

function Show-Error($msg) { Write-Host "[claude-anywhere] $msg" -ForegroundColor Red }

function Resolve-CurrentProfile($p) {
    if ($p.current) { return $p.current }
    if ($p.profiles.Count -gt 0) { return [string]$p.profiles[0].name }
    return ''
}

function Cmd-List {
    $p = Read-Profiles; $cur = Resolve-CurrentProfile $p
    if ($p.profiles.Count -eq 0) {
        Write-Host "还没有账号。先跑： .\claude-anywhere.ps1 add <名字>"
        return
    }
    $rows = foreach ($pr in $p.profiles) {
        $dir = Get-ProfileDir $pr.name
        $exists = Test-Path $dir
        $mark = if ($pr.name -eq $cur) { '*' } else { ' ' }
        [pscustomobject]@{
            Current = $mark
            Name    = $pr.name
            Dir     = $dir
            Exists  = $exists
            LastRun = if ($pr.lastRun) { $pr.lastRun } else { '-' }
            Notes   = if ($pr.notes) { $pr.notes } else { '' }
        }
    }
    if ($JSON) { $rows | ConvertTo-Json -Depth 4 } else { $rows | Format-Table -AutoSize }
}

function Cmd-Add([string]$n) {
    if (-not $n) { Show-Error "add 需要一个账号名，例如： add work"; return }
    Initialize-Root
    $p = Read-Profiles
    if ($p.profiles | Where-Object { $_.name -eq $n }) {
        Show-Error "账号 '$n' 已存在。要重新登录它，先 remove 或直接 use $n 然后在 claude 里 /logout"
        return
    }
    $dir = Get-ProfileDir $n
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $p.profiles += [pscustomobject]@{ name = $n; createdAt = (Get-Date).ToString('s'); lastRun = ''; notes = '' }
    if (-not $p.current) { $p.current = $n }
    Save-Profiles $p
    Write-Host "已添加账号 '$n'（目录：$dir）"
    if ($NoLaunch) { Write-Host "未自动启动 claude（-NoLaunch）。用： .\claude-anywhere.ps1 use $n 然后 run"; return }
    Write-Host "现在启动一次 claude 让它登录这个账号："
    Launch-Claude -Name $n -ExtraArgs @()
}

function Cmd-Use([string]$n) {
    if (-not $n) { Show-Error "use 需要一个账号名"; return }
    $p = Read-Profiles
    if (-not ($p.profiles | Where-Object { $_.name -eq $n })) { Show-Error "账号 '$n' 不存在"; return }
    $p.current = $n
    Save-Profiles $p
    Write-Host "当前账号已切到 '$n'"
}

function Cmd-Remove([string]$n, [switch]$Purge) {
    if (-not $n) { Show-Error "remove 需要一个账号名"; return }
    $p = Read-Profiles
    $hit = $p.profiles | Where-Object { $_.name -eq $n }
    if (-not $hit) { Show-Error "账号 '$n' 不存在"; return }
    $p.profiles = @($p.profiles | Where-Object { $_.name -ne $n })
    if ($p.current -eq $n) { $p.current = if ($p.profiles.Count -gt 0) { [string]$p.profiles[0].name } else { '' } }
    Save-Profiles $p
    $dir = Get-ProfileDir $n
    if ($Purge -and (Test-Path $dir)) { Remove-Item -Recurse -Force $dir; Write-Host "已删除目录：$dir" }
    else { Write-Host "已从清单移除 '$n'（目录保留在 $dir）" }
}

function Cmd-Doctor {
    $ok = $true
    $cmd = Get-ClaudeCmd
    if ($cmd) { Write-Host "[OK] claude 可执行：$cmd" -ForegroundColor Green }
    else { Write-Host "[FAIL] PATH 里找不到 claude，也没找到默认安装点。用 -ClaudeCmd 指定路径。" -ForegroundColor Red; $ok = $false }
    $r = Get-Root
    try { Initialize-Root; $probe = Join-Path $r '.write-test'; [IO.File]::WriteAllText($probe, 'x'); Remove-Item $probe -Force; Write-Host "[OK] 根目录可写：$r" -ForegroundColor Green }
    catch { Write-Host "[FAIL] 根目录不可写/不存在：$r — $($_.Exception.Message)" -ForegroundColor Red; $ok = $false }
    $p = Read-Profiles
    if ($p.profiles.Count -eq 0) { Write-Host "[INFO] 还没有账号，先 add <名字>" }
    else {
        $dup = $p.profiles | Group-Object name | Where-Object Count -gt 1
        if ($dup) { Write-Host "[FAIL] 账号名重复：$($dup.Name -join ', ')" -ForegroundColor Red; $ok = $false }
        Write-Host "[OK] profiles.json 正常：$($p.profiles.Count) 个账号，当前='$(Resolve-CurrentProfile $p)'" -ForegroundColor Green
    }
    # 环境变量冲突检查
    if ($env:CLAUDE_CONFIG_DIR) { Write-Host "[WARN] 当前 shell 已设置 CLAUDE_CONFIG_DIR=$($env:CLAUDE_CONFIG_DIR)，会被本脚本覆盖" -ForegroundColor Yellow }
    if ($ok) { Write-Host "doctor: 全部通过" -ForegroundColor Green } else { Write-Host "doctor: 有失败项" -ForegroundColor Red }
}

# ------------------------------------------------------------------ 启动

function Get-ProfileListOrdered {
    param($p)
    # 当前账号排第一，其余按顺序轮转，避免"切到下一个"时重复撞同一个
    $cur = Resolve-CurrentProfile $p
    $names = @($p.profiles | ForEach-Object { [string]$_.name })
    $i = [Array]::IndexOf($names, $cur)
    if ($i -le 0) { return $names }
    return @($names[$i..($names.Count - 1)]) + @($names[0..($i - 1)])
}

function Launch-Claude {
    param([string]$Name, [string[]]$ExtraArgs)
    $p = Read-Profiles
    $prof = $p.profiles | Where-Object { $_.name -eq $Name } | Select-Object -First 1
    if (-not $prof) { Show-Error "账号 '$Name' 不存在"; return -1 }
    $dir = Get-ProfileDir $Name
    New-Item -ItemType Directory -Force -Path $dir | Out-Null

    $cmd = Get-ClaudeCmd
    if (-not $cmd) {
        Show-Error "找不到 claude。用 -ClaudeCmd 指定，或装 Claude Code 后再试（npm i -g @anthropic-ai/claude-code）"
        return -1
    }

    # 记一次运行时间
    $prof.lastRun = (Get-Date).ToString('s')
    try { Save-Profiles $p } catch {}

    $env:CLAUDE_CONFIG_DIR = $dir
    Write-Host "[claude-anywhere] 账号=$Name  CLAUDE_CONFIG_DIR=$dir" -ForegroundColor Cyan
    if ($ExtraArgs -and $ExtraArgs.Count -gt 0) {
        Write-Host "[claude-anywhere] 透传参数：$($ExtraArgs -join ' ')" -ForegroundColor DarkGray
    }

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $cmd
    $psi.Arguments = (($ExtraArgs | ForEach-Object {
        if ($_ -match '\s' -or $_ -eq '') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
    }) -join ' ')
    $psi.UseShellExecute = $false
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardOutput = $true   # claude 的输出（含限额提示）要读来做判断
    $psi.WorkingDirectory = (Get-Location).Path
    $psi.EnvironmentVariables['CLAUDE_CONFIG_DIR'] = $dir

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    [void]$proc.Start()
    $stderrTask = $proc.StandardError.ReadToEndAsync()
    $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
    $proc.WaitForExit()
    $sw.Stop()
    $script:LastStderr = [string]$stderrTask.Result
    $script:LastStdout = [string]$stdoutTask.Result
    if ($script:LastStdout) { Write-Host $script:LastStdout }
    if ($script:LastStderr) { Write-Host $script:LastStderr }
    return $proc.ExitCode
}

# ------------------------------------------------------------------ 自动轮换

function Cmd-Auto {
    param([string[]]$ExtraArgs = @())
    $p = Read-Profiles
    if ($p.profiles.Count -eq 0) { Show-Error "还没有账号。先 add <名字>"; return }
    $names = Get-ProfileListOrdered $p
    $names = $names | Where-Object { $_ }
    if (-not $names -or $names.Count -eq 0) { Show-Error "账号列表为空"; return }

    $attempted = @()
    $idx = 0
    while ($idx -lt $names.Count) {
        $n = $names[$idx]
        $attempted += $n
        $code = Launch-Claude -Name $n -ExtraArgs $ExtraArgs
        if ($code -eq 0) { return }
        if ($NoRetry) { return }
        # 退出码非 0：把 stdout+stderr 合起来匹配限额关键词（claude 的限额提示常打在 stdout）
        $combined = ($script:LastStdout + "`n" + $script:LastStderr)
        Write-Host "[claude-anywhere] 账号 '$n' 退出码 $code" -ForegroundColor Yellow
        if ($combined -and ($combined -match $RetryOn)) {
            Write-Host "[claude-anywhere] 命中限额关键词，切到下一个账号" -ForegroundColor Yellow
            $idx++
            if ($idx -lt $names.Count) {
                $nextName = $names[$idx]
                $p2 = Read-Profiles; $p2.current = $nextName; try { Save-Profiles $p2 } catch {}
                Write-Host "[claude-anywhere] 下一个：$nextName"
                continue
            }
            Write-Host "[claude-anywhere] 已是最后一个账号，不再轮换" -ForegroundColor Yellow
            return
        }
        Write-Host "[claude-anywhere] 不是限额导致的退出，不轮换" -ForegroundColor Yellow
        return
    }
    Show-Error "所有账号都试过且都有问题（$($attempted -join ', ')）"
}

# ------------------------------------------------------------------ 命令分发

Initialize-Root

switch ($Command.ToLower()) {
    'list'   { Cmd-List; break }
    'ls'     { Cmd-List; break }
    'doctor' { Cmd-Doctor; break }
    'add'    { Cmd-Add $Name; break }
    'new'    { Cmd-Add $Name; break }
    'use'    { Cmd-Use $Name; break }
    'switch' { Cmd-Use $Name; break }
    'remove' { Cmd-Remove $Name -Purge:$Purge }
    'rm'     { Cmd-Remove $Name -Purge:$Purge }
    'run' {
        $p = Read-Profiles
        $cur = Resolve-CurrentProfile $p
        if (-not $cur) { Show-Error "还没有账号。先 add <名字>"; break }
        $null = Launch-Claude -Name $cur -ExtraArgs $ClaudeArgs
        break
    }
    'auto'   { Cmd-Auto -ExtraArgs $ClaudeArgs; break }
    'status' {
        $p = Read-Profiles; $cur = Resolve-CurrentProfile $p
        Write-Host "当前账号: $(if($cur){$cur}else{'(无)'})"
        Write-Host "根目录:   $(Get-Root)"
        Write-Host "claude:   $(if(Get-ClaudeCmd){Get-ClaudeCmd}else{'(未找到)'})"
        if ($p.profiles.Count -gt 0) {
            Write-Host "账号:     $((@($p.profiles | ForEach-Object { $_.name })) -join ', ')"
        }
        break
    }
    default {
        Write-Host "用法："
        Write-Host "  .\claude-anywhere.ps1 add <名字>     添加账号（会启动 claude 让你登录）"
        Write-Host "  .\claude-anywhere.ps1 run            用当前账号启动 claude"
        Write-Host "  .\claude-anywhere.ps1 use <名字>     切当前账号"
        Write-Host "  .\claude-anywhere.ps1 list           列账号"
        Write-Host "  .\claude-anywhere.ps1 status         显示当前状态"
        Write-Host "  .\claude-anywhere.ps1 auto           遇到限额自动切下一个账号"
        Write-Host "  .\claude-anywhere.ps1 remove <名字>  移除账号（加 -Purge 删目录）"
        Write-Host "  .\claude-anywhere.ps1 doctor         环境自检"
    }
}
