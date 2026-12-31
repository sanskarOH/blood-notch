#!/bin/sh
# Tests, builds, and packs build/Notch-<version>.dmg with its checksum. It publishes nothing.
set -eu
cd "$(dirname "$0")"
./test.sh
./build.sh
codesign --verify --strict build/Notch.app
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" resources/Info.plist)
dmg=build/Notch-$version.dmg
work=$(mktemp -d)
disk=$work/disk
mounted=
trap '[ -n "$mounted" ] && hdiutil detach -quiet "$mounted"; rm -rf "$work"' EXIT
mkdir -p "$disk/.background"
cp -R build/Notch.app "$disk/"
ln -s /Applications "$disk/Applications"
cp resources/dmg/background.tiff "$disk/.background/background.tiff"
# Finder keeps the window's look in the image itself, so it lays out a copy that can be written, which
# is then packed. Finder finds the disk by its name, so another disk called Notch would get in the way.
if [ -e /Volumes/Notch ]; then echo "release: eject the disk called Notch first" >&2; exit 1; fi
hdiutil create -quiet -ov -volname Notch -fs HFS+ -srcfolder "$disk" -format UDRW "$work/rw.dmg"
hdiutil attach -quiet -readwrite -noverify -noautoopen "$work/rw.dmg"
mounted=/Volumes/Notch
# macOS asks once whether this terminal may control Finder.
osascript -e '
tell application "Finder" to tell disk "Notch"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set bounds of container window to {200, 120, 840, 548}
    set o to icon view options of container window
    set arrangement of o to not arranged
    set icon size of o to 128
    set text size of o to 13
    set background picture of o to file ".background:background.tiff"
    set position of item "Notch.app" of container window to {170, 190}
    set position of item "Applications" of container window to {470, 190}
    close
    open
    update without registering applications
    delay 1
    close
end tell'
# Added once mounted, as hdiutil leaves it out of a folder it copies, and after Finder, which would
# write over the flag.
cp resources/Notch.icns "$mounted/.VolumeIcon.icns"
SetFile -a C "$mounted"
rm -rf "$mounted/.fseventsd"
sync
hdiutil detach -quiet "$mounted"
mounted=
hdiutil convert -quiet -ov "$work/rw.dmg" -format UDZO -o "$dmg"
(cd build && shasum -a 256 "Notch-$version.dmg" | tee "Notch-$version.dmg.sha256")
