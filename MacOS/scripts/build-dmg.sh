#!/bin/bash
# Build a local, ad-hoc signed macOS release and package it as a DMG.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
BUILD="$ROOT/build"
DIST="$ROOT/dist"
APP="$BUILD/Build/Products/Release/Smotri.app"
DMG="$DIST/Smotri.dmg"

xcodebuild -project Smotri.xcodeproj -scheme Smotri \
  -configuration Release -destination 'platform=macOS' \
  -derivedDataPath "$BUILD" \
  CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO \
  clean build

test -d "$APP"
codesign --verify --deep --strict "$APP"
mkdir -p "$DIST"
STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT
ditto "$APP" "$STAGING/Smotri.app"
ln -s /Applications "$STAGING/Applications"
hdiutil create -volname Smotri -srcfolder "$STAGING" \
  -format UDZO -ov "$DMG"
hdiutil verify "$DMG"
printf '\nDMG: %s\n' "$DMG"
