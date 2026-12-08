#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "$0")" && pwd)"
output_dir="${1:-$project_dir/outputs}"
build_dir="$(mktemp -d "${TMPDIR:-/tmp}/lookup-bezels.XXXXXXXX")"
trap 'rm -rf -- "$build_dir"' EXIT

sdk_path="$(xcrun --sdk macosx --show-sdk-path)"
swiftc_path="$(xcrun --sdk macosx --find swiftc)"
swift_options=(-sdk "$sdk_path" -swift-version 6 -module-cache-path "$build_dir/modules" -parse-as-library)
bundle_name="LookUp Bezels.app"
bundle="$build_dir/$bundle_name"
login_bundle="$bundle/Contents/Library/LoginItems/BezelLogin.app"

mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "$login_bundle/Contents/MacOS"
cp "$project_dir/Resources/Info.plist" "$bundle/Contents/Info.plist"
cp "$project_dir/LoginItem/Info.plist" "$login_bundle/Contents/Info.plist"

"$swiftc_path" "${swift_options[@]}" -target "$(uname -m)-apple-macosx14.0" \
    "$project_dir/Tools/MakeIcon.swift" -o "$build_dir/make-icon"
"$build_dir/make-icon" "$bundle/Contents/Resources/AppIcon.icns"

for arch in arm64 x86_64; do
    printf 'Compiling %s\n' "$arch"
    "$swiftc_path" "${swift_options[@]}" -target "$arch-apple-macosx14.0" -O -whole-module-optimization \
        "$project_dir/Sources/"*.swift -o "$build_dir/LookUpBezels-$arch"
    "$swiftc_path" "${swift_options[@]}" -target "$arch-apple-macosx14.0" -O \
        "$project_dir/LoginItem/Launch.swift" -o "$build_dir/LaunchAtLogin-$arch"
done
xcrun lipo -create "$build_dir/LookUpBezels-arm64" "$build_dir/LookUpBezels-x86_64" \
    -output "$bundle/Contents/MacOS/LookUpBezels"
xcrun lipo -create "$build_dir/LaunchAtLogin-arm64" "$build_dir/LaunchAtLogin-x86_64" \
    -output "$login_bundle/Contents/MacOS/LaunchAtLogin"

/usr/bin/codesign --force --sign - --timestamp=none "$login_bundle"
/usr/bin/codesign --force --sign - --timestamp=none "$bundle"
/usr/bin/codesign --verify --deep --strict "$bundle"
mkdir -p "$output_dir"
/usr/bin/ditto --norsrc --noextattr "$bundle" "$output_dir/$bundle_name"
/usr/bin/codesign --verify --deep --strict "$output_dir/$bundle_name"
printf '%s\n' "App: $(cd "$output_dir" && pwd)/$bundle_name"
