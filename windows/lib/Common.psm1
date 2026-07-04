# Shared helpers for windows/install.ps1 and windows/uninstall.ps1.

function Test-PortFree {
    <#
    .SYNOPSIS
        Returns $true if nothing is listening on the given TCP port.
    .DESCRIPTION
        Attempts to bind a loopback listener rather than using
        Get-NetTCPConnection: that cmdlet is Windows-only (untestable here)
        and can require elevated rights for some ports. A bind attempt via
        .NET works identically on Windows and everywhere else PowerShell
        runs, so this is what the test suite actually exercises.
    #>
    param([Parameter(Mandatory)][int]$Port)
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $Port)
    try {
        $listener.Start()
        $true
    } catch {
        $false
    } finally {
        $listener.Stop()
    }
}

function Assert-RadiusMiles {
    <#
    .SYNOPSIS
        Validates a display radius in miles.
    .DESCRIPTION
        Encodes the 2026-07-03 incident: a radius small enough to sit
        entirely inside an airport's ground footprint shows nothing once
        hideOnGround filters out taxiing/parked aircraft. Also enforces
        airplanes.live's 250nm point-query cap (converted to miles) as an
        upper bound.
    #>
    param([Parameter(Mandatory)]$Miles)
    $value = 0.0
    if (-not [double]::TryParse([string]$Miles, [ref]$value)) {
        throw "radius must be a number, got: $Miles"
    }
    if ($value -lt 5) {
        throw "radius ${value}mi is too small - it will mostly catch ground traffic and hideOnGround will filter it out; use at least 5 miles"
    }
    if ($value -gt 287) {
        throw "radius ${value}mi exceeds airplanes.live's 250nm point-query cap (~287mi)"
    }
}

function Assert-PollMs {
    <#
    .SYNOPSIS
        Validates an airplanes.live poll interval in milliseconds.
    .DESCRIPTION
        Encodes the 2026-07-03 rate-limit-ban incident: polling
        airplanes.live every 1s (the app's own default) from an always-on
        background service is enough to get the source IP banned. Requires
        a politer cadence.
    #>
    param([Parameter(Mandatory)]$Milliseconds)
    $value = 0
    if (-not [int]::TryParse([string]$Milliseconds, [ref]$value)) {
        throw "poll interval must be an integer number of milliseconds, got: $Milliseconds"
    }
    if ($value -lt 5000) {
        throw "poll interval ${value}ms is fast enough to trip airplanes.live's rate limit when run 24/7 - use at least 5000ms"
    }
}

function Expand-Template {
    <#
    .SYNOPSIS
        Copies SourcePath to DestPath, replacing every {{KEY}} with the
        matching value from the Values hashtable. Throws if any {{...}}
        placeholder survives the substitution.
    #>
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$DestPath,
        [Parameter(Mandatory)][hashtable]$Values
    )
    $content = Get-Content -Path $SourcePath -Raw
    foreach ($key in $Values.Keys) {
        $content = $content.Replace("{{$key}}", [string]$Values[$key])
    }
    $leftover = [regex]::Matches($content, '\{\{[A-Z_]+\}\}') | ForEach-Object { $_.Value } | Select-Object -Unique
    if ($leftover) {
        throw "unresolved placeholder(s) in $(Split-Path -Leaf $SourcePath): $($leftover -join ' ')"
    }
    Set-Content -Path $DestPath -Value $content -NoNewline
}

function Get-InstallId {
    <#
    .SYNOPSIS
        Short, stable, name-safe ID derived from an install dir's path.
    .DESCRIPTION
        Used to namespace Scheduled Task names per install so two different
        installs (or an install alongside an unrelated pre-existing task)
        never collide — see the 2026-07-04 incident in Common.Tests.ps1.
    #>
    param([Parameter(Mandatory)][string]$InstallDir)
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($InstallDir)
    $hash = [System.Security.Cryptography.SHA256]::Create().ComputeHash($bytes)
    -join ($hash[0..3] | ForEach-Object { $_.ToString("x2") })
}

Export-ModuleMember -Function Test-PortFree, Assert-RadiusMiles, Assert-PollMs, Expand-Template, Get-InstallId
