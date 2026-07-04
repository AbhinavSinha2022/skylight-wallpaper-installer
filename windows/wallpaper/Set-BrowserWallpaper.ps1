#Requires -Version 5.1
<#
.SYNOPSIS
    Renders a URL as a live Windows desktop wallpaper by reparenting a
    borderless Edge "app mode" window into the desktop's WorkerW layer —
    the same technique used by third-party wallpaper engines. Sits above
    the system wallpaper image, below desktop icons and all normal windows.

.DESCRIPTION
    NOT RUN ON PHYSICAL WINDOWS HARDWARE. Written carefully, and its pure
    logic (in windows/lib/Common.psm1) is unit-tested and passing, but this
    script itself uses Windows-only APIs (Progman/WorkerW, SetParent,
    Register-ScheduledTask) that have no equivalent to run or verify on
    macOS. Please report back if anything here needs adjusting.

.PARAMETER Url
    The Skylight URL to display (default: http://localhost:3000/).

.PARAMETER BrowserPath
    Path to msedge.exe. Auto-detected if not given.
#>
param(
    [string]$Url = "http://localhost:3000/",
    [string]$BrowserPath
)

$ErrorActionPreference = "Stop"

if (-not $BrowserPath) {
    $candidates = @(
        "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
        "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe"
    )
    $BrowserPath = $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $BrowserPath) {
        throw "Could not find msedge.exe. Pass -BrowserPath explicitly."
    }
}

# A dedicated profile dir keeps this instance isolated from the user's normal
# Edge profile/history/extensions, and gives it a stable, greppable
# --user-data-dir we can use to positively identify "our" browser process
# later (rather than matching on window title, which the page can change).
$profileDir = Join-Path $env:LOCALAPPDATA "SkylightWallpaper\edge-profile"
New-Item -ItemType Directory -Force -Path $profileDir | Out-Null

Add-Type @"
using System;
using System.Runtime.InteropServices;

public class WallpaperNative {
    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [DllImport("user32.dll")] public static extern IntPtr FindWindow(string lpClassName, string lpWindowName);
    [DllImport("user32.dll")] public static extern IntPtr FindWindowEx(IntPtr hwndParent, IntPtr hwndChildAfter, string lpszClass, string lpszWindow);
    [DllImport("user32.dll")] public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam, uint fuFlags, uint uTimeout, out IntPtr lpdwResult);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
    [DllImport("user32.dll")] public static extern IntPtr SetParent(IntPtr hWndChild, IntPtr hWndNewParent);
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll")] public static extern int SetWindowLong(IntPtr hWnd, int nIndex, int dwNewLong);
    [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr hWnd, int X, int Y, int nWidth, int nHeight, bool bRepaint);
    [DllImport("user32.dll")] public static extern bool GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);

    public const int GWL_STYLE = -16;
    public const int WS_CHILD = 0x40000000;
    public const int WS_CAPTION = 0x00C00000;
    public const int WS_THICKFRAME = 0x00040000;
    public const uint SMTO_NORMAL = 0x0;
}
"@

function Get-WorkerWHandle {
    # The undocumented "spawn a WorkerW" trick: ask Progman to create one via
    # message 0x052C, then find the WorkerW that is a *sibling* of the
    # WorkerW hosting SHELLDLL_DefView (the icon layer) — that sibling sits
    # directly behind the icons and above the wallpaper, which is exactly
    # where we want our content.
    $progman = [WallpaperNative]::FindWindow("Progman", $null)
    $result = [IntPtr]::Zero
    [WallpaperNative]::SendMessageTimeout($progman, 0x052C, [IntPtr]::Zero, [IntPtr]::Zero, [WallpaperNative]::SMTO_NORMAL, 1000, [ref]$result) | Out-Null

    $workerW = [IntPtr]::Zero
    $callback = {
        param($hWnd, $lParam)
        $shellView = [WallpaperNative]::FindWindowEx($hWnd, [IntPtr]::Zero, "SHELLDLL_DefView", $null)
        if ($shellView -ne [IntPtr]::Zero) {
            $script:workerW = [WallpaperNative]::FindWindowEx([IntPtr]::Zero, $hWnd, "WorkerW", $null)
        }
        return $true
    }
    [WallpaperNative]::EnumWindows($callback, [IntPtr]::Zero) | Out-Null
    return $script:workerW
}

