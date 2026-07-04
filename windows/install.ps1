#Requires -Version 5.1
<#
.SYNOPSIS
    Installs Skylight (https://github.com/cpaczek/skylight) as a live
    Windows desktop wallpaper: one Docker Compose stack (server, optional
    Cloudflare Tunnel) plus a reparented Edge "app mode" window, both kept
    running via Scheduled Tasks.

.DESCRIPTION
    NOT RUN ON PHYSICAL WINDOWS HARDWARE — see README.md's "Windows caveat"
    section. The pure validation/templating logic (windows/lib/Common.psm1)
    is unit-tested with Pester and passing; the Docker Desktop / Scheduled
    Task / WorkerW integration in this script has no equivalent to execute
    or verify outside real Windows. Please report back if anything needs
    adjusting.

.PARAMETER Lat / Lon / LocationName
    Your location. Both Lat and Lon must be given together. If omitted, the
    repo's default (San Francisco International) is kept.

.PARAMETER RadiusMiles
    Display radius in miles (default 20). See Assert-RadiusMiles for why a
    radius under 5mi is rejected.

.PARAMETER PollMs
    Airplanes.live poll interval in milliseconds (default 15000). See
    Assert-PollMs for why anything under 5000ms is rejected.

.PARAMETER Tunnel
    Also start a Cloudflare Quick Tunnel for a public URL.

.EXAMPLE
    .\install.ps1 -Lat 40.7128 -Lon -74.0060 -LocationName "New York" -Tunnel
#>
[CmdletBinding()]
param(
    [double]$Lat,
    [double]$Lon,
    [string]$LocationName,
    [double]$RadiusMiles = 20,
    [int]$PollMs = 15000,
    [int]$Port = 3000,
    [switch]$Tunnel,
    [string]$InstallDir = "$env:USERPROFILE\skylight-wallpaper",
    [string]$RepoUrl = "https://github.com/cpaczek/skylight.git"
)

$ErrorActionPreference = "Stop"
$scriptDir = $PSScriptRoot
Import-Module "$scriptDir\lib\Common.psm1" -Force

Write-Host "==> Validating settings"
Assert-RadiusMiles -Miles $RadiusMiles
Assert-PollMs -Milliseconds $PollMs
if (($Lat -and -not $Lon) -or ($Lon -and -not $Lat)) {
    throw "-Lat and -Lon must be given together"
}

Write-Host "==> Checking prerequisites"
foreach ($cmd in @("git", "docker")) {
    if (-not (Get-Command $cmd -ErrorAction SilentlyContinue)) {
        throw "missing required tool: $cmd. Install Docker Desktop (with WSL2 backend) from https://www.docker.com/products/docker-desktop/ and Git from https://git-scm.com/, then re-run."
    }
}
docker info *> $null
if ($LASTEXITCODE -ne 0) {
    throw "Docker daemon is not responding. Start Docker Desktop and re-run."
}

# Only check for a foreign port conflict on a fresh install. On a re-run,
# the port is expected to already be held by our own previous container —
# `docker compose up -d` below just recreates it in place. (This mirrors a
# bug the macOS installer hit and fixed: treating your own prior instance as
# "port taken by something else" on re-run.)
$composeFile = Join-Path $InstallDir "run\compose.yaml"
if (-not (Test-Path $composeFile) -and -not (Test-PortFree -Port $Port)) {
    throw "Port $Port is already in use by another process. Pick a free port with -Port, e.g.: .\install.ps1 -Port 3001"
}
Write-Host "    port $Port : ok"

Write-Host "==> Fetching Skylight source"
$srcDir = Join-Path $InstallDir "src"
New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
if (Test-Path (Join-Path $srcDir ".git")) {
    Push-Location $srcDir
    git pull --ff-only
    Pop-Location
} else {
    git clone --depth 1 $RepoUrl $srcDir
}

Write-Host "==> Configuring Docker Compose stack"
$runDir = Join-Path $InstallDir "run"
$logDir = Join-Path $InstallDir "logs"
New-Item -ItemType Directory -Force -Path $runDir, $logDir | Out-Null

Expand-Template -SourcePath "$scriptDir\..\shared\compose.yaml.template" -DestPath $composeFile -Values @{
    SKYLIGHT_SRC_DIR = $srcDir
    HOST_PORT        = $Port
    POLL_MS          = $PollMs
}

$profileArgs = @()
if ($Tunnel) { $profileArgs = @("--profile", "tunnel") }

Write-Host "==> Starting containers (first run builds the image, can take a few minutes)"
& docker compose -f $composeFile @profileArgs up -d --build
if ($LASTEXITCODE -ne 0) { throw "docker compose up failed" }

Write-Host "==> Waiting for the server to become healthy"
$healthUrl = "http://127.0.0.1:$Port/api/health"
$healthy = $false
for ($i = 0; $i -lt 60; $i++) {
    try {
        Invoke-WebRequest -Uri $healthUrl -TimeoutSec 2 -UseBasicParsing | Out-Null
        $healthy = $true
        break
    } catch {
        Start-Sleep -Seconds 3
    }
}
if (-not $healthy) {
    throw "server did not become healthy in time - check: docker compose -f $composeFile logs"
}
Write-Host "    healthy: $healthUrl"

Write-Host "==> Applying display configuration"
$config = @{ radiusMiles = $RadiusMiles }
if ($Lat) {
    $config.centerLat = $Lat
    $config.centerLon = $Lon
    if ($LocationName) { $config.locationName = $LocationName }
} else {
    Write-Host "    (no -Lat/-Lon given - leaving location at the repo default; re-run any time)"
}
Invoke-RestMethod -Uri "http://127.0.0.1:$Port/api/config" -Method Post -ContentType "application/json" -Body ($config | ConvertTo-Json) | Out-Null

if ($Tunnel) {
    Write-Host "==> Waiting for the Cloudflare Tunnel URL"
    for ($i = 0; $i -lt 20; $i++) {
        $logs = & docker compose -f $composeFile logs tunnel 2>$null
        $match = ($logs | Select-String -Pattern "https://[a-z0-9-]+\.trycloudflare\.com" -AllMatches).Matches | Select-Object -Last 1
        if ($match) { Write-Host "    public URL: $($match.Value)"; break }
        Start-Sleep -Seconds 3
    }
}

Write-Host "==> Installing Scheduled Tasks (auto-start at logon, auto-restart)"
$installId = Get-InstallId -InstallDir $InstallDir
$autostartTaskName = "SkylightWallpaperInstaller-Autostart-$installId"
$wallpaperTaskName = "SkylightWallpaperInstaller-Wallpaper-$installId"
$wallpaperScript = Join-Path $scriptDir "wallpaper\Set-BrowserWallpaper.ps1"

# Autostart: bring the compose stack up at logon. Docker Desktop itself
# should already be set to launch at startup (its own setting) — this task
# only (re)starts the containers once Docker is ready.
$autostartAction = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -WindowStyle Hidden -Command `"docker compose -f '$composeFile' $($profileArgs -join ' ') up -d`""
$autostartTrigger = New-ScheduledTaskTrigger -AtLogOn
$autostartTrigger.Delay = "PT20S"
Register-ScheduledTask -TaskName $autostartTaskName -Action $autostartAction -Trigger $autostartTrigger -Force | Out-Null

# Wallpaper: launch the reparented Edge window at logon, restart it if it
# ever exits (Settings -Restart on the task, checked every minute).
$wallpaperAction = New-ScheduledTaskAction -Execute "powershell.exe" -Argument "-NoProfile -WindowStyle Hidden -File `"$wallpaperScript`" -Url `"http://127.0.0.1:$Port/`""
$wallpaperTrigger = New-ScheduledTaskTrigger -AtLogOn
$wallpaperSettings = New-ScheduledTaskSettingsSet -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -ExecutionTimeLimit (New-TimeSpan -Days 0)
Register-ScheduledTask -TaskName $wallpaperTaskName -Action $wallpaperAction -Trigger $wallpaperTrigger -Settings $wallpaperSettings -Force | Out-Null

Start-ScheduledTask -TaskName $wallpaperTaskName

Write-Host ""
Write-Host "Done."
Write-Host "  Local display : http://127.0.0.1:$Port/"
Write-Host "  Control panel : http://127.0.0.1:$Port/control"
Write-Host "  Install dir   : $InstallDir"
Write-Host "  Change radius/location any time:"
Write-Host "    Invoke-RestMethod http://127.0.0.1:$Port/api/config -Method Post -ContentType application/json -Body '{\"radiusMiles\": 30}'"
Write-Host "  Uninstall:"
Write-Host "    .\uninstall.ps1 -InstallDir '$InstallDir'"
