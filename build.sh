#!/bin/sh
# Builds build/Notch.app.
set -eu
cd "$(dirname "$0")"
app=build/Notch.app/Contents
mkdir -p "$app/MacOS"
blood build -o "$app/MacOS/notch"
cp Info.plist "$app/Info.plist"
codesign --force --sign - build/Notch.app
