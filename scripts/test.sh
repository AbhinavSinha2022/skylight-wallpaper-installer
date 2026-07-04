#!/usr/bin/env bash
# Runs both test suites. Requires: bats-core, pwsh + Pester (brew install
# bats-core powershell; pwsh -Command "Install-Module Pester -Force -Scope CurrentUser").
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

echo "==> macOS (bats)"
bats tests/macos/*.bats

echo "==> Windows logic (Pester, via pwsh — Docker/Scheduled Task/WorkerW integration is untested here, see README)"
pwsh -NoProfile -Command "Invoke-Pester -Path tests/windows -CI"
