#!/usr/bin/env python3
"""Print an xcodebuild -destination for an available iPhone (or Apple Watch) simulator.

Picks the newest available iOS runtime that is at least MIN_IOS (default 26.0) and not
newer than the selected Xcode's iOS Simulator SDK (an older Xcode cannot run a newer
runtime). On that runtime it takes the first available iPhone, preferring devices whose
name starts with "iPhone" over renamed ones. An iPhone Duo is only picked when --name
asks for it: its vertical bars change the UI, so Duo runs are deliberate (#187, #197).

With --platform watchOS it does the same for an Apple Watch: the newest watchOS runtime
that is at least MIN_WATCHOS (default 26.0) and not newer than the watchOS Simulator SDK,
then the first available Apple Watch on it.

With --per-runner NAME it does not hand out the picked device itself but a device of
the same type and runtime named "CI <NAME> · <device name>", created once with
`simctl create`. Several self-hosted runners on one Mac then never share a simulator,
and the clone renders exactly like the original (same device type and runtime).
--name and --os pin the device type and runtime (e.g. for snapshot tests).

Usage:
    scripts/ci/ios-simulator-destination.py            # prints platform=iOS Simulator,id=<UDID>
    scripts/ci/ios-simulator-destination.py --per-runner "$RUNNER_NAME"
    scripts/ci/ios-simulator-destination.py --name "iPhone 17" --os 27.0 --per-runner "$RUNNER_NAME"
    scripts/ci/ios-simulator-destination.py --platform watchOS --per-runner "$RUNNER_NAME"
    MIN_IOS=27.0 scripts/ci/ios-simulator-destination.py
    scripts/ci/ios-simulator-destination.py --json simctl.json --max-sdk 27.0   # offline test

Details go to stderr, so `$(scripts/ci/ios-simulator-destination.py)` captures only the
destination.
"""

import argparse
import json
import os
import subprocess
import sys


# What differs between the platforms: the runtime's platform name, the simulator SDK,
# how a device of the platform is recognised and named, and the destination's platform.
PLATFORMS = {
    "iOS": {
        "sdk": "iphonesimulator",
        "type_marker": ".SimDeviceType.iPhone-",
        "name_prefix": "iPhone",
        "destination": "iOS Simulator",
        "min_env": "MIN_IOS",
        "max_env": "MAX_IOS_SDK",
    },
    "watchOS": {
        "sdk": "watchsimulator",
        "type_marker": ".SimDeviceType.Apple-Watch-",
        "name_prefix": "Apple Watch",
        "destination": "watchOS Simulator",
        "min_env": "MIN_WATCHOS",
        "max_env": "MAX_WATCHOS_SDK",
    },
}


def version_tuple(text):
    parts = []
    for piece in text.split("."):
        try:
            parts.append(int(piece))
        except ValueError:
            break
    while len(parts) < 2:
        parts.append(0)
    return tuple(parts)


def major_minor(text):
    return version_tuple(text)[:2]


def load_simctl(path):
    if path:
        with open(path, encoding="utf-8") as handle:
            return json.load(handle)
    output = subprocess.run(
        ["xcrun", "simctl", "list", "--json", "runtimes", "devices"],
        check=True,
        capture_output=True,
        text=True,
    ).stdout
    return json.loads(output)


def sdk_version(platform):
    return subprocess.run(
        ["xcrun", "--sdk", PLATFORMS[platform]["sdk"], "--show-sdk-version"],
        check=True,
        capture_output=True,
        text=True,
    ).stdout.strip()


def is_device_of(platform, device):
    type_id = device.get("deviceTypeIdentifier", "")
    spec = PLATFORMS[platform]
    return spec["type_marker"] in type_id or device.get("name", "").startswith(spec["name_prefix"])


def is_duo(device):
    return device.get("deviceTypeIdentifier", "").endswith(".SimDeviceType.iPhone-Duo")


