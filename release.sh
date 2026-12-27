#!/bin/zsh
# Packs a release: both apps signed for any Mac and, given credentials for notarytool, checked by Apple.
# The folder inside the zip looks like this one after ./build.sh, so that the same instructions work in both.
# Usage: ./release.sh [--keychain-profile name | --key file --key-id id --issuer id]
set -euo pipefail
cd "${0:a:h}"
./build.sh
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' build/Revenant.app/Contents/Info.plist)
name=Revenant-$version
folder=build/release/$name
rm -rf build/release && mkdir -p $folder/build
ditto build/Revenant.app $folder/build/Revenant.app
ditto "build/Revenant Receptor.app" "$folder/build/Revenant Receptor.app"
cp LICENSE herramientas.sh local.imacpantalla.receiver.plist local.imacpantalla.awdl.plist $folder/

# Without this entitlement the hardened runtime may leave the sound out.
cat > build/release/sound.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.device.audio-input</key><true/></dict></plist>
PLIST
sign() { codesign --force --options runtime --timestamp --sign "Developer ID Application" "$@"; }
sign $folder/build/Revenant.app/Contents/MacOS/imac-pantalla
sign --entitlements build/release/sound.plist $folder/build/Revenant.app
sign "$folder/build/Revenant Receptor.app"

pack() { rm -f build/release/$name.zip; ditto -c -k --norsrc --noextattr --noqtn --keepParent $folder build/release/$name.zip; }
pack
if (( $# )); then
  xcrun notarytool submit build/release/$name.zip --wait "$@"
  for app in $folder/build/*.app; do xcrun stapler staple $app; done
  pack
fi
shasum -a 256 build/release/$name.zip
