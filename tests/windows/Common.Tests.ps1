# Tests for windows/lib/Common.psm1 — run with: Invoke-Pester tests/windows/Common.Tests.ps1
#
# NOTE: these are executed with pwsh (PowerShell 7) on macOS, since that's the
# only PowerShell available in this environment. They cover pure logic only
# (validation, string/template handling, ID derivation) — nothing that
# touches Windows-only APIs (Docker Desktop, Scheduled Tasks, WorkerW/user32).
# Those integration paths are documented as untested-on-real-Windows in the
# README; this suite is what actually ran and passed.

BeforeAll {
    Import-Module "$PSScriptRoot/../../windows/lib/Common.psm1" -Force
}

Describe "Test-PortFree" {
    It "reports free for an unused high port" {
        Test-PortFree -Port 58223 | Should -BeTrue
    }

    It "reports busy for a port with a live listener" {
        $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 58224)
        $listener.Start()
        try {
            Test-PortFree -Port 58224 | Should -BeFalse
        } finally {
            $listener.Stop()
        }
    }
}

Describe "Assert-RadiusMiles" {
    # Regression coverage for the 2026-07-03 incident: a 1.5mi radius
    # centered on an airport caught almost nothing but ground traffic once
    # hideOnGround filtered it out. Reject radii too small to be useful, and
    # anything past airplanes.live's 250nm point-query cap.

    It "accepts a sane radius" {
        { Assert-RadiusMiles -Miles 20 } | Should -Not -Throw
    }

    It "rejects a radius too small to show airborne traffic" {
        { Assert-RadiusMiles -Miles 1.5 } | Should -Throw "*too small*"
    }

    It "rejects non-numeric input" {
        { Assert-RadiusMiles -Miles "abc" } | Should -Throw
    }

    It "rejects a radius above the API's hard cap" {
        { Assert-RadiusMiles -Miles 500 } | Should -Throw "*250*"
    }
}

Describe "Assert-PollMs" {
    # Regression coverage for the 2026-07-03 rate-limit-ban incident: polling
    # airplanes.live every 1s (the app default) from an always-on background
    # service got the IP banned. Refuse a cadence faster than the documented
    # "polite hobby" ceiling.

    It "accepts a polite cadence" {
        { Assert-PollMs -Milliseconds 15000 } | Should -Not -Throw
    }

    It "rejects the aggressive 1-second app default" {
        { Assert-PollMs -Milliseconds 1000 } | Should -Throw "*rate limit*"
    }

    It "rejects non-numeric input" {
        { Assert-PollMs -Milliseconds "fast" } | Should -Throw
    }
}

Describe "Expand-Template" {
    It "substitutes all placeholders" {
        $tmpl = New-TemporaryFile
        $out = New-TemporaryFile
        Set-Content -Path $tmpl -Value "Hello {{NAME}}, port is {{PORT}}." -NoNewline
        Expand-Template -SourcePath $tmpl -DestPath $out -Values @{ NAME = "World"; PORT = "3000" }
        Get-Content -Path $out -Raw | Should -Be "Hello World, port is 3000."
    }

    It "throws if a placeholder is left unresolved" {
        $tmpl = New-TemporaryFile
        $out = New-TemporaryFile
        Set-Content -Path $tmpl -Value "Hello {{NAME}}, missing {{OTHER}}." -NoNewline
        { Expand-Template -SourcePath $tmpl -DestPath $out -Values @{ NAME = "World" } } | Should -Throw "*OTHER*"
    }
}

Describe "Get-InstallId" {
    # Regression coverage for the 2026-07-04 incident: the macOS installer
    # originally used fixed launchd labels, which collided with an unrelated
    # pre-existing setup on the same machine and silently overwrote it. Every
    # Scheduled Task name / mutex name must be namespaced by a stable ID
    # derived from the install dir so two installs (or an install alongside
    # something unrelated) can never collide.

    It "is stable for the same install dir" {
        (Get-InstallId -InstallDir "C:\x\skylight-a") | Should -Be (Get-InstallId -InstallDir "C:\x\skylight-a")
    }

    It "differs for different install dirs" {
        (Get-InstallId -InstallDir "C:\x\skylight-a") | Should -Not -Be (Get-InstallId -InstallDir "C:\x\skylight-b")
    }

    It "is short and task-name safe" {
        (Get-InstallId -InstallDir "C:\x\skylight-a") | Should -Match "^[a-f0-9]{8}$"
    }
}
