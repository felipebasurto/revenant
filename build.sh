#!/bin/zsh
# Builds universal versions of Revenant and Revenant Receptor into build/.
set -euo pipefail
cd "${0:a:h}"

# Icon, shared by both apps.
rm -rf build/AppIcon.iconset && mkdir -p build/AppIcon.iconset
xcrun swift icon.swift build/icon.png
for n in 16 32 128 256 512; do
  sips -z $n $n build/icon.png --out build/AppIcon.iconset/icon_${n}x${n}.png >/dev/null
  sips -z $((n*2)) $((n*2)) build/icon.png --out build/AppIcon.iconset/icon_${n}x${n}@2x.png >/dev/null
done
iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns

bundle() {  # name, bundle id, executable, extra plist keys
  local app="build/$1.app"
  rm -rf "$app"
  mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  cp build/AppIcon.icns "$app/Contents/Resources/"
  for lang in en es; do
    local dir="$app/Contents/Resources/$lang.lproj"
    mkdir -p "$dir"
    cp "Resources/$lang.lproj/Localizable.strings" "$dir/"
    if [[ $2 == local.imacpantalla.sender ]]; then
      cp "Resources/$lang.lproj/InfoPlist.strings" "$dir/"
    else
      cp "Resources/$lang.lproj/ReceiverInfoPlist.strings" "$dir/InfoPlist.strings"
    fi
  done
  cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>$1</string>
<key>CFBundleIdentifier</key><string>$2</string>
<key>CFBundleExecutable</key><string>$3</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleShortVersionString</key><string>1.3</string>
<key>CFBundleVersion</key><string>7</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>NSHighResolutionCapable</key><true/>
$4
</dict></plist>
EOF
}

# Mojave 10.14.4 ships the Swift runtime. Apple silicon starts at Big Sur.
receiver="build/Revenant Receptor.app"
bundle "Revenant Receptor" local.imacpantalla.receiver pantalla "<key>LSMinimumSystemVersion</key><string>10.14.4</string>
<key>NSBonjourServices</key><array><string>_revenant._tcp</string></array>
<key>NSLocalNetworkUsageDescription</key><string>Revenant Receptor uses the local network to receive the screen and sound from your other Mac.</string>"
cp Receiver.swift build/main.swift   # top-level code must live in main.swift
for target in x86_64-apple-macos10.14.4 arm64-apple-macos11.0; do
  for part in blocks sound; do
    xcrun clang -O3 -c -target "$target" "$part.c" -o "build/$part.o"
  done
  xcrun swiftc -O -swift-version 5 -module-name pantalla -target "$target" -import-objc-header Receiver.h \
    Localization.swift Link.swift Patch.swift SoundDevice.swift SoundPlayer.swift build/main.swift \
    build/blocks.o build/sound.o -o "build/receiver-${target%%-*}"
done
lipo -create build/receiver-arm64 build/receiver-x86_64 -output "$receiver/Contents/MacOS/pantalla"
rm build/receiver-arm64 build/receiver-x86_64

# The sender runs on Apple silicon and Intel alike.
bundle "Revenant" local.imacpantalla.sender Revenant "<key>LSUIElement</key><true/>
<key>LSMinimumSystemVersion</key><string>10.15</string>
<key>NSBonjourServices</key><array><string>_revenant._tcp</string></array>
<key>NSLocalNetworkUsageDescription</key><string>Revenant uses the local network to find your other Mac and send it your screen.</string>
<key>NSAudioCaptureUsageDescription</key><string>Revenant captures audio so you can play it through the speakers on your other Mac.</string>"
cp brand/menubar.svg "build/Revenant.app/Contents/Resources/"
cp App.swift build/main.swift
for target in x86_64-apple-macos10.15 arm64-apple-macos11.0; do
  arch=${target%%-*}
  xcrun clang -O3 -c -target "$target" blocks.c -o build/blocks.o
  xcrun clang -O2 -target "$target" held.c -o "build/helper-$arch"
  xcrun swiftc -O -swift-version 5 -target "$target" -import-objc-header VirtualDisplay.h \
    Localization.swift Link.swift Patch.swift SoundDevice.swift SoundCapture.swift LegacyCapture.swift Sender.swift \
    Updates.swift ClassicSettings.swift build/main.swift build/blocks.o -o "build/sender-$arch"
done
lipo -create build/sender-arm64 build/sender-x86_64 -output "build/Revenant.app/Contents/MacOS/Revenant"
# Kept under this name: the MacBook's AirDrop service looks for it.
lipo -create build/helper-arm64 build/helper-x86_64 -output "build/Revenant.app/Contents/MacOS/imac-pantalla"
rm build/main.swift build/blocks.o build/sound.o build/sender-{arm64,x86_64} build/helper-{arm64,x86_64}

# A stable signature keeps the permissions granted to each app across rebuilds.
sign() {
  local identity=$(security find-identity -v -p codesigning | grep -m1 "$1" | awk '{print $2}')
  codesign --force --sign "${identity:--}" "$2"
}
sign "Developer ID Application" "$receiver"
sign "Apple Development" "build/Revenant.app/Contents/MacOS/imac-pantalla"
sign "Apple Development" "build/Revenant.app"
