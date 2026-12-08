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

    # The probe through ForeverProbe's deploy -Module (#41): the host, then BugsyProbe, checked,
    # its TOC stamped, a file its TOC doesn't list removed. Needs the ForeverProbe checkout.
    $fp = if ($env:FOREVERPROBE) { $env:FOREVERPROBE } else { Join-Path (Split-Path -Parent $RepoRoot) "ForeverProbe" }
    if (Test-Path -LiteralPath (Join-Path $fp "Tools\deploy.ps1")) {
        $addons = Join-Path $work "probe\AddOns"
        New-Item -ItemType Directory -Force -Path (Join-Path $addons "BugsyProbe") | Out-Null
        Set-Content -LiteralPath (Join-Path $addons "BugsyProbe\Stale.lua") -Value "stale"
        $saved = $env:FOREVERPROBE
        $env:FOREVERPROBE = $fp
        try { & pwsh -NoProfile -File $Deploy -AddOnsPath $addons -ProbeOnly *> $null; $code = $LASTEXITCODE }
        finally { $env:FOREVERPROBE = $saved }
        Check ($code -eq 0) "probe: -ProbeOnly succeeds (exit $code)"
        Check (Test-Path -LiteralPath (Join-Path $addons "ForeverProbe\ForeverProbe.toc")) "probe: the host is deployed first"
        $probeToc = Join-Path $RepoRoot "Tools\BugsyProbe\BugsyProbe.toc"
        $listed = @(Get-Content -LiteralPath $probeToc | ForEach-Object { $_.Trim() } |
            Where-Object { $_ -ne "" -and $_ -notmatch "^#" })
        $missing = @($listed | Where-Object {
            $to = Join-Path $addons "BugsyProbe\$_"
            -not (Test-Path -LiteralPath $to) -or
                (Get-FileHash -LiteralPath $to).Hash -ne (Get-FileHash -LiteralPath (Join-Path $RepoRoot "Tools\BugsyProbe\$_")).Hash
        })
        Check ($listed.Count -gt 0 -and $missing.Count -eq 0) "probe: the $($listed.Count) files its TOC lists, as in the repo$(if ($missing.Count) { ': missing or different ' + ($missing -join ', ') })"
        $copiedToc = Join-Path $addons "BugsyProbe\BugsyProbe.toc"
        Check ((Test-Path -LiteralPath $copiedToc) -and (Select-String -LiteralPath $copiedToc -Pattern "^## X-FP-Commit: " -Quiet)) "probe: its TOC is stamped by ForeverProbe's deploy (## X-FP-Commit)"
        Check (-not (Test-Path -LiteralPath (Join-Path $addons "BugsyProbe\Stale.lua"))) "probe: a file its TOC doesn't list is removed"
        Check (-not (Test-Path -LiteralPath (Join-Path $addons "!Bugsy"))) "probe: -ProbeOnly leaves !Bugsy alone"

        $none = Join-Path $work "noprobe\AddOns"
        New-Item -ItemType Directory -Force -Path $none | Out-Null
        $env:FOREVERPROBE = Join-Path $work "NoForeverProbe"
        try { & pwsh -NoProfile -File $Deploy -AddOnsPath $none -ProbeOnly *> $null; $code = $LASTEXITCODE }
        finally { $env:FOREVERPROBE = $saved }
        Check ($code -ne 0) "probe: no ForeverProbe checkout is refused (exit $code)"
        Check (@(Get-ChildItem -LiteralPath $none -Force).Count -eq 0) "probe: and nothing is written"

        # ForeverProbe's deploy refusing the module (a fake checkout whose deploy exits 3):
        # Bugsy's deploy fails too, and -Probe stops before saying it's done.
        $fake = Join-Path $work "FakeForeverProbe"
        New-Item -ItemType Directory -Force -Path (Join-Path $fake "Tools") | Out-Null
        Set-Content -LiteralPath (Join-Path $fake "Tools\deploy.ps1") -Value 'param([string]$AddOnsPath, [string]$Module); Write-Host "module refused"; exit 3'
        $env:FOREVERPROBE = $fake
        try { $out = & pwsh -NoProfile -File $Deploy -AddOnsPath $none -ProbeOnly 2>&1 | Out-String; $code = $LASTEXITCODE }
        finally { $env:FOREVERPROBE = $saved }
        Check ($out -match "module refused") "probe: ForeverProbe's deploy ran"
        Check ($code -ne 0) "probe: a module ForeverProbe's deploy refuses fails the deploy (exit $code)"
        Check ($out -notmatch "/reload is enough") "probe: and it doesn't say /reload"

        # A relative FOREVERPROBE after a Set-Location in the same session (Codex on #81): the
        # session's location and the process's folder differ, and the path is read against the
        # session's, for the check and for the call alike.
        $relBase = Join-Path $work "rel-fp\here"
        $relAddons = Join-Path $work "rel-fp\AddOns"
        $procDir = Join-Path $work "rel-fp\process\at\another\depth"   # so the relative path misses from here
        New-Item -ItemType Directory -Force -Path $relBase, $relAddons, $procDir | Out-Null
        $rel = [IO.Path]::GetRelativePath($relBase, (Resolve-Path -LiteralPath $fp).ProviderPath)
        $env:FOREVERPROBE = $rel
        Push-Location -LiteralPath $procDir    # the child process starts here
        try {
            $out = & pwsh -NoProfile -Command "Set-Location -LiteralPath '$relBase'; & '$Deploy' -AddOnsPath '$relAddons' -ProbeOnly; exit `$LASTEXITCODE" 2>&1 | Out-String
            $code = $LASTEXITCODE
        } finally { Pop-Location; $env:FOREVERPROBE = $saved }
        Check ($code -eq 0) "probe: a relative FOREVERPROBE after Set-Location deploys (exit $code)$(if ($code) { ': ' + ($out.Trim() -split "`n" | Select-Object -Last 1) })"
        Check (Test-Path -LiteralPath (Join-Path $relAddons "BugsyProbe\BugsyProbe.toc")) "probe: and BugsyProbe is there"

        # A checkout from before -Module (Codex on #81): its deploy would take -Module as a
        # stray argument, deploy the host only and exit 0. Refused before it runs.
        $old = Join-Path $work "OldForeverProbe"
        New-Item -ItemType Directory -Force -Path (Join-Path $old "Tools") | Out-Null
        Set-Content -LiteralPath (Join-Path $old "Tools\deploy.ps1") -Value 'param([string]$AddOnsPath); New-Item -ItemType Directory -Force -Path (Join-Path $AddOnsPath "ForeverProbe") | Out-Null; exit 0'
        $env:FOREVERPROBE = $old
        try { $out = & pwsh -NoProfile -File $Deploy -AddOnsPath $none -ProbeOnly 2>&1 | Out-String; $code = $LASTEXITCODE }
        finally { $env:FOREVERPROBE = $saved }
        Check ($code -ne 0) "probe: a ForeverProbe without deploy -Module is refused (exit $code)"
        Check ($out -match "no deploy -Module: update it") "probe: and it says to update ForeverProbe"
        Check (@(Get-ChildItem -LiteralPath $none -Force).Count -eq 0) "probe: and its deploy never ran (nothing written)"

        # A junction at BugsyProbe or ForeverProbe, or inside BugsyProbe: ForeverProbe's deploy
        # sweeps those folders after copying, so it would delete the linked folder's files
        # (Codex on #81). Refused before anything is written.
        $env:FOREVERPROBE = $fp
        foreach ($j in @(@{ label = "a junction at BugsyProbe"; link = "BugsyProbe" },
                         @{ label = "a junction inside BugsyProbe"; link = "BugsyProbe\Sub" },
                         @{ label = "a junction at ForeverProbe"; link = "ForeverProbe" })) {
            $base = Join-Path $work ("probejunction-" + [guid]::NewGuid().ToString("N").Substring(0, 6))
            $addons = Join-Path $base "AddOns"
            $elsewhere = Join-Path $base "Elsewhere"
            New-Item -ItemType Directory -Force -Path $elsewhere, (Join-Path $addons "BugsyProbe") | Out-Null
            Set-Content -LiteralPath (Join-Path $elsewhere "Victim.lua") -Value "not the probe's"
            $link = Join-Path $addons $j.link
            if (Test-Path -LiteralPath $link) { Remove-Item -LiteralPath $link -Force }
            New-Item -ItemType Junction -Path $link -Target $elsewhere | Out-Null
            try { & pwsh -NoProfile -File $Deploy -AddOnsPath $addons -ProbeOnly *> $null; $code = $LASTEXITCODE }
            finally { $env:FOREVERPROBE = $fp }
            Check ($code -ne 0) "probe: $($j.label) is refused (exit $code)"
            Check (Test-Path -LiteralPath (Join-Path $elsewhere "Victim.lua")) "probe: $($j.label): the linked folder's file stays"
            Check (@(Get-ChildItem -LiteralPath $elsewhere -Force).Count -eq 1) "probe: $($j.label): nothing is written into it"
            Check (-not (Test-Path -LiteralPath (Join-Path $addons "ForeverProbe\ForeverProbe.toc"))) "probe: $($j.label): nothing is deployed"
        }
        $env:FOREVERPROBE = $saved
    } else {
        Write-Host "  skip the probe deploy: no ForeverProbe checkout at $fp"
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
