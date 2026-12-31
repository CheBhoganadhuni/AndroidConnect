#!/bin/bash
# Tests the Mac's connection code against the phone's real server code, with no phone needed.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
source "$ROOT/scripts/java_home.sh"
(cd "$ROOT/AndroidApp" && ./gradlew -q compileDebugUnitTestKotlin)
APP="$ROOT/AndroidApp/app/build/tmp/kotlin-classes"
JARS="$(find ~/.gradle/caches/modules-2 -name 'json-20240303.jar' -o -name 'kotlin-stdlib-2.0.21.jar' | tr '\n' ':')"
printf '%s' "'$JAVA_HOME/bin/java' -cp '$APP/debugUnitTest:$APP/debug:$JARS' com.connect.androidconnect.core.LivePhoneKt" > "$WORK/phone.cmd"
cd "$ROOT/MacApp" && swift build -c release --product LinkTest 2>&1 | grep -E 'error|warning: unused|Compiling|Build' | tail -5
"$(swift build -c release --show-bin-path)/LinkTest" "$WORK/phone.cmd" "$WORK" "${1:-58102}"
