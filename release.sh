#!/bin/sh
# Tests, builds, and packs build/Notch-<version>.dmg with its checksum. It publishes nothing.
set -eu
cd "$(dirname "$0")"
./test.sh
./build.sh
codesign --verify --strict build/Notch.app
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" resources/Info.plist)
dmg=build/Notch-$version.dmg
disk=$(mktemp -d)
trap 'rm -rf "$disk"' EXIT
cp -R build/Notch.app "$disk/"
ln -s /Applications "$disk/Applications"
hdiutil create -quiet -ov -volname Notch -srcfolder "$disk" -format UDZO "$dmg"
(cd build && shasum -a 256 "Notch-$version.dmg" | tee "Notch-$version.dmg.sha256")
