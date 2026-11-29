#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="${RUNNER_TEMP:-/tmp}/glassalert-layout-test"
mkdir -p "$work/LayoutHarness.app" test-results
simulator=$(xcrun simctl list devices available -j | python3 -c 'import json,sys; d=json.load(sys.stdin); print(next(v["udid"] for k,vs in d["devices"].items() if "iOS" in k for v in vs if v["isAvailable"] and "iPhone" in v["name"]))')
xcrun simctl boot "$simulator" || true
xcrun simctl bootstatus "$simulator" -b
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
arch=$(uname -m)
xcrun clang -target "$arch-apple-ios16.0-simulator" -isysroot "$sdk" -fobjc-arc -fmodules -Wall -Wextra -Werror -Wno-unused-parameter -IHeaders -ISources Tests/LayoutHarness.m -framework UIKit -framework Foundation -framework QuartzCore -o "$work/LayoutHarness.app/LayoutHarness"
/usr/libexec/PlistBuddy -c 'Clear dict' "$work/LayoutHarness.app/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleIdentifier string com.yu.glassalert.layouttest' "$work/LayoutHarness.app/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleExecutable string LayoutHarness' "$work/LayoutHarness.app/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundlePackageType string APPL' "$work/LayoutHarness.app/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleVersion string 1' "$work/LayoutHarness.app/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleSupportedPlatforms array' "$work/LayoutHarness.app/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleSupportedPlatforms:0 string iPhoneSimulator' "$work/LayoutHarness.app/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :UILaunchScreen dict' "$work/LayoutHarness.app/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :UIDeviceFamily array' "$work/LayoutHarness.app/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :UIDeviceFamily:0 integer 1' "$work/LayoutHarness.app/Info.plist"
codesign --force --sign - "$work/LayoutHarness.app"
xcrun simctl install "$simulator" "$work/LayoutHarness.app"
set +e
python3 -c 'import subprocess,sys; p=subprocess.run(sys.argv[1:],stdout=subprocess.PIPE,stderr=subprocess.STDOUT,timeout=300); sys.stdout.buffer.write(p.stdout); sys.exit(p.returncode)' xcrun simctl launch --console-pty "$simulator" com.yu.glassalert.layouttest 2>&1 | tee test-results/layout-console.log
launch_status=${PIPESTATUS[0]}
set -e
if [ "$launch_status" -ne 0 ]; then
  xcrun simctl spawn "$simulator" log show --last 3m --style compact --predicate 'process == "LayoutHarness"' > test-results/layout-system.log || true
  echo "LayoutHarness launch timed out or failed: $launch_status" >&2
  exit 1
fi
container=$(xcrun simctl get_app_container "$simulator" com.yu.glassalert.layouttest data)
cp "$container/Documents/layout-report.json" test-results/layout-report.json
python3 -c 'import json; r=json.load(open("test-results/layout-report.json")); assert r["status"]=="passed" and r["checks"]>100; print(r)'
