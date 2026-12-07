<#
    test_deploy.ps1 - Tools/deploy.ps1 into disposable AddOns folders (#45): absolute and
    relative -AddOnsPath. The TOC (stamped "dev"), the files it lists, Media's textures and
    the licence survive; a stale file inside !Bugsy goes; files beside it stay.

    Windows only (the deploy script is): tests/run.ps1 runs it after the Lua tests.
        pwsh tests/test_deploy.ps1
#>

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
$Deploy = Join-Path $RepoRoot "Tools\deploy.ps1"
$Toc = "!Bugsy.toc"
$temp = [IO.Path]::GetFullPath([IO.Path]::GetTempPath())
$work = Join-Path $temp ("bugsy-deploy-" + [guid]::NewGuid().ToString("N"))
$failed = 0

function Check([bool]$ok, [string]$what) {
    if ($ok) { Write-Host "  ok   $what" } else { Write-Host "  FAIL $what" -ForegroundColor Red; $script:failed++ }
}

# What a deploy must leave in !Bugsy, from the repo (the same rule as the script, said here
# on its own so a broken script can't agree with itself).
$lua = @(Get-Content -LiteralPath (Join-Path $RepoRoot $Toc) | ForEach-Object { $_.Trim() } |
    Where-Object { $_ -notmatch "^#" -and $_ -match "[.]lua$" })
$media = @(Get-ChildItem -LiteralPath (Join-Path $RepoRoot "Media") -File |
    Where-Object { $_.Extension -in ".tga", ".blp" } | ForEach-Object { "Media\" + $_.Name })
$expected = @("LICENSE") + $lua + $media

function Seed([string]$addons) {
    New-Item -ItemType Directory -Force -Path (Join-Path $addons "!Bugsy\Media"), (Join-Path $addons "Other"),
        (Join-Path $addons "!BugsyOld") | Out-Null
    Set-Content -LiteralPath (Join-Path $addons "!Bugsy\Stale.lua") -Value "stale"
    Set-Content -LiteralPath (Join-Path $addons "!Bugsy\Media\Stale.tga") -Value "stale"
    Set-Content -LiteralPath (Join-Path $addons "!Bugsy\..old.lua") -Value "stale"   # dots, not a parent (Codex, #65)
    Set-Content -LiteralPath (Join-Path $addons "Sibling.txt") -Value "keep"
    Set-Content -LiteralPath (Join-Path $addons "Other\Other.lua") -Value "keep"
    Set-Content -LiteralPath (Join-Path $addons "!BugsyOld\Core.lua") -Value "keep"   # a name that starts the same
}

function Verify([string]$addons, [string]$label) {
    $dest = Join-Path $addons "!Bugsy"
    $tocPath = Join-Path $dest $Toc      # (PowerShell names ignore case: not $toc)
    Check (Test-Path -LiteralPath $tocPath) "${label}: the TOC is there"
    if (Test-Path -LiteralPath $tocPath) {
        $src = Get-Content -LiteralPath (Join-Path $RepoRoot $Toc) -Raw
        Check ((Get-Content -LiteralPath $tocPath -Raw) -eq ($src -replace '## Version: @project-version@', '## Version: dev')) "${label}: the TOC, stamped dev"
    }
    $missing = @($expected | Where-Object {
        $to = Join-Path $dest $_
        -not (Test-Path -LiteralPath $to) -or
            (Get-FileHash -LiteralPath $to).Hash -ne (Get-FileHash -LiteralPath (Join-Path $RepoRoot $_)).Hash
    })
    Check ($missing.Count -eq 0) "${label}: the $($expected.Count) files the TOC, Media and the licence make, as in the repo$(if ($missing.Count) { ': missing or different ' + ($missing -join ', ') })"
    Check (-not (Test-Path -LiteralPath (Join-Path $dest "Stale.lua"))) "${label}: a stale file in !Bugsy is removed"
    Check (-not (Test-Path -LiteralPath (Join-Path $dest "Media\Stale.tga"))) "${label}: and one in its Media folder"
    Check (-not (Test-Path -LiteralPath (Join-Path $dest "..old.lua"))) "${label}: and one named ..old.lua"
    foreach ($keep in @("Sibling.txt", "Other\Other.lua", "!BugsyOld\Core.lua")) {
        Check (Test-Path -LiteralPath (Join-Path $addons $keep)) "${label}: $keep beside it stays"
    }
}

function Run-Deploy([string]$path, [string]$from) {
    Push-Location -LiteralPath $from
    try { & pwsh -NoProfile -File $Deploy -AddOnsPath $path *> $null; return $LASTEXITCODE }
    finally { Pop-Location }
}

try {
    Write-Host "-- test_deploy.ps1"
    $cases = @(
        @{ label = "absolute"; folder = "abs\AddOns"; path = $null; from = "" },
        @{ label = "relative"; folder = "rel\AddOns"; path = "AddOns"; from = "rel" },
        @{ label = "relative, .\ and a trailing \"; folder = "dot\AddOns"; path = ".\AddOns\"; from = "dot" },
        @{ label = "relative, through .."; folder = "up\AddOns"; path = "..\AddOns"; from = "up\sub" }
    )
    foreach ($c in $cases) {
        $addons = Join-Path $work $c.folder
        Seed $addons
        $from = Join-Path $work $c.from
        New-Item -ItemType Directory -Force -Path $from | Out-Null
        $path = if ($c.path) { $c.path } else { $addons }
        $code = Run-Deploy $path $from
        Check ($code -eq 0) "$($c.label): the deploy succeeds (exit $code)"
        Verify $addons $c.label
    }
    # A second deploy over the first changes nothing that ships.
    $again = Join-Path $work "rel\AddOns"
    Check ((Run-Deploy "AddOns" (Join-Path $work "rel")) -eq 0) "again: the deploy succeeds"
    Verify $again "again"
    Check ((Run-Deploy "NoSuchFolder" $work) -ne 0) "a missing AddOns folder is refused"

    # A junction at !Bugsy, or inside it, would carry the copy and the sweep into another
    # folder (Codex, #65): refused before anything is written, the other folder untouched.
    foreach ($j in @(@{ label = "a junction at !Bugsy"; link = "!Bugsy" },
                     @{ label = "a junction at !Bugsy\Media"; link = "!Bugsy\Media" })) {
        $base = Join-Path $work ("junction-" + [guid]::NewGuid().ToString("N").Substring(0, 6))
        $addons = Join-Path $base "AddOns"
        $elsewhere = Join-Path $base "Elsewhere"
        New-Item -ItemType Directory -Force -Path $elsewhere, (Join-Path $addons "!Bugsy") | Out-Null
        Set-Content -LiteralPath (Join-Path $elsewhere "Victim.lua") -Value "not Bugsy's"
        $link = Join-Path $addons $j.link
        if (Test-Path -LiteralPath $link) { Remove-Item -LiteralPath $link -Force }
        New-Item -ItemType Junction -Path $link -Target $elsewhere | Out-Null
        $code = Run-Deploy $addons $work
        Check ($code -ne 0) "$($j.label): the deploy is refused (exit $code)"
        Check (Test-Path -LiteralPath (Join-Path $elsewhere "Victim.lua")) "$($j.label): the linked folder's file stays"
        Check (@(Get-ChildItem -LiteralPath $elsewhere -Force).Count -eq 1) "$($j.label): nothing is written into it"
        Check (-not (Test-Path -LiteralPath (Join-Path $addons "!Bugsy\$Toc"))) "$($j.label): nothing is deployed"
    }
} finally {
    # Only the folder this test made, under the temp folder.
    if ((Test-Path -LiteralPath $work) -and $work.StartsWith($temp, [StringComparison]::OrdinalIgnoreCase) -and
        (Split-Path -Leaf $work) -like "bugsy-deploy-*") {
        # the junctions first, as links (never through them), then the rest
        Get-ChildItem -LiteralPath $work -Recurse -Directory -Force |
            Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint } |
            Sort-Object { $_.FullName.Length } -Descending |
            ForEach-Object { [IO.Directory]::Delete($_.FullName) }
        Remove-Item -LiteralPath $work -Recurse -Force
    }
}

if ($failed -gt 0) { Write-Host "test_deploy: $failed failed" -ForegroundColor Red; exit 1 }
Write-Host "test_deploy: all passed"
exit 0
