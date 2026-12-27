#!/usr/bin/env bash
# Follow README.md on a machine that has never built Lyra Glass.
# It runs only on GitHub's throwaway Macs: it removes every Homebrew package.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true ]] || { echo "only for GitHub's machines" >&2; exit 1; }

HERE="$(cd "$(dirname "$0")" && pwd)"
SERVED="$(cd "$HERE/../.." && pwd)"
APP="$HOME/lyra-glass-mac/build/Lyra Glass.app"
SHOTS="$HOME/shots"; mkdir -p "$SHOTS"
say() { printf '\n######## %s\n' "$*"; }

# A new login shell with nothing of this job's settings, like a new Terminal window.
fresh_shell() {
    env -i HOME="$HOME" USER="$USER" LOGNAME="$USER" TERM=xterm-256color SHELL=/bin/zsh \
        HOMEBREW_NO_ASK=1 /bin/zsh -l "$1"
}
follow() { # section start, section end, script
    { echo 'set -e'; echo 'set -x'; python3 "$HERE/blocks.py" "$SERVED/README.md" "$1" "$2"; } > "$3"
    cat "$3"; fresh_shell "$3"
}
check_app() {
    for _ in $(seq 30); do pgrep -x "Lyra Glass" >/dev/null && break; sleep 2; done
    sleep 60
    pgrep -x "Lyra Glass" || { echo "Lyra Glass is not running"; ls -t ~/Library/Logs/DiagnosticReports | head; exit 1; }
    screencapture -x "$SHOTS/$1.png" || echo "no screenshot"
}

say "This machine"; sw_vers; df -h "$HOME" | tail -1
say "Make it like a new Mac"
brew list --formula | xargs brew uninstall --formula --force --ignore-dependencies >/dev/null
brew autoremove >/dev/null || true
[[ -z "$(brew list --formula)" ]] || { echo "left over:"; brew list --formula; }
# Homebrew's "Next steps" line, and the tool switch its installer makes.
echo 'eval "$(/opt/homebrew/bin/brew shellenv zsh)"' > ~/.zprofile
rm -f ~/.zshrc ~/.zshenv
sudo xcode-select --switch /Library/Developer/CommandLineTools

# The README's clone command, unchanged, gets the code under test.
git -C "$SERVED" checkout -q -B main
git config --global "url.file://$SERVED.insteadOf" "https://github.com/n9bc/lyra-glass-mac.git"

say "Follow 'Build it'"
follow "## Build it" "### Update it" "$HOME/build-it.zsh" || {
    say "The build failed. Everything else that fails, for one complete list:"
    fresh_shell <(echo 'cmake --build ~/lyra-glass-mac/build --target lyra_glass -- -k 0') || true
    exit 1
}
fresh_shell <(echo 'xcodebuild -version; swiftc --version; brew list --versions') || true
check_app after-build

say "First launch: signal tuning"
WISDOM=""
for _ in $(seq 90); do
    WISDOM="$(find "$HOME/Library/Application Support" -name 'wdspWisdom01' -print -quit)"
    [[ -n "$WISDOM" ]] && break
    pgrep -x "Lyra Glass" >/dev/null || { echo "Lyra Glass stopped"; exit 1; }
    sleep 20
done
echo "wisdom: ${WISDOM:-NOT FINISHED}"
[[ -n "$WISDOM" ]] || exit 1
sleep 20; pgrep -x "Lyra Glass"; screencapture -x "$SHOTS/after-tuning.png" || true
find "$HOME/Library/Application Support" -name 'lyra-log*.txt' -exec tail -40 {} \;

say "Deep CW reads Morse with the model inside the app"
MODELS="$APP/Contents/Resources/models"; ls -l "$MODELS"
[[ -s "$MODELS/deepcw-LICENSE.txt" ]]
echo "cmake --build ~/lyra-glass-mac/build --target test_deepcw_decoder && ~/lyra-glass-mac/build/test_deepcw_decoder '$MODELS' deepcw" > "$HOME/deepcw.zsh"
fresh_shell "$HOME/deepcw.zsh"

say "Follow 'Update it' after a change that adds a file"
pkill -x "Lyra Glass"; sleep 5
mkdir -p "$SERVED/Observatory/Console"
echo '@_cdecl("readme_update_probe") public func readmeUpdateProbe() {}' > "$SERVED/Observatory/Console/ReadmeUpdateProbe.swift"
git -C "$SERVED" add Observatory/Console/ReadmeUpdateProbe.swift
git -C "$SERVED" -c user.name=test -c user.email=test@example.invalid commit -qm "test: a new file"
follow "### Update it" "## What's unfinished" "$HOME/update-it.zsh"
nm "$APP/Contents/MacOS/Lyra Glass" | grep readme_update_probe
open "$APP"; check_app after-update
pkill -x "Lyra Glass" || true

say "A new signal processing library alone gets into the app"
sleep 5; touch "$HOME/lyra-glass-mac/build/_native/libwdsp.dylib"
echo 'cmake --build ~/lyra-glass-mac/build --target lyra_glass -j8' > "$HOME/library-only.zsh"
fresh_shell "$HOME/library-only.zsh"
# The copy keeps the file's time, so the same time means it was copied again.
[[ "$(stat -f %m "$HOME/lyra-glass-mac/build/_native/libwdsp.dylib")" == "$(stat -f %m "$APP/Contents/MacOS/_native/libwdsp.dylib")" ]]

