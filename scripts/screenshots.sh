#!/usr/bin/env bash
# Generates the App Store screenshots in English and German into docs/app-store/screenshots/<version>/.
# Uses the same simulators as scripts/test.sh; run that first if they don't exist yet.
#
#   scripts/screenshots.sh                 both languages, both simulators
#   scripts/screenshots.sh en|de           one language
#   scripts/screenshots.sh iphone|ipad     one simulator, also after a language ("de ipad"): "ipad" makes the iPad
#                                          pictures with the sidebar, "iphone" all others, also 4 for the iPad
set -euo pipefail

cd "$(dirname "$0")/.."

SIMULATOR="${SIMULATOR:-iPhone 17 Pro}"
SIMULATOR_IPAD="${SIMULATOR_IPAD:-iPad Pro 13-inch (M5)}"
IOS_VERSION="${IOS_VERSION:-26.5}" # as in scripts/test.sh; without it xcodebuild looks for the newest iOS
APP=".build/DerivedData/Build/Products/Debug-iphonesimulator/Ujelang.app"
GERMAN="$APP/de.lproj/Localizable.strings"
BACKUP=".build/Localizable-de.strings.backup"

LANGUAGES=""
MODELS=()
for argument in "$@"; do
  case "$argument" in
    en|de) LANGUAGES="$LANGUAGES $argument" ;;
    iphone) MODELS+=("$SIMULATOR") ;;
    ipad) MODELS+=("$SIMULATOR_IPAD") ;;
    *) echo "usage: scripts/screenshots.sh [en|de] [iphone|ipad]" >&2; exit 2 ;;
  esac
done
[ "${#MODELS[@]}" -gt 0 ] || MODELS=("$SIMULATOR" "$SIMULATOR_IPAD")

xcode() { # action, simulator model, further arguments
  local action="$1" model="$2"
  shift 2
  TEST_RUNNER_UJELANG_GENERATE_SCREENSHOTS=1 xcodebuild "$action" \
    -project Ujelang.xcodeproj \
    -scheme Ujelang \
    -destination "platform=iOS Simulator,name=Qumara Tests ($model),OS=$IOS_VERSION" \
    -derivedDataPath .build/DerivedData \
    "$@" CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=
}

sign() { codesign --force --sign - --preserve-metadata=identifier,entitlements,flags "$APP"; }

# The widget pictures are drawn inside the app, which lacks the widget extension's translations. They are added
# to the built app for the German run only and taken out again.
add_widget_texts() {
  cp "$GERMAN" "$BACKUP"
  trap restore_texts EXIT
  python3 -I - "$GERMAN" "$APP/PlugIns/UjelangWidget.appex/de.lproj/Localizable.strings" <<'PY'
import plistlib, sys
app, widget = (plistlib.load(open(path, "rb")) for path in sys.argv[1:])
plistlib.dump({**widget, **app}, open(sys.argv[1], "wb"), fmt=plistlib.FMT_BINARY)
PY
  sign
}

restore_texts() {
  [ -f "$BACKUP" ] || return 0
  mv "$BACKUP" "$GERMAN"
  sign
}

xcodegen generate
xcode build-for-testing "${MODELS[0]}"

for language in ${LANGUAGES:-en de}; do
  case "$language" in
    en) region=US ;;
    de) region=DE; add_widget_texts ;;
  esac
  for model in "${MODELS[@]}"; do
    xcode test-without-building "$model" \
      -testLanguage "$language" -testRegion "$region" \
      -only-testing:UjelangTests/AppStoreScreenshotGeneratorTests
  done
done
