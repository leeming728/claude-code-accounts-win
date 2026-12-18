#requires -Version 5.1
<#
.SYNOPSIS
    claude-code-accounts-win — 在 Windows 上让 Claude Code 用多个账号（profile），撞限额时自动切到下一个。

.DESCRIPTION
    每个账号是独立的 CLAUDE_CONFIG_DIR 目录（Claude Code 认这个环境变量），登录态互不干扰。
    纯 PowerShell 5.1，零依赖；一个 .ps1 + 一个 profiles.json。

    命令：
        .\claude-code-accounts-win.ps1 add work              # 添加账号（会启动 claude 让你登录）
        .\claude-code-accounts-win.ps1 run                   # 用当前账号启动 claude
        .\claude-code-accounts-win.ps1 run --print hi        # 透传参数给 claude
        .\claude-code-accounts-win.ps1 use work              # 切当前账号
        .\claude-code-accounts-win.ps1 next                  # 切到下一个账号
        .\claude-code-accounts-win.ps1 auto                  # 撞限额自动切下一个账号
        .\claude-code-accounts-win.ps1 list                  # 列账号
        .\claude-code-accounts-win.ps1 status                # 当前账号 / 根目录 / claude 路径
        .\claude-code-accounts-win.ps1 notes work "公司号"   # 给账号加备注
        .\claude-code-accounts-win.ps1 remove work           # 移除账号（加 -Purge 删目录）
        .\claude-code-accounts-win.ps1 doctor                # 环境自检
        .\claude-code-accounts-win.ps1 export                # 导出账号清单 JSON（给另一台机器用）
        .\claude-code-accounts-win.ps1 import profiles.json  # 导入账号清单（只加不覆盖）

    全局参数：
        -ClaudeCmd <path>    claude 可执行文件路径，默认从 PATH 找 claude
        -Root <dir>          账号根目录，默认 %APPDATA%\claude-code-accounts-win
        -NoRetry             不轮换，失败即停
        -NoLaunch            add 时只登记，不启动 claude
        -Purge               remove 时连目录一起删
        -RetryOn <regex>     "限额"判定正则
        -JSON                list 输出 JSON

    环境变量：
        CLAUDE_CODE_ACCOUNTS_WIN_ROOT   覆盖 -Root（兼容旧名 CLAUDE_ANYWHERE_ROOT）
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Command = 'run',
    [Parameter(Position = 1)]
    [string]$Name = '',
    [Parameter(Position = 2)]
    [string]$Value = '',
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$ClaudeArgs = @(),
    [string]$ClaudeCmd = '',
    [string]$Root = '',
    [switch]$NoRetry,
    [switch]$NoLaunch,
    [switch]$Purge,
    [string]$RetryOn = 'rate.?limit|usage.?limit|quota|429|too many requests|out of usage|monthly limit|weekly limit|hit your limit|limit reached|you''?ve hit',
    [switch]$JSON
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch {}
try { [Console]::InputEncoding = [Text.Encoding]::UTF8 } catch {}
$script:LastStderr = ''
$script:LastStdout = ''
$script:Tag = 'claude-code-accounts-win'

# ------------------------------------------------------------------ 路径

function Get-Root {
    if ($Root) { return $Root }
    if ($env:CLAUDE_CODE_ACCOUNTS_WIN_ROOT) { return $env:CLAUDE_CODE_ACCOUNTS_WIN_ROOT }
    if ($env:CLAUDE_ANYWHERE_ROOT) { return $env:CLAUDE_ANYWHERE_ROOT }   # 旧名兼容
    $base = if ($env:APPDATA) { $env:APPDATA } else { Join-Path $HOME 'AppData\Roaming' }
    return (Join-Path $base 'claude-code-accounts-win')
}

function Get-ProfilesFile { Join-Path (Get-Root) 'profiles.json' }

function Initialize-Root {
    $r = Get-Root
    if (-not (Test-Path $r)) { New-Item -ItemType Directory -Force -Path $r | Out-Null }
}

function Get-ProfileDir([string]$n) {
    return (Join-Path (Join-Path (Get-Root) 'profiles') $n)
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
    foreach ($p in @("$env:APPDATA\npm\claude.cmd", "$env:LOCALAPPDATA\Programs\claude\claude.exe")) {
        if ($p -and (Test-Path $p)) { return $p }
    }
    return ''
}

function Resolve-CurrentProfile($p) {
    if ($p.current) { return $p.current }
    if ($p.profiles.Count -gt 0) { return [string]$p.profiles[0].name }
    return ''
}