say "Tests for the newest fixes"
cat > "$HOME/tests.zsh" <<'T'
set -e
cd ~/lyra-glass-mac
cmake --build build --target test_wx_metar test_rx_spectrum_window test_cw_protection test_tx_rules test_tx_keying_limit test_mcp_tx_guard \
    test_cw_keyer_timing test_hover_listen test_tune_drive_limits test_first_control_frames \
    test_aamix_close test_wdsp_channel_close test_ob_cm_buffs_close test_clock_and_power
# How late this machine wakes a thread, before and after the tests. It measures only: it fails nothing.
probes() {
    for PROBE in timer_probe keyer_probe; do
        echo "#### $PROBE, $1 ctest:"
        ~/$PROBE || echo "#### $PROBE FAILED, status $?"
    done
}
clang++ -std=c++20 -O2 -Isrc .github/readme-test/timer_probe.cpp src/platform/thread_priority.cpp -o ~/timer_probe \
    || echo "#### timer_probe DID NOT COMPILE, status $?"
QT=/opt/homebrew/opt/qt/lib
clang++ -std=c++20 -O2 -Isrc -F$QT -I$QT/QtCore.framework/Headers .github/readme-test/keyer_probe.cpp \
    src/tx/CwKeyer.cpp src/tx/CwMorse.cpp src/platform/thread_priority.cpp -framework QtCore -Wl,-rpath,$QT -o ~/keyer_probe \
    || echo "#### keyer_probe DID NOT COMPILE, status $?"
probes before
# A test may be tried again, but never in silence: whatever failed once is listed and flagged on the run's page.
run_tests() {
    ctest --test-dir build --repeat until-pass:4 --output-on-failure --no-tests=error -R "$1" > ~/round.log 2>&1 || RESULT=$?
    cat ~/round.log >> ~/ctest.log
    cat build/Testing/Temporary/LastTest.log >> ~/output.log     # what a skipped test said is only here
}
skipped_gaps() { sed -nE 's/.* - (cw_protection_gap_[a-z0-9_]+) \(Skipped\)$/\1/p' ~/round.log; }
set +e
RESULT=0
run_tests '^(wx_metar|rx_spectrum_window|cw_protection_.*|cw_keyer_timing|tx_rules|tx_keying_limit|mcp_tx_guard|hover_listen|tune_drive_limits.*|first_control_frames|aamix_close|wdsp_channel_close|ob_cm_buffs_close|clock_and_power)$'
# ctest doesn't try a skipped test again. A gap test, skipped for a rare stall, gets three more rounds.
for ROUND in 1 2 3; do
    SKIPPED=$(skipped_gaps | paste -sd '|' -)
    [[ -n "$SKIPPED" ]] || break
    run_tests "^($SKIPPED)\$"
done
probes after
set -e
cat ~/ctest.log
echo "#### failed at least once, with the number of failed tries:"
sed -nE '/\*\*\*Skipped /d; s/.*Test +#[0-9]+: ([A-Za-z0-9_]+) .*\*\*\*.*/\1/p' ~/ctest.log | sort | uniq -c | while read -r TIMES NAME; do
    echo "$NAME $TIMES"; echo "::warning::$NAME failed $TIMES time(s)"
done
# Neither passed nor failed, though ctest counts it as passed.
echo "#### not measured on this machine:"
awk '/Test +#[0-9]+: / {
         sub(/.*#[0-9]+: /, "")
         if (/\*\*\*Skipped /) { times[$1]++; last[$1] = "never passed" }
         else last[$1] = / Passed / ? "then passed" : "then failed"
     }
     END { for (name in times) print name, "not measurable " times[name] " time(s), " last[name] }' ~/ctest.log |
    while read -r NAME HOW; do echo "$NAME $HOW"; echo "::warning::$NAME: $HOW"; done
sed -nE '/^(not measurable here:|LATE |info: edge )/p' ~/output.log
echo "#### gap tests that never passed, which fails the job:"
for NAME in $(skipped_gaps); do
    HOW="never passed in $(grep -cE "Test +#[0-9]+: $NAME " ~/ctest.log) tries: a stall is rare, so this may be a real fault"
    echo "$NAME $HOW"; echo "::error::$NAME $HOW"
    RESULT=1
done
# The Swift tests run even when ctest failed. Either failure fails the job.
cd Observatory
SWIFT=0
swift test --filter 'FirstRunSetup|UpdateCheck|WhatsWrong|HoverListen|ControlsWiring|WindowFrameRules|Lightning' || SWIFT=$?
echo "#### ctest status $RESULT, swift test status $SWIFT"
[[ $RESULT == 0 && $SWIFT == 0 ]]
T
fresh_shell "$HOME/tests.zsh"
say "Nothing failed"; df -h "$HOME" | tail -1; du -sh "$HOME/lyra-glass-mac" /opt/homebrew
