#!/bin/bash
set -euo pipefail
HARBOR_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$HARBOR_ROOT/script/sdk_env.sh"
HARBOR_MODE="${1:-run}"
HARBOR_APP="$HARBOR_ROOT/dist/DriveHarbor.app"
HARBOR_GIT_SHA="$(/usr/bin/git -C "$HARBOR_ROOT" rev-parse --short HEAD 2>/dev/null || echo unknown)"
if /usr/bin/pgrep -x DriveHarbor >/dev/null; then
    echo 'Drive Harbor is already running. Pause active work and quit it before rebuilding.' >&2
    exit 1
fi
cd "$HARBOR_ROOT"
if [[ "$HARBOR_MODE" == --package || "$HARBOR_MODE" == --install ]]; then
    swift build --build-system native -j 2 -c release --arch arm64
    HARBOR_ARM="$(swift build --build-system native -c release --arch arm64 --show-bin-path)/DriveHarbor"
    swift build --build-system native -j 2 -c release --arch x86_64
    HARBOR_INTEL="$(swift build --build-system native -c release --arch x86_64 --show-bin-path)/DriveHarbor"
elif [[ "$HARBOR_MODE" == --install ]]; then
    swift build --build-system native -j 2 -c release
    HARBOR_BINARY="$(swift build --build-system native -c release --show-bin-path)/DriveHarbor"
else
    swift build --build-system native -j 2
    HARBOR_BINARY="$(swift build --build-system native --show-bin-path)/DriveHarbor"
fi
mkdir -p "$HARBOR_APP/Contents/MacOS" "$HARBOR_APP/Contents/Resources"
if [[ "$HARBOR_MODE" == --package || "$HARBOR_MODE" == --install ]]; then
    /usr/bin/lipo -create "$HARBOR_ARM" "$HARBOR_INTEL" -output "$HARBOR_APP/Contents/MacOS/DriveHarbor"
else
    cp "$HARBOR_BINARY" "$HARBOR_APP/Contents/MacOS/DriveHarbor"
fi
cat > "$HARBOR_APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>DriveHarbor</string>
<key>CFBundleIdentifier</key><string>local.joakim.driveharbor</string>
<key>CFBundleName</key><string>Drive Harbor</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>4</string>
<key>GitCommitSHA</key><string>$HARBOR_GIT_SHA</string>
<key>CFBundleIconFile</key><string>DriveHarbor</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSRemovableVolumesUsageDescription</key><string>Drive Harbor inspects removable external drives to display status, copy files, and safely eject volumes.</string>
</dict></plist>
PLIST
if [[ ! -f "$HARBOR_APP/Contents/Resources/DriveHarbor.icns" ]]; then
    swift "$HARBOR_ROOT/script/make_icon.swift" "$HARBOR_ROOT/dist/DriveHarbor.iconset"
    /usr/bin/iconutil -c icns "$HARBOR_ROOT/dist/DriveHarbor.iconset" -o "$HARBOR_APP/Contents/Resources/DriveHarbor.icns"
fi
/usr/bin/codesign --force --sign - "$HARBOR_APP"
case "$HARBOR_MODE" in
    --package|--build-only) ;;
    --install)
        HARBOR_DEST=/Applications/HOMEDEV/DriveHarbor.app
        HARBOR_BACKUPS=/Applications/HOMEDEV/.HOMEDEV_BACKUPS
        /usr/bin/codesign --verify --deep --strict "$HARBOR_APP"
        /bin/mkdir -p "$HARBOR_BACKUPS"
        if [[ -e "$HARBOR_DEST" ]]; then
            HARBOR_ARCHIVE="$HARBOR_BACKUPS/DriveHarbor_backup_$(date +%Y%m%d_%H%M%S).tar.gz"
            /usr/bin/tar --no-mac-metadata -czf "$HARBOR_ARCHIVE" -C "$(dirname "$HARBOR_DEST")" "$(basename "$HARBOR_DEST")"
            /usr/bin/tar -tzf "$HARBOR_ARCHIVE" > /dev/null
            echo "Previous version archived as $HARBOR_ARCHIVE"
        fi
        /usr/bin/ditto "$HARBOR_APP" "$HARBOR_DEST"
        /usr/bin/codesign --verify --deep --strict "$HARBOR_DEST"
        /usr/bin/plutil -lint "$HARBOR_DEST/Contents/Info.plist"
        echo "Installed $HARBOR_DEST"
        ;;
    --preview) /usr/bin/open -n "$HARBOR_APP" --args --preview ;;
    --debug) /usr/bin/lldb -- "$HARBOR_APP/Contents/MacOS/DriveHarbor" ;;
    --logs|--telemetry)
        /usr/bin/open -n "$HARBOR_APP"
        /usr/bin/log stream --info --style compact --predicate 'process == "DriveHarbor"'
        ;;
    --verify)
        /usr/bin/open -n "$HARBOR_APP"
        sleep 1
        /usr/bin/pgrep -x DriveHarbor
        ;;
    run) /usr/bin/open -n "$HARBOR_APP" ;;
    *) echo 'Usage: build_and_run.sh [--package|--build-only|--install|--preview|--verify|--debug|--logs|--telemetry]' >&2; exit 2 ;;
esac
