#Requires -Version 5.1
<#
.SYNOPSIS
    Reverses install.ps1: removes the Scheduled Tasks, stops the reparented
    wallpaper browser, tears down the Docker Compose stack, and (optionally)
    deletes the install directory.

.DESCRIPTION
    NOT RUN ON PHYSICAL WINDOWS HARDWARE — see README.md's "Windows caveat".

.PARAMETER Purge
    Also delete the cloned source, logs, and the dedicated Edge profile
    (default: keep them, only remove the running services/tasks).
#>
[CmdletBinding()]
param(
    [string]$InstallDir = "$env:USERPROFILE\skylight-wallpaper",
    [switch]$Purge
)

$ErrorActionPreference = "Stop"
$scriptDir = $PSScriptRoot
Import-Module "$scriptDir\lib\Common.psm1" -Force

$installId = Get-InstallId -InstallDir $InstallDir
$autostartTaskName = "SkylightWallpaperInstaller-Autostart-$installId"
$wallpaperTaskName = "SkylightWallpaperInstaller-Wallpaper-$installId"

Write-Host "==> Removing Scheduled Tasks"
foreach ($name in @($autostartTaskName, $wallpaperTaskName)) {
    Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue | Unregister-ScheduledTask -Confirm:$false
}

Write-Host "==> Stopping this install's wallpaper browser (only — not your normal Edge windows)"
# Scoped by this install's dedicated --user-data-dir, not by process name:
# a bare "Stop-Process -Name msedge" would also close the user's regular
# Edge windows. Mirrors a bug the macOS installer hit and fixed with a
# similarly-scoped `pkill` pattern.
$profileDir = Join-Path $env:LOCALAPPDATA "SkylightWallpaper\edge-profile"
Get-CimInstance Win32_Process -Filter "Name = 'msedge.exe'" |
    Where-Object { $_.CommandLine -and $_.CommandLine.Contains($profileDir) } |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Get-Process -Name "powershell" -ErrorAction SilentlyContinue |
    Where-Object { (Get-CimInstance Win32_Process -Filter "ProcessId = $($_.Id)").CommandLine -like "*Set-BrowserWallpaper.ps1*" } |
    Stop-Process -Force -ErrorAction SilentlyContinue

$composeFile = Join-Path $InstallDir "run\compose.yaml"
if (Test-Path $composeFile) {
    Write-Host "==> Tearing down Docker Compose stack"
    & docker compose -f $composeFile down -v
}

if ($Purge) {
    Write-Host "==> Removing $InstallDir and the dedicated Edge profile"
    Remove-Item -Recurse -Force -Path $InstallDir -ErrorAction SilentlyContinue
    Remove-Item -Recurse -Force -Path $profileDir -ErrorAction SilentlyContinue
} else {
    Write-Host "    (kept $InstallDir - pass -Purge to delete the cloned source, logs, and Edge profile too)"
}

Write-Host "Done. Your desktop wallpaper picture, normal Edge windows, and any other services were never touched."
