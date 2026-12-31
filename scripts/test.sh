#!/usr/bin/env bash
# Runs the tests of the package.
#   scripts/test.sh            without the network or real downloads
#   scripts/test.sh --live     also downloads from this Mac with the installed aria2c
#   scripts/test.sh --network  also uses yt-dlp and the internet
# The live tests are independent, so each runs in a process of its own at the same time.
set -euo pipefail
cd "$(dirname "$0")/.."
package=Packages/HaulenKit
swift build --build-tests --package-path "$package" 2>&1 | { grep -E "error:" || true; }

live=(downloadPauseResumeAndRestart queueAndSchedule passwordsStayOffTheDisk theSecretIsNotInTheProcessListAndCrashesAreCleanedUp aria2ReachesASOCKSProxyThroughTheBridge)
filters=()
case "${1:-}" in
  --live) filters=("${live[@]}") ;;
  --network) filters=("${live[@]}" videoWithSeparateSound torrentAddressAsksForFiles magnetSintel magnetTears magnetBunny); export HAULEN_NETWORK_TESTS=1 ;;
esac

logs="$(mktemp -d)"
trap 'rm -rf "$logs"' EXIT
pids=() names=()
run() { swift test --package-path "$package" --skip-build --ignore-lock "${@:2}" > "$logs/$1" 2>&1 & pids+=($!); names+=("$1"); }
run unit
for filter in ${filters[@]+"${filters[@]}"}; do HAULEN_LIVE_TESTS=1 run "$filter" --filter "$filter"; done

failed=0
for index in "${!pids[@]}"; do
  if wait "${pids[$index]}"; then echo "passed  ${names[$index]}"; else failed=1; echo "FAILED  ${names[$index]}"; grep -E '✘|error:' "$logs/${names[$index]}" || tail -20 "$logs/${names[$index]}"; fi
done
exit $failed
