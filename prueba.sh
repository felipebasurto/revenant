#!/bin/zsh
# Checks blocks and sound, and measures the delay on this Mac alone, about 35 s. For a moment there is an extra display,
# and everything that moves is there: nothing shows on this Mac's own screen. Nothing is heard, either.
set -euo pipefail
cd "${0:a:h}"
work=$(mktemp -d)
trap 'kill $receiver 2>/dev/null || true; rm -rf $work' EXIT
arch=$(uname -m)
receiver=
flags=(-O -swift-version 5 -target $arch-apple-macos14.0 )
for part in blocks sound; do xcrun clang -O3 -c -target $arch-apple-macos14.0 $part.c -o $work/$part.o; done
printf '#import "%s"\n' $PWD/VirtualDisplay.h $PWD/sound.h > $work/test.h
mkdir $work/receiver $work/test
cp Receiver.swift $work/receiver/main.swift
cp prueba.swift $work/test/main.swift
xcrun swiftc $flags -import-objc-header Receiver.h Localization.swift Link.swift Patch.swift SoundDevice.swift SoundPlayer.swift \
  $work/receiver/main.swift $work/blocks.o $work/sound.o -o $work/pantalla &
xcrun swiftc $flags -import-objc-header $work/test.h Localization.swift Link.swift Patch.swift SoundDevice.swift SoundCapture.swift LegacyCapture.swift Sender.swift \
  $work/test/main.swift $work/blocks.o $work/sound.o -o $work/prueba
wait $!
if [[ ${1:-} == --cable ]]; then
  "$work/prueba" --cable
  exit 0
fi
$work/prueba bloques
$work/pantalla --prueba 2> $work/receiver.log &
receiver=$!
# These arguments win over the saved settings, and change nothing.
$work/prueba --prueba -mirror NO -sound YES -address 127.0.0.1
echo "— Receptor"
grep -E 'decoded|patched|bad|failed|sound' $work/receiver.log || true
