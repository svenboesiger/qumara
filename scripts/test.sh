#!/usr/bin/env bash
# Runs the local test pass for Qumara (code name Ujelang). Tests run only on this Mac;
# there is no GitHub workflow for the app.
#
#   scripts/test.sh          core + app (English pass, then German snapshot pass, then both for the iPad layout) + mac + watch
#   scripts/test.sh core     only `swift test` (UjelangCore, UjelangDesign)
#   scripts/test.sh app      only xcodegen + the xcodebuild passes
#   scripts/test.sh mac      only xcodegen + a build of the Mac version (Mac Catalyst), unsigned, without tests
#   scripts/test.sh watch    only xcodegen + two builds of the Watch app and its complications, for the simulator and for
#                            devices (also 32-bit ones), unsigned, without tests
#
# The iOS app contains the Watch app, so "app" builds it, too.
#
# SIMULATOR=<device type> picks the iPhone model (default "iPhone 17 Pro"), SIMULATOR_IPAD the iPad model
# (default "iPad Pro 13-inch (M5)") for the sidebar layout's own tests (IPadLayoutTests). The app tests run on a
# simulator of their own, "Qumara Tests (<model>)", which the script creates and boots when needed:
# snapshot tests draw into the test host's window, so another app or test run brought to the front on a
# shared simulator (for example another project's UI tests) would change the images mid-run.
# Both are created on iOS $IOS_VERSION, which the snapshot images were recorded on: a newer iOS draws differently.
set -euo pipefail

cd "$(dirname "$0")/.."

MODE="${1:-all}"
SIMULATOR="${SIMULATOR:-iPhone 17 Pro}"
SIMULATOR_IPAD="${SIMULATOR_IPAD:-iPad Pro 13-inch (M5)}"
IOS_VERSION="${IOS_VERSION:-26.5}"
DERIVED_DATA=".build/DerivedData"
LOG_DIR=".build/test-logs"

case "$MODE" in
  all|core|app|mac|watch) ;;
  *) echo "usage: scripts/test.sh [core|app|mac|watch]" >&2; exit 2 ;;
esac

mkdir -p "$LOG_DIR"
RESULTS=()
FAILED=0

record() { # name, status
  RESULTS+=("$1: $2")
  case "$2" in
    passed*) ;;
    *) FAILED=1 ;;
  esac
}

# Ad-hoc signing ("-") needs no certificate or team, but gives the simulator test host
# its Keychain entitlement, so KeychainTokenStoreTests run instead of skipping.
SIGNING=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=)

summarize_xcodebuild() { # log file
  grep -E "Executed [0-9]+ tests?, with" "$1" | tail -1 || true
}

run_core() {
  echo "==> swift test"
  if swift test 2>&1 | tee "$LOG_DIR/core.log"; then
    record "swift test" "passed — $(grep -E "Test run with [0-9]+ tests?" "$LOG_DIR/core.log" | tail -1 | sed -E 's/^[^T]*//')"
  else
    record "swift test" "FAILED (log: $LOG_DIR/core.log)"
  fi
}

