<#
    deploy.ps1 - Copy Bugsy (and optionally BugsyProbe) into the Forever AddOns folder.

    The repo keeps "## Version: @project-version@" for the packager; the deployed
    copy gets "dev". The repo copy is never modified. Bugsy embeds no library yet.

    Usage:
        pwsh Tools/deploy.ps1               # !Bugsy
        pwsh Tools/deploy.ps1 -Probe        # ...and BugsyProbe
        pwsh Tools/deploy.ps1 -ProbeOnly    # just BugsyProbe

    BugsyProbe is a ForeverProbe module: -Probe and -ProbeOnly run the ForeverProbe
    checkout's deploy ($env:FOREVERPROBE, else ..\ForeverProbe) with -Module, which
    deploys the host, then the checked module, its TOC stamped and its globals linted.
        pwsh Tools/deploy.ps1 -AddOnsPath "D:\...\_forever_\Interface\AddOns"
#>

param(
    [string]$AddOnsPath = "C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns",
    [switch]$Probe,
    [switch]$ProbeOnly
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
if (-not (Test-Path -LiteralPath $AddOnsPath -PathType Container)) { Write-Error "AddOns path not found: $AddOnsPath"; exit 1 }
# Absolute from here on (#45): a relative path is read against this shell's location, once,
# so the copy, the stale-file sweep and the probe's host all mean the same folder.
$AddOnsPath = (Resolve-Path -LiteralPath $AddOnsPath).ProviderPath
$ForeverProbe = if ($env:FOREVERPROBE) { $env:FOREVERPROBE } else { Join-Path (Split-Path -Parent $RepoRoot) "ForeverProbe" }
$Toc = "!Bugsy.toc"

# A junction or symbolic link at a deployed folder or anywhere in it would carry the copy and
# the stale-file sweep into another folder (Codex, #65; for the probe's folders, Codex on #81):
# refuse before writing anything. (A link inside isn't followed by -Recurse, so it is listed,
# and caught, as itself.)
function Assert-NoLinks([string]$dest) {
    if (Test-Path -LiteralPath $dest) {
        $top = Get-Item -LiteralPath $dest -Force
        $links = @($top) + @(if (-not ($top.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                Get-ChildItem -LiteralPath $dest -Recurse -Force }) |
            Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint }
        if ($links) {
            Write-Host "  links found: $(($links | ForEach-Object { $_.FullName }) -join ', ')" -ForegroundColor Red
            Write-Error "refusing to deploy: $dest is or holds a junction or symbolic link; remove the link and deploy again"
            exit 1
        }
    }
}

function Deploy-Addon {
    $dest = Join-Path $AddOnsPath "!Bugsy"
    Write-Host "Deploying Bugsy -> $dest" -ForegroundColor Cyan
    Assert-NoLinks $dest
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    # The TOC is the list of what ships.
    $lua = @(Get-Content -LiteralPath (Join-Path $RepoRoot $Toc) | ForEach-Object { $_.Trim() } |
        Where-Object { $_ -notmatch "^#" -and $_ -match "[.]lua$" })
    $media = @(Get-ChildItem -LiteralPath (Join-Path $RepoRoot "Media") -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -in ".tga", ".blp" } | ForEach-Object { "Media\" + $_.Name })
    $files = @($Toc, "LICENSE") + $lua + $media
    foreach ($f in $files) {
        $src = Join-Path $RepoRoot $f
        $to = Join-Path $dest $f
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $to) | Out-Null
        if ($f -like "*.toc") {
            (Get-Content -LiteralPath $src -Raw) -replace '## Version: @project-version@', '## Version: dev' |
                Set-Content -LiteralPath $to -NoNewline
        } else {
            Copy-Item -LiteralPath $src -Destination $to -Force
        }
        Write-Host "  $f"
    }
    # A file removed from the repo must not linger where the client finds it. Paths are taken
    # relative to the folder as enumerated (#45: never by trimming a length off another
    # spelling of it), and nothing outside that folder is ever removed.
    $keep = $files | ForEach-Object { $_.Replace("/", "\") }
    $root = (Get-Item -LiteralPath $dest).FullName.TrimEnd('\', '/')
    Get-ChildItem -LiteralPath $root -File -Recurse | ForEach-Object {
        $rel = [IO.Path]::GetRelativePath($root, $_.FullName).Replace("/", "\")
        # a parent component, not a name that starts with dots (..old.lua is inside: Codex, #65)
        if ($rel -eq ".." -or $rel.StartsWith("..\") -or [IO.Path]::IsPathRooted($rel)) {
            Write-Error "refusing to remove $($_.FullName): outside $root"; exit 1
        }
        if ($keep -notcontains $rel) {
            Write-Host "  removing stale $rel" -ForegroundColor DarkYellow
            Remove-Item -LiteralPath $_.FullName -Force
        }
    }
}

function Deploy-Probe {
    # ForeverProbe's own deploy, -Module (#41, PROBES.md step 3): the host, then BugsyProbe,
    # after checking it (its TOC depends on ForeverProbe, every listed file is there and inside
    # the folder, luac -p). A refused module copies nothing, the host included. The copy's TOC
    # is stamped with the commit, the module's globals are linted (warnings), and files the
    # TOC no longer lists are removed.
    $fpDeploy = Join-Path $ForeverProbe "Tools\deploy.ps1"
    if (-not (Test-Path -LiteralPath $fpDeploy)) {
        Write-Error "ForeverProbe checkout not found at $ForeverProbe (or set `$env:FOREVERPROBE)"
        exit 1
    }
    # Absolute from here on: .NET's ParseFile reads a relative path against the process's
    # folder, not this session's location, which Test-Path used (Codex on #81).
    $fpDeploy = (Resolve-Path -LiteralPath $fpDeploy).ProviderPath
    # A checkout from before -Module (ForeverProbe#47) would take it as a stray argument, deploy
    # only the host and exit 0 (Codex on #81): read its parameters first.
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($fpDeploy, [ref]$null, [ref]$null)
    $params = @(if ($ast.ParamBlock) { $ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath } })
    if ($params -notcontains "Module") {
        Write-Error "ForeverProbe at $ForeverProbe has no deploy -Module: update it (git pull) and deploy again"
        exit 1
    }
    # ForeverProbe's deploy sweeps both folders after copying: neither may be a link.
    Assert-NoLinks (Join-Path $AddOnsPath "ForeverProbe")
    Assert-NoLinks (Join-Path $AddOnsPath "BugsyProbe")
    & pwsh -NoProfile -File $fpDeploy -AddOnsPath $AddOnsPath -Module (Join-Path $RepoRoot "Tools\BugsyProbe")
    if ($LASTEXITCODE -ne 0) { Write-Error "probe deploy refused (ForeverProbe's deploy -Module said why)"; exit 1 }
}

if (-not $ProbeOnly) { Deploy-Addon }
if ($Probe -or $ProbeOnly) { Deploy-Probe }

Write-Host ""
Write-Host "/reload is enough, a brand-new addon folder included." -ForegroundColor Yellow
Write-Host "In game:  /bugsy   (probe: /fp bugsy, /fp steps; disable any other error collector for the probe)" -ForegroundColor Green
