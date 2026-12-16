#!/usr/bin/env bash
# Runs the same checks as CI on your own Mac, so nothing has to leave your machine.
# Needs: JDK 21, Android SDK (ANDROID_HOME set, or local.properties), Xcode, XcodeGen.
set -euo pipefail
cd "$(dirname "$0")/.."

echo "==> Shared tests (JVM) and Android debug build"
./gradlew :shared:jvmTest :androidApp:assembleDebug

echo "==> Shared tests on the iOS simulator"
./gradlew :shared:iosSimulatorArm64Test

echo "==> iOS app build"
(cd iosApp && xcodegen generate)
xcodebuild build \
  -project iosApp/Lucent.xcodeproj \
  -scheme Lucent \
  -configuration Debug \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO \
  -quiet

echo "All M0 checks passed."