function Find-BrowserWindow([int]$ProcessId) {
    $found = [IntPtr]::Zero
    $callback = {
        param($hWnd, $lParam)
        $pid_ = 0
        [WallpaperNative]::GetWindowThreadProcessId($hWnd, [ref]$pid_) | Out-Null
        if ($pid_ -eq $ProcessId -and [WallpaperNative]::IsWindowVisible($hWnd)) {
            $script:found = $hWnd
            return $false
        }
        return $true
    }
    [WallpaperNative]::EnumWindows($callback, [IntPtr]::Zero) | Out-Null
    return $script:found
}

# --- launch -------------------------------------------------------------
$proc = Start-Process -FilePath $BrowserPath -PassThru -ArgumentList @(
    "--app=$Url",
    "--user-data-dir=$profileDir",
    "--no-first-run",
    "--no-default-browser-check",
    "--disable-features=TranslateUI"
)

# The renderer/window takes a moment to appear; poll rather than fixed-sleep.
$hWnd = [IntPtr]::Zero
for ($i = 0; $i -lt 30; $i++) {
    Start-Sleep -Milliseconds 500
    $hWnd = Find-BrowserWindow -ProcessId $proc.Id
    if ($hWnd -ne [IntPtr]::Zero) { break }
}
if ($hWnd -eq [IntPtr]::Zero) {
    throw "Edge app window never appeared for PID $($proc.Id)"
}

$workerW = Get-WorkerWHandle
if ($workerW -eq [IntPtr]::Zero) {
    throw "Could not obtain a WorkerW handle from Progman"
}

[WallpaperNative]::SetParent($hWnd, $workerW) | Out-Null

# Strip title bar/resize border now that it's embedded, and size it to the
# full virtual screen (spans all monitors as one bounding rectangle).
$style = [WallpaperNative]::GetWindowLong($hWnd, [WallpaperNative]::GWL_STYLE)
$style = $style -band (-bnot [WallpaperNative]::WS_CAPTION) -band (-bnot [WallpaperNative]::WS_THICKFRAME)
[WallpaperNative]::SetWindowLong($hWnd, [WallpaperNative]::GWL_STYLE, $style) | Out-Null

Add-Type -AssemblyName System.Windows.Forms
$vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
[WallpaperNative]::MoveWindow($hWnd, $vs.X, $vs.Y, $vs.Width, $vs.Height, $true) | Out-Null

Write-Host "Skylight wallpaper attached (PID $($proc.Id), spanning $($vs.Width)x$($vs.Height))."

# ponytail: Explorer restarts (crash, "Restart Explorer" from Task Manager,
# a shell extension reload) recreate Progman/WorkerW and silently detach our
# reparented window behind nothing. Re-assert parentage on a slow poll
# instead of subscribing to shell-restart events — cheap, self-healing,
# and simple; upgrade path is a WM_SHELLHOOKMESSAGE / TaskbarCreated listener
# if this loop ever proves too slow to react.
while ($true) {
    Start-Sleep -Seconds 30
    if ($proc.HasExited) { break }
    $currentWorkerW = Get-WorkerWHandle
    if ($currentWorkerW -ne [IntPtr]::Zero -and $currentWorkerW -ne $workerW) {
        [WallpaperNative]::SetParent($hWnd, $currentWorkerW) | Out-Null
        [WallpaperNative]::MoveWindow($hWnd, $vs.X, $vs.Y, $vs.Width, $vs.Height, $true) | Out-Null
        $workerW = $currentWorkerW
    }
}
