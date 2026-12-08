<#
    run.ps1 - Syntax-check the addon, the library and the probe, and run every
    tests\test_*.lua under Lua 5.1, through WowTestKit's runner at the commit
    tests\kit.pin names (its README).

    Usage:
        pwsh tests/run.ps1
        pwsh tests/run.ps1 -Lua "C:\path\to\lua5.1.exe"
        pwsh tests/run.ps1 -KitDev        # the ..\WowTestKit working copy instead of the pin
#>

param(
    [string]$Lua = "C:\Program Files (x86)\Lua\5.1\lua.exe",
    [switch]$KitDev
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot

. (Join-Path $PSScriptRoot "kit.ps1")
$kit = Get-WowTestKit -RepoRoot $RepoRoot -KitDev:$KitDev

# The TOC's files are syntax-checked by the kit; the library and the probe are ours.
$extra = @(Get-ChildItem -LiteralPath (Join-Path $RepoRoot "LibBugsy-1.0") -Filter *.lua -File -ErrorAction SilentlyContinue |
    ForEach-Object { "LibBugsy-1.0\" + $_.Name })
$probeToc = Join-Path $RepoRoot "Tools\BugsyProbe\BugsyProbe.toc"
if (Test-Path -LiteralPath $probeToc) {
    $extra += @(Get-Content $probeToc | ForEach-Object { $_.Trim() } |
        Where-Object { $_ -notmatch "^#" -and $_ -match "[.]lua$" } | ForEach-Object { "Tools\BugsyProbe\$_" })
}
& (Join-Path $kit "scripts\run.ps1") -RepoRoot $RepoRoot -Toc "!Bugsy.toc" -Extra $extra -Lua $Lua
$code = $LASTEXITCODE

# Tools/deploy.ps1 into disposable folders (#45). Windows only, like the deploy script: CI
# (Ubuntu) runs the Lua tests alone.
if ($IsWindows) {
    & pwsh -NoProfile -File (Join-Path $PSScriptRoot "test_deploy.ps1")
    if ($LASTEXITCODE -ne 0) { $code = 1 }
}

# The release job's publishing step against a fake gh (#48). It needs bash 4, jq, node and
# Python; on Windows, Git's bash (a bare `bash` can be WSL's). CI runs it as its own step.
$bash = "bash"
if ($IsWindows) {
    # git.exe is in Git\cmd or Git\mingw64\bin, depending on the PATH: look up for usr\bin\bash.exe
    $bash = $null
    $git = (Get-Command git -ErrorAction SilentlyContinue).Source
    $dir = if ($git) { Split-Path $git } else { $null }
    while ($dir -and -not $bash) {
        $try = Join-Path $dir "usr\bin\bash.exe"
        if (Test-Path -LiteralPath $try) { $bash = $try }
        $dir = Split-Path $dir
    }
}
$ran = $false
if ($bash -and (Get-Command $bash -ErrorAction SilentlyContinue)) {
    $path = $env:PATH
    # Git's bash finds its coreutils (mktemp, grep...) in its own folder, not always on the PATH
    if ($IsWindows) { $env:PATH = (Split-Path $bash) + [IO.Path]::PathSeparator + $path }
    try {
        # Every tool the fixture needs, checked by the fixture itself in the bash that runs it
        # (--deps: a Python 3 that runs, not only a name that resolves; Codex on #76). A
        # missing one skips the fixture instead of failing the run.
        $fixture = Join-Path $PSScriptRoot "test_release_job.sh"
        & $bash $fixture --deps > $null 2>&1
        if ($LASTEXITCODE -eq 0) {
            $ran = $true
            & $bash $fixture
            if ($LASTEXITCODE -ne 0) { $code = 1 }
        }
    } finally { $env:PATH = $path }
}
if (-not $ran) { Write-Host "test_release_job: skipped (needs Git's bash, jq, node and Python)" }
exit $code