def pick(simctl, min_os, max_sdk, name=None, os_version=None, platform="iOS"):
    runtimes = [
        runtime
        for runtime in simctl.get("runtimes", [])
        if runtime.get("platform", runtime.get("name", "").split(" ")[0]) == platform
        and runtime.get("isAvailable", False)
        and major_minor(runtime.get("version", "0")) >= major_minor(min_os)
        and (max_sdk is None or major_minor(runtime.get("version", "0")) <= major_minor(max_sdk))
        and (os_version is None or major_minor(runtime.get("version", "0")) == major_minor(os_version))
    ]
    runtimes.sort(key=lambda runtime: version_tuple(runtime["version"]), reverse=True)

    devices_by_runtime = simctl.get("devices", {})
    for runtime in runtimes:
        devices = [
            device
            for device in devices_by_runtime.get(runtime["identifier"], [])
            if device.get("isAvailable", False)
            and is_device_of(platform, device)
            and (name is not None or not is_duo(device))
            and (name is None or device.get("name") == name)
        ]
        # Stable sort: devices named "iPhone ..." ("Apple Watch ...") first, otherwise keep
        # simctl's order.
        prefix = PLATFORMS[platform]["name_prefix"]
        devices.sort(key=lambda device: not device.get("name", "").startswith(prefix))
        if devices:
            return runtime, devices[0]
    return None, None


def runner_device(simctl, runtime, device, runner):
    """Returns the udid of this runner's own copy of `device`, creating it if needed."""
    clone_name = f'CI {runner} · {device["name"]}'
    for existing in simctl.get("devices", {}).get(runtime["identifier"], []):
        if existing.get("name") == clone_name and existing.get("isAvailable", False):
            return existing["udid"]
    return subprocess.run(
        ["xcrun", "simctl", "create", clone_name, device["deviceTypeIdentifier"], runtime["identifier"]],
        check=True,
        capture_output=True,
        text=True,
    ).stdout.strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--json", help="read `xcrun simctl list --json` output from this file")
    parser.add_argument("--platform", choices=sorted(PLATFORMS), default="iOS", help="default: iOS")
    parser.add_argument(
        "--min-ios",
        "--min-os",
        dest="min_os",
        help="oldest usable runtime; default: $MIN_IOS ($MIN_WATCHOS for watchOS), else 26.0",
    )
    parser.add_argument(
        "--max-sdk",
        help="newest usable runtime; default: $MAX_IOS_SDK ($MAX_WATCHOS_SDK for watchOS), "
        "else the selected Xcode's simulator SDK",
    )
    parser.add_argument("--name", help="only devices with exactly this name, e.g. 'iPhone 17'")
    parser.add_argument("--os", dest="os_version", help="only this runtime (major.minor), e.g. 27.0")
    parser.add_argument(
        "--per-runner",
        default=None,
        help="hand out this runner's own copy of the picked device (created once)",
    )
    args = parser.parse_args()
    spec = PLATFORMS[args.platform]
    min_os = args.min_os or os.environ.get(spec["min_env"], "26.0")

    max_sdk = args.max_sdk or os.environ.get(spec["max_env"])
    if max_sdk is None and not args.json:
        max_sdk = sdk_version(args.platform)

    simctl = load_simctl(args.json)
    runtime, device = pick(simctl, min_os, max_sdk, args.name, args.os_version, args.platform)
    if device is None:
        available = [
            f'{runtime.get("name")} ({"available" if runtime.get("isAvailable") else "unavailable"})'
            for runtime in simctl.get("runtimes", [])
        ]
        print(
            f"No available {spec['name_prefix']} simulator on {args.platform} >= {min_os} "
            f"and <= SDK {max_sdk}. "
            f"Runtimes: {', '.join(available) or 'none'}",
            file=sys.stderr,
        )
        return 1

    udid = device["udid"]
    label = device["name"]
    if args.per_runner and not args.json:
        udid = runner_device(simctl, runtime, device, args.per_runner)
        label = f'CI {args.per_runner} · {device["name"]}'
    print(f"Using {label} ({udid}) on {runtime['name']}, {spec['destination']} SDK {max_sdk}", file=sys.stderr)
    print(f"platform={spec['destination']},id={udid}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
