---
trigger: always_on
description: Procedures for compiling, packaging, and deploying French Core Playground for Windows and Android without wiping user data.
---

# Windows & Android Build & Deployment Rules

## 1. Android Deployment (In-Place Reinstall)
- **DO NOT** use `flutter install`: it uninstalls the app first, wiping local SRS progress, SharedPreferences, and Firebase auth sessions.
- **DO** use `adb -s <device_id> install -r build/app/outputs/flutter-apk/app-release.apk` to preserve user data.

## 2. Windows Release Builds & Firebase C++ SDK
- Before running `flutter build windows --release`, verify `firebase_cpp_sdk_windows\include\firebase\version.h` exists (or extract `firebase_cpp_sdk_windows_13.11.0.zip` if present in the project root).
- If neither exists, **STOP and warn the user** before building so CMake does not fail with a 404 download error.
- Set `$env:FIREBASE_CPP_SDK_DIR = "$PWD\firebase_cpp_sdk_windows"` before compiling Windows release builds.

## 3. Release Artifacts & Disk Safety
- Package Windows runner builds to `releases/Windows/FrenchCorePlayground_Windows.zip` and Android APKs to `releases/Android/app-release.apk` + `releases/Android/FrenchCorePlayground_Android.zip`.
- Keep `build/` between routine builds for incremental speed unless `flutter clean` is explicitly requested.
- Never delete `releases/`, `data_cache/master_fr.db`, `assets/`, or user progress files during cleanup.
