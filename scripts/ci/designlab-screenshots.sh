#!/usr/bin/env bash
# Builds the OpenTodoDesignLab prototype and renders its concept screens as PNG files
# (docs/ux-concept.md, "DesignLab"). iPhone screens run on an iPhone simulator; Mac
# screens run on this Mac. Needs Xcode 27. Run it by hand on a Mac (not in CI, to keep
# Actions minutes down).
#
# Usage: scripts/ci/designlab-screenshots.sh [output-dir]   (default build/designlab-screenshots)
#        PLATFORMS=ios scripts/ci/designlab-screenshots.sh   (ios, mac or "ios mac", the default)
set -euo pipefail

cd "$(dirname "$0")/../.."

out="${1:-build/designlab-screenshots}"
derived="${DERIVED_DATA:-build/DerivedData}"
platforms="${PLATFORMS:-ios mac}"
bundle_id="com.example.opentodo.designlab"
mkdir -p "$out"

iphone_screens=(
    iphone-today iphone-inbox iphone-upcoming iphone-projects iphone-project iphone-detail
    iphone-when iphone-quickadd iphone-search iphone-settings iphone-empty
)
mac_screens=(mac-main mac-project mac-upcoming mac-settings mac-quickentry)

shoot_iphone() {
    local udid="$1" screen="$2" lang="$3" name="$4"
    shift 4
    xcrun simctl terminate "$udid" "$bundle_id" >/dev/null 2>&1 || true
    local locale="en_GB"
    [[ "$lang" == "de" ]] && locale="de_DE"
    xcrun simctl launch "$udid" "$bundle_id" "--screen=$screen" "$@" \
        -AppleLanguages "($lang)" -AppleLocale "$locale" >/dev/null
    sleep 4
    xcrun simctl io "$udid" screenshot "$out/$name.png" >/dev/null 2>&1
    echo "  $name.png"
}

if [[ " $platforms " == *" ios "* ]]; then
    destination="$(scripts/ci/ios-simulator-destination.py)"
    udid="${destination##*id=}"
    echo "iPhone simulator: $udid"

    # Show the software keyboard (Quick Add is captured with the keyboard up).
    defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool false || true

    scripts/ci/xcodebuild.sh build -scheme OpenTodoDesignLab -destination "id=$udid" \
        -derivedDataPath "$derived" CODE_SIGNING_ALLOWED=NO
    app="$derived/Build/Products/Debug-iphonesimulator/OpenTodoDesignLab.app"

    xcrun simctl boot "$udid" >/dev/null 2>&1 || true
    xcrun simctl bootstatus "$udid" -b >/dev/null
    xcrun simctl status_bar "$udid" override --time 9:41 --dataNetwork wifi --wifiMode active \
        --wifiBars 3 --cellularMode active --cellularBars 4 --batteryState charged --batteryLevel 100 || true
    xcrun simctl install "$udid" "$app"

    xcrun simctl ui "$udid" appearance light
    for screen in "${iphone_screens[@]}"; do
        shoot_iphone "$udid" "$screen" en "$screen-en-light"
        shoot_iphone "$udid" "$screen" de "$screen-de-light"
    done
    for screen in iphone-today iphone-detail iphone-settings; do
        shoot_iphone "$udid" "$screen" en "$screen-en-light-ax5" --ax5
    done
    xcrun simctl ui "$udid" appearance dark
    for screen in "${iphone_screens[@]}"; do
        shoot_iphone "$udid" "$screen" en "$screen-en-dark"
    done
    xcrun simctl ui "$udid" appearance light
    xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
fi

if [[ " $platforms " == *" mac "* ]]; then
    scripts/ci/xcodebuild.sh build -scheme OpenTodoDesignLab -destination 'platform=macOS' \
        -derivedDataPath "$derived" CODE_SIGNING_ALLOWED=NO
    binary="$derived/Build/Products/Debug/OpenTodoDesignLab.app/Contents/MacOS/OpenTodoDesignLab"
    window_id_tool="$(mktemp -d)/window-id.swift"
    cat >"$window_id_tool" <<'SWIFT'
import CoreGraphics
// Prints the id of the largest on-screen window owned by the process named in argv[1].
let owner = CommandLine.arguments[1]
let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
let windows = (info as? [[String: Any]]) ?? []
let mine = windows.filter { ($0[kCGWindowOwnerName as String] as? String) == owner }
func area(_ window: [String: Any]) -> Double {
    let bounds = window[kCGWindowBounds as String] as? [String: Double] ?? [:]
    return (bounds["Width"] ?? 0) * (bounds["Height"] ?? 0)
}
if let best = mine.max(by: { area($0) < area($1) }), let id = best[kCGWindowNumber as String] as? Int {
    print(id)
}
SWIFT
    shoot_mac() {
        local screen="$1" lang="$2" name="$3"
        shift 3
        "$binary" "--screen=$screen" "$@" -AppleLanguages "($lang)" >/dev/null 2>&1 &
        local pid=$!
        sleep 6
        local id
        id="$(xcrun swift "$window_id_tool" OpenTodoDesignLab 2>/dev/null || true)"
        if [[ -n "$id" ]]; then
            screencapture -x -l "$id" "$out/$name.png" || screencapture -x "$out/$name.png" || true
        else
            screencapture -x "$out/$name.png" || true
        fi
        kill "$pid" >/dev/null 2>&1 || true
        wait "$pid" 2>/dev/null || true
        echo "  $name.png"
    }
    for screen in "${mac_screens[@]}"; do
        shoot_mac "$screen" en "$screen-en-light" --light
        shoot_mac "$screen" en "$screen-en-dark" --dark
        shoot_mac "$screen" de "$screen-de-light" --light
    done
fi

echo "Screenshots in $out"