# Prints the UDID of this project's own test simulator for a model, creating it if needed.
test_simulator_udid() { # model
  local model="$1"
  local device_name="Qumara Tests ($model)"
  local udid
  udid=$(xcrun simctl list devices available | grep -F "    $device_name (" | head -1 \
    | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')
  if [ -z "$udid" ]; then
    local type_id runtime_id
    # The model's own name may contain parentheses, so it is compared as plain text.
    type_id=$(xcrun simctl list devicetypes | grep -F "$model (com.apple" | head -1 | sed -E 's/.*\((com\.apple[^)]*)\).*/\1/')
    if [ -z "$type_id" ]; then
      echo "No simulator model named \"$model\". Available models:" >&2
      xcrun simctl list devicetypes | grep -E "^(iPhone|iPad)" | sed -E 's/ \(com\.apple.*//' >&2
      echo "Pick one with: SIMULATOR=\"<iPhone>\" SIMULATOR_IPAD=\"<iPad>\" scripts/test.sh app" >&2
      return 1
    fi
    runtime_id=$(xcrun simctl list runtimes available | grep -F "iOS $IOS_VERSION (" | head -1 | sed -E 's/.* - (com\.apple\.[^ ]*).*/\1/')
    if [ -z "$runtime_id" ]; then
      echo "The iOS $IOS_VERSION simulator runtime is not installed (Xcode → Settings → Components)." >&2
      return 1
    fi
    echo "==> Creating simulator \"$device_name\" ($runtime_id)" >&2
    udid=$(xcrun simctl create "$device_name" "$type_id" "$runtime_id")
  fi
  xcrun simctl bootstatus "$udid" -b >/dev/null
  echo "$udid"
}

# Runs the app scheme's tests on one simulator; everything after the log name goes to xcodebuild.
run_xcodebuild() { # result name, simulator UDID, log name, xcodebuild arguments...
  local name="$1" udid="$2" log="$LOG_DIR/$3.log"
  shift 3
  echo "==> xcodebuild test: $name"
  if xcodebuild test \
      -project Ujelang.xcodeproj \
      -scheme Ujelang \
      -destination "platform=iOS Simulator,id=$udid" \
      -derivedDataPath "$DERIVED_DATA" \
      "$@" \
      "${SIGNING[@]}" 2>&1 | tee "$log"; then
    record "$name" "passed — $(summarize_xcodebuild "$log")"
  else
    record "$name" "FAILED — $(summarize_xcodebuild "$log") (log: $log)"
  fi
}

run_app() {
  local udid ipad_udid
  if ! udid=$(test_simulator_udid "$SIMULATOR"); then
    record "app tests" "FAILED (no test simulator for \"$SIMULATOR\")"
    return
  fi

  echo "==> xcodegen generate"
  if ! xcodegen generate; then
    record "xcodegen generate" "FAILED"
    return
  fi

  run_xcodebuild "app tests (en)" "$udid" app \
    -skip-testing:UjelangTests/AppStoreScreenshotGeneratorTests \
    -skip-testing:UjelangTests/IPadLayoutTests

  # The German snapshots need the whole test process in German; the English pass skips them.
  run_xcodebuild "app tests (de)" "$udid" app-de \
    -testLanguage de -testRegion CH \
    -only-testing:UjelangTests/SnapshotTests/testOverviewViewDemoModeGerman \
    -only-testing:UjelangTests/SnapshotTests/testWelcomeViewGerman \
    -only-testing:UjelangTests/SnapshotTests/testAlertsWeeklySummaryGerman \
    -only-testing:UjelangTests/SnapshotTests/testAlertsNewKindsGerman \
    -only-testing:UjelangTests/SnapshotTests/testDashboardCardsGerman \
    -only-testing:UjelangTests/SnapshotTests/testVisitorLogGerman \
    -only-testing:UjelangTests/SnapshotTests/testPageDetailDemoGerman \
    -only-testing:UjelangTests/SnapshotTests/testBestTimesDemoGerman \
    -only-testing:UjelangTests/SnapshotTests/testPageSpeedDemoGerman \
    -only-testing:UjelangTests/SnapshotTests/testVisitorMapDemoGerman \
    -only-testing:UjelangTests/SnapshotTests/testWallDisplayDemoGerman \
    -only-testing:UjelangTests/SnapshotTests/testWallSetupSheetGerman \
    -only-testing:UjelangTests/SnapshotTests/testCampaignLinkBuilderGerman \
    -only-testing:UjelangTests/SnapshotTests/testCampaignReportDemoGerman \
    -only-testing:UjelangTests/SnapshotTests/testSummaryCardDemoGerman \
    -only-testing:UjelangTests/SnapshotTests/testTargetCardDemoGerman \
    -only-testing:UjelangTests/SnapshotTests/testReportPagesDemoGerman \
    -only-testing:UjelangTests/SnapshotTests/testReportPagesFullGerman \
    -only-testing:UjelangTests/SnapshotTests/testBreakdownShareCardGerman \
    -only-testing:UjelangTests/SnapshotTests/testYearInReviewGerman \
    -only-testing:UjelangTests/SnapshotTests/testSettingsViewGerman \
    -only-testing:UjelangTests/SnapshotTests/testFavouritesAndGroupsGerman \
    -only-testing:UjelangTests/SnapshotTests/testWidgetsGerman \
    -only-testing:UjelangTests/WatchSnapshotTests/testWatchScreensGerman \
    -only-testing:UjelangTests/WatchSnapshotTests/testWatchComplicationsGerman \
    -only-testing:UjelangTests/MacTests/testAlertsScreenOnTheMacGerman \
    -only-testing:UjelangTests/FoldLayoutTests/testDuoLayoutGerman

  if ! ipad_udid=$(test_simulator_udid "$SIMULATOR_IPAD"); then
    record "iPad layout tests" "FAILED (no test simulator for \"$SIMULATOR_IPAD\")"
    return
  fi
  run_xcodebuild "iPad layout tests (en)" "$ipad_udid" ipad \
    -only-testing:UjelangTests/IPadLayoutTests
  run_xcodebuild "iPad layout tests (de)" "$ipad_udid" ipad-de \
    -testLanguage de -testRegion CH \
    -only-testing:UjelangTests/IPadLayoutTests/testSidebarLayoutGerman
}

# What the Mac version does differently is tested on the simulator (MacTests); this only shows that it builds.
run_mac() {
  local log="$LOG_DIR/mac.log"
  echo "==> xcodegen generate"
  if ! xcodegen generate; then
    record "xcodegen generate" "FAILED"
    return
  fi
  echo "==> xcodebuild build: Mac"
  if xcodebuild build \
      -project Ujelang.xcodeproj \
      -scheme Ujelang \
      -destination "platform=macOS,variant=Mac Catalyst" \
      -derivedDataPath "$DERIVED_DATA" \
      CODE_SIGNING_ALLOWED=NO 2>&1 | tee "$log"; then
    record "Mac build" "passed"
  else
    record "Mac build" "FAILED (log: $log)"
  fi
  # Xcode registers what it built, and macOS would offer the unsigned app for qumara:// links and its widgets.
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
    -u "$PWD/$DERIVED_DATA/Build/Products/Debug-maccatalyst/Ujelang.app" >/dev/null 2>&1 || true
}

build_watch() { # result name, platform, log name
  local name="$1" log="$LOG_DIR/$3.log"
  echo "==> xcodebuild build: $name"
  if xcodebuild build \
      -project Ujelang.xcodeproj \
      -scheme QumaraWatch \
      -destination "generic/platform=$2" \
      -derivedDataPath "$DERIVED_DATA" \
      CODE_SIGNING_ALLOWED=NO 2>&1 | tee "$log"; then
    record "$name" "passed"
  else
    record "$name" "FAILED (log: $log)"
  fi
}

run_watch() {
  echo "==> xcodegen generate"
  if ! xcodegen generate; then
    record "xcodegen generate" "FAILED"
    return
  fi
  build_watch "Watch build (simulator)" "watchOS Simulator" watch
  # The simulator is 64-bit only; Watches before Series 9 are not.
  build_watch "Watch build (device, with arm64_32)" "watchOS" watch-device
}

case "$MODE" in all|core) run_core ;; esac
case "$MODE" in all|app) run_app ;; esac
case "$MODE" in all|mac) run_mac ;; esac
case "$MODE" in all|watch) run_watch ;; esac

echo
echo "==> Summary"
for line in "${RESULTS[@]}"; do echo "  $line"; done
if [ "$FAILED" -ne 0 ]; then
  echo "TESTS FAILED"
  exit 1
fi
echo "ALL PASSED"
