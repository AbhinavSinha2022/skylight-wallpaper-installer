#!/usr/bin/env bats
# Tests for macos/lib/common.sh — run with: bats tests/macos/common.bats

setup() {
  load_path="$BATS_TEST_DIRNAME/../../macos/lib/common.sh"
  source "$load_path"
}

# --- is_port_free ---------------------------------------------------------

@test "is_port_free reports free for an unused high port" {
  run is_port_free 58123
  [ "$status" -eq 0 ]
}

@test "is_port_free reports busy for a port with a live listener" {
  # Start a tiny listener in the background on a fixed test port.
  nc -l 58124 &
  listener_pid=$!
  sleep 0.3
  run is_port_free 58124
  kill "$listener_pid" 2>/dev/null
  [ "$status" -eq 1 ]
}

# --- validate_radius_miles --------------------------------------------------
# Regression coverage for the 2026-07-03 incident: a 1.5mi radius centered on
# an airport caught almost nothing but ground traffic once hideOnGround
# filtered it out. Reject radii too small to be useful, and anything past
# the airplanes.live API's 250nm hard cap.

@test "validate_radius_miles accepts a sane radius" {
  run validate_radius_miles 20
  [ "$status" -eq 0 ]
}

@test "validate_radius_miles rejects a radius too small to show airborne traffic" {
  run validate_radius_miles 1.5
  [ "$status" -eq 1 ]
  [[ "$output" == *"too small"* ]]
}

@test "validate_radius_miles rejects non-numeric input" {
  run validate_radius_miles "abc"
  [ "$status" -eq 1 ]
}

@test "validate_radius_miles rejects radius above the API's hard cap" {
  run validate_radius_miles 500
  [ "$status" -eq 1 ]
  [[ "$output" == *"250"* ]]
}

# --- validate_poll_ms -------------------------------------------------------
# Regression coverage for the 2026-07-03 rate-limit-ban incident: polling
# airplanes.live every 1s (the app default) from two instances on one IP got
# the IP banned. Refuse to configure a cadence faster than the documented
# "polite hobby" ceiling.

@test "validate_poll_ms accepts a polite cadence" {
  run validate_poll_ms 15000
  [ "$status" -eq 0 ]
}

@test "validate_poll_ms rejects the aggressive 1-second app default" {
  run validate_poll_ms 1000
  [ "$status" -eq 1 ]
  [[ "$output" == *"rate limit"* ]]
}

@test "validate_poll_ms rejects non-numeric input" {
  run validate_poll_ms "fast"
  [ "$status" -eq 1 ]
}

# --- render_template ---------------------------------------------------------

@test "render_template substitutes all placeholders" {
  tmpl="$BATS_TEST_TMPDIR/in.txt"
  out="$BATS_TEST_TMPDIR/out.txt"
  printf 'Hello {{NAME}}, port is {{PORT}}.' > "$tmpl"
  render_template "$tmpl" "$out" NAME=World PORT=3000
  run cat "$out"
  [ "$output" = "Hello World, port is 3000." ]
}

# --- compute_install_id -----------------------------------------------------
# Regression coverage for a 2026-07-04 incident: this installer originally
# used fixed launchd labels ("com.skylight.autostart"/"...wallpaper"), which
# collided with an unrelated pre-existing production setup on the same
# machine and silently overwrote + deleted its launchd agents. Every label
# must be namespaced by a stable ID derived from the install dir so two
# different installs (or an install alongside something unrelated) can never
# collide.

@test "compute_install_id is stable for the same install dir" {
  run compute_install_id "/Users/x/skylight-a"
  first="$output"
  run compute_install_id "/Users/x/skylight-a"
  [ "$output" = "$first" ]
}

@test "compute_install_id differs for different install dirs" {
  run compute_install_id "/Users/x/skylight-a"
  a="$output"
  run compute_install_id "/Users/x/skylight-b"
  [ "$output" != "$a" ]
}

@test "compute_install_id is short and shell/plist-label safe" {
  run compute_install_id "/Users/x/skylight-a"
  [[ "$output" =~ ^[a-f0-9]{8}$ ]]
}

@test "render_template fails if a placeholder is left unresolved" {
  tmpl="$BATS_TEST_TMPDIR/in2.txt"
  out="$BATS_TEST_TMPDIR/out2.txt"
  printf 'Hello {{NAME}}, missing {{OTHER}}.' > "$tmpl"
  run render_template "$tmpl" "$out" NAME=World
  [ "$status" -eq 1 ]
  [[ "$output" == *"OTHER"* ]]
}
