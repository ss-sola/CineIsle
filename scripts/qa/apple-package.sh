#!/usr/bin/env bash
# Run from apps/player on a clean GitHub-hosted Mac after flutter build.
set -euo pipefail
temp="$(mktemp -d "$RUNNER_TEMP/cineisle.XXXXXX")"
output="$RUNNER_TEMP/Apple-artifact"
mkdir -p "$output"
cp "$GITHUB_WORKSPACE/LICENSE" "$GITHUB_WORKSPACE/NOTICE" "$output/"

case "$1" in
  macOS)
    name=CineIsle-macOS.dmg
    app=build/macos/Build/Products/Release/CineIsle.app
    test -x "$app/Contents/MacOS/CineIsle"
    # Sign nested code from the inside out. Preserve the runner's sandbox,
    # network and user-selected file permissions on the outer app only.
    while IFS= read -r -d '' item; do
      if ! codesign --verify --strict "$item" >/dev/null 2>&1; then
        codesign --force --sign - --timestamp=none "$item"
      fi
    done < <(find "$app/Contents/Frameworks" -depth \
      \( -name '*.dylib' -o -name '*.framework' -o -name '*.xpc' \) ! -type l -print0)
    codesign --force --sign - --timestamp=none \
      --entitlements macos/Runner/Release.entitlements "$app"
    codesign --verify --deep --strict "$app"
    mkdir "$temp/image" "$temp/mount" "$temp/installed"
    ditto "$app" "$temp/image/CineIsle.app"
    ln -s /Applications "$temp/image/Applications"
    hdiutil create -quiet -volname CineIsle -srcfolder "$temp/image" \
      -fs HFS+ -format UDZO "$output/$name"
    hdiutil verify "$output/$name"
    hdiutil attach -quiet -readonly -nobrowse -mountpoint "$temp/mount" "$output/$name"
    trap 'hdiutil detach "$temp/mount" >/dev/null 2>&1 || true' EXIT
    ditto "$temp/mount/CineIsle.app" "$temp/installed/CineIsle.app"
    hdiutil detach "$temp/mount"
    trap - EXIT
    installed="$temp/installed/CineIsle.app"
    codesign --verify --deep --strict "$installed"
    binary="$installed/Contents/MacOS/CineIsle"
    archs="$(xcrun lipo -archs "$binary")"
    "$binary" > "$temp/startup.log" 2>&1 &
    pid=$!
    trap 'kill "$pid" 2>/dev/null || true' EXIT
    sleep 8
    kill -0 "$pid"
    printf 'CineIsle · macOS (%s)\n打开 DMG，将 CineIsle 拖到 Applications 后启动。\n此测试包使用临时签名，未通过 Apple 公证。仅在确认来源且系统允许时打开。\n' \
      "$archs" > "$output/README.txt"
    echo "DMG verified, mounted, copied and launched on $(uname -m). App architectures: $archs. Ad hoc signed, not notarized." >> "$GITHUB_STEP_SUMMARY"
    ;;
  iOS)
    name=CineIsle-iOS-unsigned.ipa
    app=build/ios/iphoneos/Runner.app
    test "$(/usr/libexec/PlistBuddy -c 'Print :DTPlatformName' "$app/Info.plist")" = iphoneos
    binary=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$app/Info.plist")
    xcrun lipo "$app/$binary" -verify_arch arm64
    mkdir "$temp/Payload"
    ditto "$app" "$temp/Payload/Runner.app"
    (cd "$temp" && COPYFILE_DISABLE=1 /usr/bin/zip -qry "$output/$name" Payload)
    unzip -tq "$output/$name"
    unzip -p "$output/$name" "Payload/Runner.app/$binary" > "$temp/arm64-app"
    cmp "$app/$binary" "$temp/arm64-app"
    printf 'CineIsle · iOS ARM64\n此 IPA 是供设备持有人自行签名的应用，不能直接安装。请使用有效的 Apple 签名和描述文件。\n' > "$output/README.txt"
    echo "Verified unsigned arm64 IPA and its Payload contents. Device installation requires signing." >> "$GITHUB_STEP_SUMMARY"
    ;;
  *) echo 'Expected macOS or iOS' >&2; exit 1 ;;
esac
(cd "$output" && shasum -a 256 "$name" > SHA256SUMS.txt && shasum -a 256 -c SHA256SUMS.txt)
