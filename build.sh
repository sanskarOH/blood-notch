#!/bin/sh
# Builds build/Notch.app.
set -eu
cd "$(dirname "$0")"
app=build/Notch.app/Contents
mkdir -p "$app/MacOS"
blood build -o "$app/MacOS/notch"
cp Info.plist "$app/Info.plist"
mkdir -p "$app/Resources"
cp -R fonts "$app/Resources/"
# Signed by a certificate, a rebuilt app is still the same app to macOS and keeps its permissions.
if security find-certificate -c "Notch Local Signing" >/dev/null 2>&1; then id="Notch Local Signing"; else id=-; fi
codesign --force --sign "$id" build/Notch.app
