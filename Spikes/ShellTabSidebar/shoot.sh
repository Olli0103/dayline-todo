#!/usr/bin/env bash
# Builds the spike (once), launches it on a simulator with launch arguments and saves a
# screenshot. Appearance and text size are the simulator's own settings, set here.
#
# Usage: Spikes/ShellTabSidebar/shoot.sh <simulator udid> <out.png> <light|dark> <text size> [spike args...]
#   text size: L (default) or AX5 (accessibility-extra-extra-extra-large)
#   spike args: -spike.select project:p-garden -spike.task t-p-garden-1 ... (SpikeConfig)
# iPhone Duo: SHOT_DISPLAY=primary (the cover display; the simulator cannot unfold).
set -euo pipefail
cd "$(dirname "$0")"
udid="$1"; out="$2"; appearance="$3"; size="$4"; shift 4
derived="${DERIVED_DATA:-../../.build-xcode}"
app="$derived/Build/Products/Debug-iphonesimulator/ShellTabSidebar.app"
bundle=app.dayline.spike.shelltabsidebar
xcrun simctl bootstatus "$udid" -b >/dev/null
xcrun simctl ui "$udid" appearance "$appearance"
case "$size" in
    AX5) xcrun simctl ui "$udid" content_size accessibility-extra-extra-extra-large ;;
    *) xcrun simctl ui "$udid" content_size large ;;
esac
xcrun simctl install "$udid" "$app"
xcrun simctl terminate "$udid" "$bundle" >/dev/null 2>&1 || true
xcrun simctl launch "$udid" "$bundle" "$@" >/dev/null
sleep "${SETTLE:-4}"
if [[ -n "${SHOT_DISPLAY:-}" ]]; then
    xcrun simctl io "$udid" screenshot --display="$SHOT_DISPLAY" "$out" >/dev/null 2>&1
else
    xcrun simctl io "$udid" screenshot "$out" >/dev/null 2>&1
fi
echo "$out"
