#!/usr/bin/env bash
# End-to-end checks of the Linux native adapters against real services in a
# disposable session: a private D-Bus session bus, an unlocked GNOME Keyring,
# PipeWire with pipewire-pulse and a test tone, Xvfb with Openbox and a Zenity
# text field, and a fake XDG desktop portal (scripts/linux/linux-fake-portal.py).
#
#   scripts/linux/linux-integration-checks.sh [path/to/SpeakLinux]
#
# Needs: dbus, gnome-keyring, pipewire, pipewire-pulse, wireplumber,
# pulseaudio-utils, xvfb, openbox, zenity, xdotool, python3-gi.
# What this cannot prove (consent dialogs, compositor indicators, real
# Wayland key delivery) is listed in Docs/linux-development.md.
set -euo pipefail

repo="$(cd "$(dirname "$0")/../.." && pwd)"
binary="${1:-}"
if [ -z "$binary" ]; then
    binary="$(SPEAK_LINUX_TARGET=1 swift build --package-path "$repo" --show-bin-path)/SpeakLinux"
fi
binary="$(cd "$(dirname "$binary")" && pwd)/$(basename "$binary")"
python="${PYTHON:-python3}"

if [ -z "${JSTI_INTEGRATION_INNER:-}" ]; then
    export JSTI_INTEGRATION_INNER=1
    exec dbus-run-session -- "$0" "$binary"
fi

