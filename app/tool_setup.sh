#!/bin/bash
# Creates the Flutter project shell in a short path, then copies it back here.
set -e
SRC="$(cd "$(dirname "$0")" && pwd)"; D=/c/Users/mugha/dev-tools; W=$D/work/offline_share
export JAVA_HOME='C:\Users\mugha\dev-tools\jdk\jdk-17.0.21.1+2' ANDROID_HOME='C:\Users\mugha\dev-tools\android-sdk'
export PATH="$D/flutter-sdk/flutter/bin:$PATH"
mkdir -p $D/work
flutter --disable-analytics >/dev/null 2>&1 || true
flutter config --android-sdk "$ANDROID_HOME" --jdk-dir "$JAVA_HOME" >/dev/null
[ -d $W ] || (cd $D/work && flutter create --platforms=android --org com.offlineshare --project-name offline_share offline_share | tail -3)
cd $W && rm -f test/widget_test.dart
cp -r "$SRC/lib" "$SRC/test" .
flutter pub add crypto cryptography basic_utils path path_provider 2>&1 | tail -3
K=android/app/src/main/kotlin; rm -rf $K; mkdir -p $K/com/offlineshare/app
cp "$SRC"/native/kotlin/*.kt $K/com/offlineshare/app/
cp "$SRC/native/AndroidManifest.xml" android/app/src/main/AndroidManifest.xml
cat android/app/build.gradle.kts
