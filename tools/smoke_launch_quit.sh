#!/usr/bin/env bash
# smoke_launch_quit.sh — launch Lyra Mac Edition receive-only, let it quit itself through
# the normal quit path, and check that startup and shutdown both completed.
#
# Usage: tools/smoke_launch_quit.sh <log-file>
#   APP        app bundle to run          (default: build/lyra.app)
#   QUIT_MS    LYRA_QUIT_AFTER_MS to pass (default: 8000; an integer above
#              1500, because the companion timer fires at 1500 ms and its
#              skip line must be logged before the quit)
#   TIMEOUT_S  give up after this long    (default: 180; a positive integer)
# Both must be plain integers with no leading zero: Qt parses the env var
# with base 0, so 08000 is invalid octal and the app would never quit.
#
# The launch sets LYRA_SAFE=1 (safe boot: no auto-connect, so the radio is
# never opened; factory layout; no PC output-device scan) and
# LYRA_QUIT_AFTER_MS, which also skips the startup companion programs.
# On success it prints the "[txsafety]" and "[compose]" startup lines.
# Exit: 0 ok, 1 a check failed, 2 another Lyra is running, 3 no quit in time.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOG="${1:?usage: tools/smoke_launch_quit.sh <log-file>}"
APP="${APP:-$ROOT/build/lyra.app}"
QUIT_MS="${QUIT_MS:-8000}"
TIMEOUT_S="${TIMEOUT_S:-180}"

if ! [[ "$QUIT_MS" =~ ^[1-9][0-9]*$ ]] || [ "${#QUIT_MS}" -gt 9 ] || [ "$QUIT_MS" -le 1500 ]; then
    echo "smoke: QUIT_MS must be an integer above 1500, no leading zero (got '$QUIT_MS')" >&2
    exit 1
fi
if ! [[ "$TIMEOUT_S" =~ ^[1-9][0-9]*$ ]] || [ "${#TIMEOUT_S}" -gt 9 ]; then
    echo "smoke: TIMEOUT_S must be a positive integer, no leading zero (got '$TIMEOUT_S')" >&2
    exit 1
fi

# Fail closed: only "exit 1 and no output" (nothing matched) goes on.
st=0
out="$(pgrep -fl '[.]app/Contents/MacOS/lyra' 2>&1)" || st=$?
if [ -n "$out" ] || [ "$st" -gt 1 ]; then
    [ -z "$out" ] || printf '%s\n' "$out" >&2
    echo "smoke: another Lyra is running (or pgrep failed, status $st) — quit it first" >&2
    exit 2
fi

LYRA_SAFE=1 LYRA_QUIT_AFTER_MS="$QUIT_MS" "$APP/Contents/MacOS/lyra" >"$LOG" 2>&1 &
pid=$!

waited=0
while kill -0 "$pid" 2>/dev/null; do
    if [ "$waited" -ge "$TIMEOUT_S" ]; then
        kill -TERM "$pid" 2>/dev/null || true
        for _ in 1 2 3 4 5; do
            kill -0 "$pid" 2>/dev/null || break
            sleep 1
        done
        if kill -0 "$pid" 2>/dev/null; then
            kill -KILL "$pid" 2>/dev/null || true
        fi
        wait "$pid" 2>/dev/null || true
        echo "smoke: no quit within ${TIMEOUT_S} s — first-run FFT wisdom build or failed start; see $LOG" >&2
        exit 3
    fi
    sleep 1
    waited=$((waited + 1))
done

if wait "$pid"; then rc=0; else rc=$?; fi
if [ "$rc" -ne 0 ]; then
    echo "smoke: lyra exited with status $rc; see $LOG" >&2
    exit 1
fi

# Fixed strings, matched as written (grep -F), so brackets and dashes are literal.
REQUIRED=(
    "[smoke] LYRA_QUIT_AFTER_MS="
    "[smoke] companion autostart skipped"
    "[enginehost] constructed"
    " tools ready"
    "[enginehost] zero-beat markers bound, CW decoder config applied"
    "[shutdown] === aboutToQuit FIRED — watchdog armed (10 s) ==="
    "[shutdown] services: iq-stop"
    "[shutdown] services: cwskim-stop"
    "[shutdown] services: mcp-stop"
    "[shutdown] services: tci-stop"
    "[shutdown] services: keyer-unhook"
    "[shutdown] services: recorder"
    "[shutdown] services: qrv-qrt"
    "[shutdown] app.exec() returned cleanly — clearing watchdog"
    "[shutdown] main() returning rc=0"
    "[txsafety] "
    "[compose] "
)
missing=0
for text in "${REQUIRED[@]}"; do
    if ! grep -Fq -- "$text" "$LOG"; then
        echo "smoke: missing line: $text" >&2
        missing=1
    fi
done
# EngineHost::shutdownServices() steps, in this order and nothing else: the
# IQ player/capture stops first (it never keys), then CW Skim, then the
# keying servers, then the keyer, then the recorder and QRV.
want_steps="iq-stop cwskim-stop mcp-stop tci-stop keyer-unhook recorder qrv-qrt"
got_steps=$(awk 'i = index($0, "[shutdown] services: ") { print substr($0, i + 21) }' "$LOG" | tr '\n' ' ' | sed 's/ $//')
if [ "$got_steps" != "$want_steps" ]; then
    echo "smoke: shutdown services out of order: got '$got_steps', want '$want_steps'" >&2
    missing=1
fi
# The engine host's quit order (src/engine/QuitOrder.h): every step whose
# start ran, in the declared order.  WDSP loads in this launch, so all seven
# start, the mic source and the xmtr included.
want_quit="host-services stream mic-source cmaster xmtr wdsp-engine pc-audio"
got_quit=$(awk '{ for (i = 1; i < NF; i++) if ($i == "[shutdown]" && i + 1 == NF && $NF ~ /^(host-services|stream|mic-source|cmaster|xmtr|wdsp-engine|pc-audio)$/) print $NF }' "$LOG" | tr '\n' ' ' | sed 's/ $//')
if [ "$got_quit" != "$want_quit" ]; then
    echo "smoke: quit order steps wrong: got '$got_quit', want '$want_quit'" >&2
    missing=1
fi
if [ "$missing" -ne 0 ]; then
    echo "smoke: see $LOG" >&2
    exit 1
fi
echo "smoke: ok"

# Print each startup snapshot line from its tag onward (fixed-string
# index(), not a regex, so the brackets are literal).
for tag in "[txsafety] " "[compose] "; do
    awk -v tag="$tag" 'i = index($0, tag) { print substr($0, i); exit }' "$LOG"
done