function Show-Error($msg) { Write-Host "[$script:Tag] $msg" -ForegroundColor Red }
function Show-Info($msg)  { Write-Host "[$script:Tag] $msg" -ForegroundColor Cyan }

# ------------------------------------------------------------------ 列表 / 状态

function Cmd-List {
    $p = Read-Profiles; $cur = Resolve-CurrentProfile $p
    if ($p.profiles.Count -eq 0) {
        Show-Info "还没有账号。先跑： .\claude-code-accounts-win.ps1 add <名字>"
        return
    }
    $rows = foreach ($pr in $p.profiles) {
        $dir = Get-ProfileDir $pr.name
        [pscustomobject]@{
            Current = if ($pr.name -eq $cur) { '*' } else { ' ' }
            Name    = $pr.name
            Exists  = (Test-Path $dir)
            LastRun = if ($pr.lastRun) { $pr.lastRun } else { '-' }
            Notes   = if ($pr.notes) { $pr.notes } else { '' }
            Dir     = $dir
        }
    }
    if ($JSON) { $rows | ConvertTo-Json -Depth 4 } else { $rows | Format-Table -AutoSize }
}

function Cmd-Status {
    $p = Read-Profiles; $cur = Resolve-CurrentProfile $p
    $cmd = Get-ClaudeCmd
    $info = [ordered]@{
        current = $cur
        root    = Get-Root
        claude  = if ($cmd) { $cmd } else { '(未找到)' }
        accounts = @($p.profiles | ForEach-Object { $_.name })
    }
    if ($JSON) { $info | ConvertTo-Json -Depth 4; return }
    Write-Host "当前账号: $(if ($cur) { $cur } else { '(无)' })"
    Write-Host "根目录:   $(Get-Root)"
    Write-Host "claude:   $(if ($cmd) { $cmd } else { '(未找到)' })"
    if ($p.profiles.Count -gt 0) { Write-Host "账号:     $($info.accounts -join ', ')" }
}

# ------------------------------------------------------------------ 增删改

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
    if ($NoLaunch) { Write-Host "未自动启动 claude（-NoLaunch）。用： .\claude-code-accounts-win.ps1 use $n 然后 run"; return }
    Write-Host "现在启动一次 claude 让它登录这个账号："
    $null = Launch-Claude -Name $n -ExtraArgs @()
}

function Cmd-Use([string]$n) {
    if (-not $n) { Show-Error "use 需要一个账号名"; return }
    $p = Read-Profiles
    if (-not ($p.profiles | Where-Object { $_.name -eq $n })) { Show-Error "账号 '$n' 不存在"; return }
    $p.current = $n
    Save-Profiles $p
    Write-Host "当前账号已切到 '$n'"
}

function Cmd-Next {
    $p = Read-Profiles
    if ($p.profiles.Count -eq 0) { Show-Error "还没有账号。先 add <名字>"; return }
    $names = @(Get-ProfileListOrdered $p | Where-Object { $_ })
    if ($names.Count -lt 2) { Write-Host "只有 1 个账号，无需切换"; return }
    $next = $names[1]
    $p.current = $next
    Save-Profiles $p
    Write-Host "当前账号已切到 '$next'"
}

