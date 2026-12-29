#!/usr/bin/env bash
# Run the same app and test target on actual phone and tablet simulators.
set -euo pipefail
cd "$(dirname "$0")/.."
xcodebuild -version
result_dir="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
for family in iPhone iPad; do
  device=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
family = sys.argv[1]
runtimes = json.load(sys.stdin)["devices"]
devices = [(runtime, device) for runtime, items in runtimes.items()
           if ".iOS-" in runtime for device in items if device["name"].startswith(family)]
if not devices:
    sys.exit(f"No {family} simulator is installed")
def rank(item):
    runtime, device = item
    version = tuple(map(int, runtime.split("iOS-")[-1].split("-")))
    return (version, family == "iPhone" and ("SE" in device["name"] or device["name"].endswith("e")))
devices.sort(key=rank, reverse=True)
print(devices[0][1]["udid"])
' "$family")
  echo "Testing $family simulator"
  xcodebuild test -project ios/NextHit.xcodeproj -scheme NextHit \
    -destination "platform=iOS Simulator,id=$device" \
    -parallel-testing-enabled NO -resultBundlePath "$result_dir/NextHit-$family.xcresult" \
    CODE_SIGNING_ALLOWED=NO
done
