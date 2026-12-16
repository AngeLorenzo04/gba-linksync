#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "==> Building Android release APK via cached Docker volume (no slow image export)..."
docker run --rm \
  -v "$ROOT_DIR:/work" \
  -v "gba-linksync-android-sdk-v2:/opt/android-sdk-extra" \
  -v "gba-linksync-gradle-cache:/root/.gradle" \
  -v "gba-linksync-pub-cache:/root/.pub-cache" \
  -w /work/app \
  ghcr.io/cirruslabs/flutter:stable \
  bash -lc '
    set -e
    # Initialize persistent Android SDK volume once (copies base SDK + installs NDK/CMake/API 36)
    if [ ! -d /opt/android-sdk-extra/ndk/28.2.13676358 ] || [ ! -d /opt/android-sdk-extra/platforms/android-36 ]; then
      echo "==> Populating persistent Android SDK volume (one-time)..."
      cp -an /opt/android-sdk-linux/. /opt/android-sdk-extra/
      yes | /opt/android-sdk-extra/cmdline-tools/latest/bin/sdkmanager --sdk_root=/opt/android-sdk-extra --licenses >/dev/null || true
      /opt/android-sdk-extra/cmdline-tools/latest/bin/sdkmanager --sdk_root=/opt/android-sdk-extra \
        "ndk;28.2.13676358" "cmake;3.22.1" "platforms;android-36"
    fi

    export ANDROID_HOME=/opt/android-sdk-extra
    export ANDROID_SDK_ROOT=/opt/android-sdk-extra
    flutter config --android-sdk /opt/android-sdk-extra >/dev/null
    flutter pub get
    flutter build apk --release --target-platform android-arm64
  '

# Restore host user ownership on all project files touched by Docker
docker run --rm -v "$ROOT_DIR:/work" alpine chown -R "$(id -u):$(id -g)" /work/app 2>/dev/null || true

APK_PATH="$ROOT_DIR/app/build/app/outputs/flutter-apk/app-release.apk"
echo ""
echo "✓ APK Android pronto: $APK_PATH"
ls -lh "$APK_PATH"
