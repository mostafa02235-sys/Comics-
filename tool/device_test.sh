#!/usr/bin/env bash
# Runs on an Android emulator in CI:
#  1. the end-to-end integration test (debug build, real ML Kit on device)
#  2. installs the RELEASE COMICS-STUDIO.apk and checks that it launches.
set -euo pipefail

adb wait-for-device
echo "== Device: $(adb shell getprop ro.product.model) / Android $(adb shell getprop ro.build.version.release) / ABIs $(adb shell getprop ro.product.cpu.abilist)"

echo "== 1. Integration test"
# Screenshots of the real UI while the test drives it (uploaded as artifact).
mkdir -p screenshots
( n=0; while [ $n -lt 80 ]; do adb exec-out screencap -p > "screenshots/shot_$(printf %03d $n).png" 2>/dev/null || true; n=$((n+1)); sleep 1.5; done ) &
SHOTS_PID=$!
# The test downloads ML Kit's translation model over the emulator's network,
# which occasionally stalls; one retry tells a flaky network from a real bug.
if ! flutter test integration_test/app_flow_test.dart -d emulator-5554 --reporter expanded; then
  echo "::warning::Integration test failed once; retrying (model download can be slow on CI)"
  flutter test integration_test/app_flow_test.dart -d emulator-5554 --reporter expanded
fi

kill $SHOTS_PID 2>/dev/null || true
echo "== 2. Release APK install + launch"
adb uninstall com.comics.studio >/dev/null 2>&1 || true
adb install -r COMICS-STUDIO.apk
adb logcat -c
adb shell monkey -p com.comics.studio -c android.intent.category.LAUNCHER 1
sleep 30
PID=$(adb shell pidof com.comics.studio || true)
adb logcat -d -s flutter AndroidRuntime ActivityManager:I | grep -iE "comics|flutter|FATAL" | tail -40 || true
if adb logcat -d | grep -q "FATAL EXCEPTION"; then
  echo "::error::The release APK crashed on launch"
  exit 1
fi
if [ -z "$PID" ]; then
  echo "::error::The release APK is not running after launch"
  exit 1
fi
adb shell dumpsys activity activities | grep -m2 -E "ResumedActivity" || true
adb exec-out screencap -p > screenshots/release_launch.png || true
echo "Release APK installed and running (pid $PID)"
