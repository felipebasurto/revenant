#!/bin/zsh
# Exercise Core Foundation language selection in temporary copies of each bundle's resources.
set -euo pipefail
cd "${0:a:h:h}"
root=${1:-build}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
xcrun swiftc Localization.swift tests/LocalizationTest.swift -o "$tmp/probe"
for name in "Revenant" "Revenant Receptor"; do
  src="$root/$name.app/Contents"
  dst="$tmp/$name.app/Contents"
  mkdir -p "$dst/MacOS"
  cp "$src/Info.plist" "$dst/"
  cp -R "$src/Resources" "$dst/"
  exe="$dst/MacOS/$(plutil -extract CFBundleExecutable raw "$dst/Info.plist")"
  cp "$tmp/probe" "$exe"
  "$exe" es -AppleLanguages '(es-MX, en-US)'
  "$exe" en -AppleLanguages '(en-GB, es-ES)'
  "$exe" es -AppleLanguages '(fr-FR, es-ES)'
  "$exe" en -AppleLanguages '(ja-JP)'
done
