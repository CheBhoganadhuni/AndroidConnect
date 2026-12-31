#!/bin/bash
# Builds the Android app ready to attach to a GitHub release. It lands in dist/.
# The version comes from AndroidApp/app/build.gradle.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
source "$ROOT/scripts/java_home.sh"
VERSION="$(sed -n 's/.*versionName "\(.*\)".*/\1/p' "$ROOT/AndroidApp/app/build.gradle")"

echo "Building Android Connect $VERSION for Android…"
cd "$ROOT/AndroidApp"
./gradlew testDebugUnitTest assembleRelease
mkdir -p "$ROOT/dist"
APK="$ROOT/dist/AndroidConnect-v$VERSION.apk"
cp app/build/outputs/apk/release/app-release.apk "$APK"
echo "Done:"
echo "  $APK"