function Cmd-Notes([string]$n, [string]$text) {
    if (-not $n) { Show-Error "notes 需要账号名，例如： notes work 公司号"; return }
    $p = Read-Profiles
    $hit = $p.profiles | Where-Object { $_.name -eq $n } | Select-Object -First 1
    if (-not $hit) { Show-Error "账号 '$n' 不存在"; return }
    $hit.notes = $text
    Save-Profiles $p
    Write-Host "已更新 '$n' 备注：$text"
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

# ------------------------------------------------------------------ 导入导出

function Cmd-Export([string]$outFile) {
    $p = Read-Profiles
    $names = @($p.profiles | ForEach-Object {
        [pscustomobject]@{ name = $_.name; notes = $_.notes; createdAt = $_.createdAt }
    })
    # ConvertTo-Json 在 PS 5.1 里对「单元素数组」会退化成对象，用 -AsArray 保持数组保证 import 能识别
    $out = ConvertTo-Json -InputObject @($names) -Depth 4
    if ($JSON) { Write-Host $out; return }
    if ($outFile) { [IO.File]::WriteAllText($outFile, $out, [Text.UTF8Encoding]::new($false)); Write-Host "已导出到 $outFile" }
    else { Write-Host $out }
}

function Cmd-Import([string]$inFile) {
    if (-not $inFile -or -not (Test-Path $inFile)) { Show-Error "import 需要一个存在的 JSON 文件路径"; return }
    $p = Read-Profiles
    $rawObj = $null
    try { $rawObj = Get-Content $inFile -Raw -Encoding UTF8 | ConvertFrom-Json } catch { Show-Error "文件不是合法 JSON: $($_.Exception.Message)"; return }
    # PowerShell 5.1 的 ConvertFrom-Json 对数组会展开成多个输出、再被 @() 包成「每项一个」的大对象；
    # 所以手动拼数组：既支持 [{...},{...}] 也支持 {...}。
    $incoming = @()
    if ($rawObj -is [System.Array]) { $incoming = @($rawObj) }
    elseif ($rawObj -is [pscustomobject]) { $incoming = @($rawObj) }
    elseif ($rawObj -is [string]) { $incoming = @() }
    $added = 0
    foreach ($x in $incoming) {
        if (-not $x.name) { continue }
        if ($p.profiles | Where-Object { $_.name -eq $x.name }) { continue }
        $p.profiles += [pscustomobject]@{ name = [string]$x.name; createdAt = [string]$x.createdAt; lastRun = ''; notes = [string]$x.notes }
        New-Item -ItemType Directory -Force -Path (Get-ProfileDir ([string]$x.name)) | Out-Null
        $added++
    }
    if (-not $p.current -and $p.profiles.Count -gt 0) { $p.current = [string]$p.profiles[0].name }
    Save-Profiles $p
    Write-Host "已导入 $added 个新账号（已存在的跳过）；当前账号：$(Resolve-CurrentProfile $p)"
}

# ------------------------------------------------------------------ 自检

function Cmd-Doctor {
    $ok = $true
    $cmd = Get-ClaudeCmd
    if ($cmd) { Write-Host "[OK] claude 可执行：$cmd" -ForegroundColor Green }
    else { Write-Host "[FAIL] PATH 里找不到 claude，也没找到默认安装点。用 -ClaudeCmd 指定路径。" -ForegroundColor Red; $ok = $false }
    $r = Get-Root
    try {
        Initialize-Root; $probe = Join-Path $r '.write-test'
        [IO.File]::WriteAllText($probe, 'x'); Remove-Item $probe -Force
        Write-Host "[OK] 根目录可写：$r" -ForegroundColor Green
    } catch { Write-Host "[FAIL] 根目录不可写/不存在：$r — $($_.Exception.Message)" -ForegroundColor Red; $ok = $false }
    $p = Read-Profiles
    if ($p.profiles.Count -eq 0) { Write-Host "[INFO] 还没有账号，先 add <名字>" }
    else {
        $dup = $p.profiles | Group-Object name | Where-Object Count -gt 1
        if ($dup) { Write-Host "[FAIL] 账号名重复：$($dup.Name -join ', ')" -ForegroundColor Red; $ok = $false }
        Write-Host "[OK] profiles.json 正常：$($p.profiles.Count) 个账号，当前='$(Resolve-CurrentProfile $p)'" -ForegroundColor Green
        foreach ($pr in $p.profiles) {
            if (-not (Test-Path (Get-ProfileDir $pr.name))) { Write-Host "[INFO] 账号 '$($pr.name)' 的目录不存在（下次 run 会重建）" -ForegroundColor Yellow }
        }
    }
    if ($env:CLAUDE_CONFIG_DIR) { Write-Host "[WARN] 当前 shell 已设置 CLAUDE_CONFIG_DIR=$($env:CLAUDE_CONFIG_DIR)，会被本脚本覆盖" -ForegroundColor Yellow }
    if ($ok) { Write-Host "doctor: 全部通过" -ForegroundColor Green } else { Write-Host "doctor: 有失败项" -ForegroundColor Red }
}

# ------------------------------------------------------------------ 启动 / 轮换

function Get-ProfileListOrdered {
    param($p)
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

    $prof.lastRun = (Get-Date).ToString('s')
    try { Save-Profiles $p } catch {}

    $env:CLAUDE_CONFIG_DIR = $dir
    Write-Host "[$script:Tag] 账号=$Name  CLAUDE_CONFIG_DIR=$dir" -ForegroundColor Cyan
    if ($ExtraArgs -and $ExtraArgs.Count -gt 0) {
        Write-Host "[$script:Tag] 透传参数：$($ExtraArgs -join ' ')" -ForegroundColor DarkGray
    }

    $argLine = (($ExtraArgs | ForEach-Object {
        if ($_ -match '\s' -or $_ -eq '') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
    }) -join ' ')

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $cmd
    $psi.Arguments = $argLine
    $psi.UseShellExecute = $false
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardOutput = $true
    $psi.WorkingDirectory = (Get-Location).Path
    $psi.EnvironmentVariables['CLAUDE_CONFIG_DIR'] = $dir

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    [void]$proc.Start()
    $stderrTask = $proc.StandardError.ReadToEndAsync()
    $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
    $proc.WaitForExit()
    $script:LastStderr = [string]$stderrTask.Result
    $script:LastStdout = [string]$stdoutTask.Result
    if ($script:LastStdout) { Write-Host $script:LastStdout }
    if ($script:LastStderr) { Write-Host $script:LastStderr }
    return $proc.ExitCode
}

function Cmd-Auto {
    param([string[]]$ExtraArgs = @())
    $p = Read-Profiles
    if ($p.profiles.Count -eq 0) { Show-Error "还没有账号。先 add <名字>"; return }
    $names = @(Get-ProfileListOrdered $p | Where-Object { $_ })
    if ($names.Count -eq 0) { Show-Error "账号列表为空"; return }

    $attempted = @()
    $idx = 0
    while ($idx -lt $names.Count) {
        $n = $names[$idx]
        $attempted += $n
        $code = Launch-Claude -Name $n -ExtraArgs $ExtraArgs
        if ($code -eq 0) { return }
        if ($NoRetry) { return }
        $combined = ($script:LastStdout + "`n" + $script:LastStderr)
        Write-Host "[$script:Tag] 账号 '$n' 退出码 $code" -ForegroundColor Yellow
        if ($combined -and ($combined -match $RetryOn)) {
            Write-Host "[$script:Tag] 命中限额关键词，切到下一个账号" -ForegroundColor Yellow
            $idx++
            if ($idx -lt $names.Count) {
                $nextName = $names[$idx]
                $p2 = Read-Profiles; $p2.current = $nextName; try { Save-Profiles $p2 } catch {}
                Write-Host "[$script:Tag] 下一个：$nextName"
                continue
            }
            Write-Host "[$script:Tag] 已是最后一个账号，不再轮换" -ForegroundColor Yellow
            return
        }
        Write-Host "[$script:Tag] 不是限额导致的退出，不轮换" -ForegroundColor Yellow
        return
    }
    Show-Error "所有账号都试过且都有问题（$($attempted -join ', ')）"
}

# ------------------------------------------------------------------ 分发

function Show-Usage {
    Write-Host "用法："
    Write-Host "  .\claude-code-accounts-win.ps1 add <名字>        添加账号（会启动 claude 让你登录）"
    Write-Host "  .\claude-code-accounts-win.ps1 run              用当前账号启动 claude"
    Write-Host "  .\claude-code-accounts-win.ps1 use <名字>       切当前账号"
    Write-Host "  .\claude-code-accounts-win.ps1 next             切到下一个账号"
    Write-Host "  .\claude-code-accounts-win.ps1 list             列账号"
    Write-Host "  .\claude-code-accounts-win.ps1 status           显示当前状态"
    Write-Host "  .\claude-code-accounts-win.ps1 notes <名> <文本> 给账号加备注"
    Write-Host "  .\claude-code-accounts-win.ps1 auto             遇到限额自动切下一个账号"
    Write-Host "  .\claude-code-accounts-win.ps1 remove <名字>    移除账号（加 -Purge 删目录）"
    Write-Host "  .\claude-code-accounts-win.ps1 doctor           环境自检"
    Write-Host "  .\claude-code-accounts-win.ps1 export [file]    导出账号清单"
    Write-Host "  .\claude-code-accounts-win.ps1 import <file>    导入账号清单"
}

Initialize-Root

switch ($Command.ToLower()) {
    'list'   { Cmd-List; break }
    'ls'     { Cmd-List; break }
    'doctor' { Cmd-Doctor; break }
    'add'    { Cmd-Add $Name; break }
    'new'    { Cmd-Add $Name; break }
    'use'    { Cmd-Use $Name; break }
    'switch' { Cmd-Use $Name; break }
    'next'   { Cmd-Next; break }
    'notes'  { Cmd-Notes $Name $Value; break }
    'remove' { Cmd-Remove $Name -Purge:$Purge; break }
    'rm'     { Cmd-Remove $Name -Purge:$Purge; break }
    'export' { Cmd-Export $Name; break }
    'import' { Cmd-Import $Name; break }
    'run' {
        $p = Read-Profiles
        $cur = Resolve-CurrentProfile $p
        if (-not $cur) { Show-Error "还没有账号。先 add <名字>"; break }
        $null = Launch-Claude -Name $cur -ExtraArgs $ClaudeArgs
        break
    }
    'auto'   { Cmd-Auto -ExtraArgs $ClaudeArgs; break }
    'status' { Cmd-Status; break }
    'help'   { Show-Usage; break }
    default  { Show-Usage }
}