work="$(mktemp -d)"
export XDG_RUNTIME_DIR="$work/runtime" HOME="$work/home" XDG_DATA_HOME="$work/data"
mkdir -p "$XDG_RUNTIME_DIR" "$HOME" "$XDG_DATA_HOME"
chmod 700 "$XDG_RUNTIME_DIR"
pids=()
cleanup() {
    for pid in "${pids[@]}"; do kill "$pid" 2>/dev/null || true; done
    wait 2>/dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT

step() { printf '\n== %s\n' "$1"; }

step "selected-text speech (isolated AT-SPI protocol, no desktop field or provider)"
for shape in event application unsupported; do
    dbus-run-session -- bash "$repo/scripts/linux/linux-atspi-selection-checks.sh" "$binary" "$python" "$shape"
done

step "keyring (gnome-keyring, Secret Service)"
printf 'integration' | gnome-keyring-daemon --unlock --components=secrets >/dev/null
"$binary" --integration-test keyring

step "capture (PipeWire through libpulse)"
export PULSE_SERVER="unix:$XDG_RUNTIME_DIR/pulse/native"
pipewire >"$work/pipewire.log" 2>&1 & pids+=($!)
sleep 0.5
wireplumber >"$work/wireplumber.log" 2>&1 & pids+=($!)
pipewire-pulse >"$work/pipewire-pulse.log" 2>&1 & pulse=$!; pids+=("$pulse")
for _ in $(seq 1 100); do pactl info >/dev/null 2>&1 && break; sleep 0.1; done
pactl load-module module-null-sink sink_name=jsti_test >/dev/null
# WirePlumber may still be publishing the new sink's policy metadata.
select_test_sink() {
    for _ in $(seq 1 50); do
        if pactl set-default-sink jsti_test 2>/dev/null && [ "$(pactl get-default-sink)" = jsti_test ]; then
            return 0
        fi
        sleep 0.1
    done
    echo "PipeWire did not select the isolated output sink" >&2
    return 1
}
select_test_sink
step "recording feedback (all profiles, dedicated warmed libpulse channel)"
PULSE_SINK=jsti_test "$binary" --recording-feedback-self-test
"$python" - "$work/tone.raw" <<'PY'
import math, struct, sys
with open(sys.argv[1], "wb") as tone:
    tone.write(b"".join(struct.pack("<h", int(12000 * math.sin(2 * math.pi * 440 * n / 16000)))
                        for n in range(16000 * 20)))
PY
pacat --playback --device=jsti_test --format=s16le --rate=16000 --channels=1 "$work/tone.raw" & tone=$!
tone_index=${#pids[@]}
pids+=("$tone")
sleep 0.5
if ! JSTI_TEST_SOURCE=@DEFAULT_MONITOR@ "$binary" --integration-test capture; then
    pactl info || true
    pactl list short sinks || true
    pactl list short sources || true
    tail -n 40 "$work/pipewire.log" "$work/wireplumber.log" "$work/pipewire-pulse.log" >&2 || true
    exit 1
fi

step "mixed capture (440 Hz default output and 880 Hz synthetic microphone)"
mic_module=$(pactl load-module module-null-sink sink_name=jsti_test_microphone)
select_test_sink
"$python" - "$work/mic.raw" <<'TONE'
import math, struct, sys
with open(sys.argv[1], "wb") as out:
    out.write(b"".join(struct.pack("<h", int(7000 * math.sin(2 * math.pi * 880 * n / 16000)))
                       for n in range(16000 * 6)))
TONE
pacat --playback --device=jsti_test_microphone --format=s16le --rate=16000 --channels=1 "$work/mic.raw" &
mic_tone=$!
pids+=("$mic_tone")
sleep 0.5
JSTI_TEST_MICROPHONE=jsti_test_microphone.monitor "$binary" --integration-test mixed-capture
wait "$mic_tone"
unset 'pids[-1]'
pactl unload-module "$mic_module"

step "portals (fake GlobalShortcuts, RemoteDesktop, Clipboard and Background)"
"$python" "$repo/scripts/linux/linux-fake-portal.py" "$work/portal.json" >"$work/portal.out" 2>&1 & pids+=($!)
for _ in $(seq 1 100); do grep -q "fake portal ready" "$work/portal.out" 2>/dev/null && break; sleep 0.1; done
"$binary" --integration-test portal
"$python" - "$work/portal.json" <<'PY'
import json, sys
log = json.load(open(sys.argv[1]))
assert not log["errors"], log["errors"]
assert log["restore_tokens"] == ["", "fake-restore-token-1"], log["restore_tokens"]
assert [s["text"] for s in log["selections"]] == ["Portal dictation ✓", "Second"], log["selections"]
ctrl, shift, v = 0xFFE3, 0xFFE1, 0x76
assert log["keysyms"] == [[ctrl, 1], [v, 1], [v, 0], [ctrl, 0],
                          [ctrl, 1], [shift, 1], [v, 1], [v, 0], [shift, 0], [ctrl, 0]], log["keysyms"]
assert log["calls"].count("Session.Close") >= 3, log["calls"]
command = ["justspeaktoit", "--background"]
assert log["background"] == [
    {"reason": "Start Just Speak to It minimised when you sign in.", "autostart": autostart,
     "commandline": command, "dbus-activatable": False} for autostart in (True, False, True)], log["background"]
print("Fake portal saw the expected sessions, restore tokens, selections, keysyms and login-item requests.")
PY

step "X11 paste (Xvfb, Openbox, Zenity)"
display=":$((80 + RANDOM % 9))"
Xvfb "$display" -screen 0 1280x1024x24 -nolisten tcp >/dev/null 2>&1 &
xvfb=$!
pids+=("$xvfb")
for _ in $(seq 1 50); do [ -e "/tmp/.X11-unix/X${display#:}" ] && break; sleep 0.1; done
# The host may be Wayland; this section deliberately tests a private X11 session.
unset WAYLAND_DISPLAY
export XDG_SESSION_TYPE=x11 DISPLAY="$display" GDK_BACKEND=x11 GSK_RENDERER=cairo GTK_A11Y=none NO_AT_BRIDGE=1 LANG=C.UTF-8 LC_ALL=C.UTF-8
openbox >/dev/null 2>&1 & pids+=($!)
sleep 0.5
step "X11 additional dictation keys (overlap and removal)"
wait_for_grab() {
    for _ in $(seq 1 150); do [ -e "$1" ] && return 0; sleep 0.05; done
    echo "The X11 listener never delivered $1." >&2
    return 1
}
JSTI_TEST_READY_FILE="$work/grab-ready" timeout 40 "$binary" --integration-test x11-hotkey & grab=$!
wait_for_grab "$work/grab-ready"
xdotool keydown ctrl keydown alt keydown space keydown j keyup space
: >"$work/grab-ready.held"
wait_for_grab "$work/grab-ready.ack"
xdotool keyup j keyup alt keyup ctrl
sleep 0.1
xdotool key ctrl+alt+j
wait_for_grab "$work/grab-ready.removed"
xdotool key ctrl+alt+j ctrl+alt+space
wait "$grab"

step "X11 shortcut transfer (swap additional dictation and global action keys on import)"
timeout 40 "$binary" --integration-test x11-hotkey-transfer

step "X11 shortcut lock states (extra Shift refused, CapsLock/NumLock preserved)"
JSTI_TEST_READY_FILE="$work/lock-ready" timeout 150 "$binary" --integration-test x11-hotkey-locks & lock_grab=$!
lock_grab_index=${#pids[@]}
pids+=("$lock_grab")
for _ in $(seq 1 200); do [ -e "$work/lock-ready" ] && break; sleep 0.05; done
[ -e "$work/lock-ready" ] || { echo "The X11 lock-state listener never became ready." >&2; exit 1; }
lock_phase() {
    local phase="$1"
    shift
    xdotool key "$@"
    : >"$work/lock-ready.phase-$phase"
    for _ in $(seq 1 300); do
        [ -e "$work/lock-ready.ack-$phase" ] && return 0
        kill -0 "$lock_grab" 2>/dev/null || break
        sleep 0.05
    done
    echo "X11 lock-state phase $phase was not acknowledged." >&2
    return 1
}
# Fresh private Xvfb starts with locks off; every phase waits for its exact
# callback prefix, so a false activation cannot offset a missing lock variant.
lock_phase 0 ctrl+alt+shift+space
lock_phase 1 ctrl+alt+space
lock_phase 2 Caps_Lock ctrl+alt+space
lock_phase 3 Num_Lock ctrl+alt+space
lock_phase 4 Caps_Lock ctrl+alt+space
lock_phase 5 Num_Lock ctrl+alt+space
lock_status=0
wait "$lock_grab" || lock_status=$?
unset "pids[$lock_grab_index]"
[ "$lock_status" -eq 0 ] || exit "$lock_status"

zenity --entry --title "JSTI target" --text "Paste here" >"$work/zenity.out" 2>/dev/null & zenity=$!
pids+=("$zenity")
target="$(timeout 30 xdotool search --sync --name 'JSTI target' | head -1)"
[ -n "$target" ] || { echo "The Zenity target window never appeared." >&2; exit 1; }
JSTI_TEST_TARGET_WINDOW="$target" "$binary" --integration-test x11 & app=$!
# Raise the target once the app's own window has taken focus.
timeout 30 xdotool search --sync --name '^Just Speak to It$' >/dev/null ||
    { echo "The app window never appeared." >&2; exit 1; }
sleep 0.3
xdotool windowactivate --sync "$target"
wait "$app"
xdotool windowactivate --sync "$target" key --clearmodifiers Return
wait "$zenity" || true
pasted="$(cat "$work/zenity.out")"
[ "$pasted" = "X11 dictation ✓" ] || { echo "The target received: '$pasted'" >&2; exit 1; }
echo "The Zenity field received the dictated text."

step "X11 profile identity and ordering (two owned executable windows)"
JSTI_PROFILE_OWNED_DISPLAY="$DISPLAY" JSTI_PROFILE_OWNED_DISPLAY_PID="$xvfb" \
    "$python" "$repo/scripts/linux/linux-profile-identity-checks.py" "$binary"

step "recorded native profile host (owned private bus, existing PipeWire monitor, local tiny)"
"$python" -B -m unittest discover -s "$repo/scripts/tests" -p test_linux_profile_session_checks.py
# Join the original finite tone before replaying speech into that same owned
# monitor. Keep the original service/device/default settings unchanged.
wait "$tone"
unset "pids[$tone_index]"
JSTI_PROFILE_OWNED_DISPLAY="$DISPLAY" JSTI_PROFILE_OWNED_DISPLAY_PID="$xvfb" \
    JSTI_PROFILE_OWNED_PULSE_PID="$pulse" \
    "$python" -B "$repo/scripts/linux/linux-profile-session-checks.py" "$binary"

step "login launch (--background starts minimised)"
"$binary" --background >"$work/background.out" 2>&1 & background=$!
pids+=("$background")
window="$(timeout 30 xdotool search --sync --name '^Just Speak to It$' | head -1)"
[ -n "$window" ] || { cat "$work/background.out" >&2; echo "The login launch never created its window." >&2; exit 1; }
sleep 1
# Openbox unmaps an iconified window, so a minimised window is not viewable.
if xdotool search --onlyvisible --name '^Just Speak to It$' | grep -q .; then
    echo "The login launch showed its window instead of starting minimised." >&2
    exit 1
fi
kill "$background"
wait "$background" 2>/dev/null || true
echo "A login launch started with its window minimised."

step "status notifier (fake StatusNotifierWatcher)"
"$python" "$repo/scripts/linux/linux-fake-watcher.py" "$work/watcher.json" >"$work/watcher.out" 2>&1 & watcher=$!
pids+=("$watcher")
for _ in $(seq 1 100); do grep -q "fake watcher ready" "$work/watcher.out" 2>/dev/null && break; sleep 0.1; done
# The app runs until the watcher clicks Quit in its menu.
if ! timeout 60 "$binary" >"$work/tray-app.out" 2>&1; then
    cat "$work/tray-app.out" "$work/watcher.out" >&2
    echo "The app did not quit from its status notifier menu." >&2
    exit 1
fi
kill "$watcher" 2>/dev/null || true
wait "$watcher" 2>/dev/null || true
"$python" - "$work/watcher.json" <<'PY'
import json
import sys

seen = json.load(open(sys.argv[1], encoding="utf-8"))
item, menu = seen["item"], seen["menu"]
assert seen["registered"], "the app never registered its status notifier"
assert item["Id"] == "com.justspeaktoit.JustSpeakToIt" and item["Title"] == "Just Speak to It", item
assert [size[:2] for size in item["IconPixmap"]] == [
    [22, 22], [32, 32], [48, 48], [64, 64], [96, 96]
], item["IconPixmap"]
assert all(size[2] == size[0] * size[1] * 4 for size in item["IconPixmap"]), item["IconPixmap"]
labels = [entry["label"] for entry in menu if entry["type"] != "separator"]
assert labels == ["Ready to dictate", "No sessions yet", "Start Recording", "Open Just Speak to It", "Settings…",
                  "Quit Just Speak to It"], labels
assert not menu[0]["enabled"] and seen["clicked"], menu
print("Status notifier: registered, icon, tooltip and menu read, and Quit closed the app.")
PY

step "all Linux integration checks passed"
