#!/bin/sh
# Builds build/Notch.app.
set -eu
cd "$(dirname "$0")"
app=build/Notch.app/Contents
mkdir -p "$app/MacOS"
blood build -o "$app/MacOS/notch"
cp resources/Info.plist "$app/Info.plist"
mkdir -p "$app/Resources"
# Emptied first, so a font that was taken out does not stay in the app.
rm -rf "$app/Resources/fonts"
cp -R resources/fonts resources/Notch.icns LICENSE "$app/Resources/"
# Loaded by /usr/bin/perl, not by the app; see native/media.m.
clang -O2 -fobjc-arc -dynamiclib native/helper/nowplaying.m -o "$app/Resources/playing.dylib" -framework AppKit
# Blood's own library is built in, so its notices go along.
blood_home=$(dirname "$(command -v blood)")/../default
for f in THIRD-PARTY-NOTICES.md UNICODE-LICENSE.txt LICENSE; do
    [ -f "$blood_home/$f" ] && cp "$blood_home/$f" "$app/Resources/Blood-$f"
done
# Signed by a certificate, a rebuilt app is still the same app to macOS and keeps its permissions.
if security find-certificate -c "Notch Local Signing" >/dev/null 2>&1; then id="Notch Local Signing"; else id=-; fi
# A signing that was interrupted leaves this behind, and it would spoil the next signature.
rm -f "$app/MacOS/"*.cstemp "$app/Resources/"*.cstemp
codesign --force --sign "$id" "$app/Resources/playing.dylib"
codesign --force --sign "$id" build/Notch.app
