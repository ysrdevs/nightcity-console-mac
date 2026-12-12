#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
TEST_DIR="$(mktemp -d)"
trap 'rm -rf "$TEST_DIR"' EXIT
swiftc launcher/Sources/NativeRuntimeManifest.swift launcher/Sources/GOGInstallation.swift launcher/Sources/NativeRuntimeInstallation.swift \
  launcher/Sources/NativeRuntimeCommand.swift launcher/Sources/NativeRuntimeLaunch.swift launcher/Sources/PluginScriptStager.swift \
  launcher/Sources/NativePackageProfiles.swift launcher/Sources/NativeModFiles.swift launcher/Sources/NativeModPackages.swift \
  launcher/Sources/NativeModProfiles.swift tests/NativeModProfilesTests.swift -o "$TEST_DIR/native-mod-profile-tests"
"$TEST_DIR/native-mod-profile-tests"
