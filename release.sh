#!/bin/zsh
# ./release.sh --asc for a notarized release. Alternatively pass notarytool credentials.
# With no arguments this creates a signed local test archive only.
set -euo pipefail
cd "${0:a:h}"
./build.sh
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' build/Revenant.app/Contents/Info.plist)
name=Revenant-$version
folder=build/release/$name
rm -rf build/release && mkdir -p "$folder/Avanzado"
ditto build/Revenant.app "$folder/Revenant.app"
ditto "build/Revenant Receptor.app" "$folder/Revenant Receptor.app"
cp LICENSE local.imacpantalla.receiver.plist local.imacpantalla.awdl.plist "$folder/Avanzado/"
cp docs/Guia-Revenant.pdf "$folder/"

# Without this entitlement the hardened runtime may leave the sound out.
cat > build/release/sound.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.device.audio-input</key><true/></dict></plist>
PLIST
sign() { codesign --force --options runtime --timestamp --sign "Developer ID Application" "$@"; }
sign "$folder/Revenant.app/Contents/MacOS/imac-pantalla"
sign --entitlements build/release/sound.plist "$folder/Revenant.app"
sign "$folder/Revenant Receptor.app"
./tests/architectures.sh "$folder"

pack() { rm -f "build/release/$name.zip"; ditto -c -k --norsrc --noextattr --noqtn --keepParent "$folder" "build/release/$name.zip"; }
pack
if (( $# )); then
  if [[ $1 == --asc ]]; then
    asc notarization submit --file "build/release/$name.zip" --wait
  else
    xcrun notarytool submit "build/release/$name.zip" --wait "$@"
  fi
  for app in "$folder"/*.app; do
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    codesign --verify --deep --strict "$app"
  done
  pack
fi
shasum -a 256 "build/release/$name.zip"
