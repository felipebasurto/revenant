#!/bin/zsh
# Check the actual app executables, including the sender's auxiliary process.
set -euo pipefail
cd "${0:a:h:h}"
root=${1:-build}

check_target() {
  local binary=$1 arch=$2 minimum=$3 actual
  # Older deployment targets use LC_VERSION_MIN_MACOSX instead of LC_BUILD_VERSION.
  actual=$(xcrun vtool -arch "$arch" -show-build "$binary" | awk '
    $1 == "cmd" { cmd = $2 }
    $1 == "minos" || (cmd == "LC_VERSION_MIN_MACOSX" && $1 == "version") { print $2 }')
  if [[ $actual != "$minimum" ]]; then
    echo "$binary ($arch) targets macOS $actual, expected $minimum" >&2
    return 1
  fi
}

receiver="$root/Revenant Receptor.app/Contents"
sender="$root/Revenant.app/Contents"
check_target "$receiver/MacOS/pantalla" x86_64 10.14.4
check_target "$receiver/MacOS/pantalla" arm64 11.0
[[ $(plutil -extract LSMinimumSystemVersion raw "$receiver/Info.plist") == 10.14.4 ]]
[[ $(plutil -extract LSMinimumSystemVersion raw "$sender/Info.plist") == 10.15 ]]
for binary in "$sender/MacOS/Revenant" "$sender/MacOS/imac-pantalla"; do
  check_target "$binary" x86_64 10.15
  check_target "$binary" arm64 11.0
done

# Catalina may lack the permission probes. Mojave only has the original TLS suite API.
check_optional_symbols() {
  xcrun nm -arch x86_64 -m "$1" | awk -v pattern="$2" '
    /\(undefined\)/ && $0 ~ pattern && !/weak external/ {
      print "Mandatory import on an older target: " $0 > "/dev/stderr"
      exit 1
    }'
}
check_optional_symbols "$sender/MacOS/Revenant" 'CG(Preflight|Request)ScreenCaptureAccess|CGVirtualDisplay|SMAppService|CATapDescription'
check_optional_symbols "$receiver/MacOS/pantalla" 'sec_protocol_options_append_tls_ciphersuite'

# These are absent on Catalina and Big Sur. A strong load command would prevent startup.
for arch in x86_64 arm64; do
  otool -arch "$arch" -l "$sender/MacOS/Revenant" | awk '
    $1 == "cmd" { cmd = $2 }
    $1 == "name" && $2 ~ /ScreenCaptureKit\.framework|libswift_Concurrency\.dylib|SwiftUICore\.framework/ && cmd != "LC_LOAD_WEAK_DYLIB" {
      print "Mandatory dependency on a newer system: " $2 > "/dev/stderr"
      exit 1
    }'
done
