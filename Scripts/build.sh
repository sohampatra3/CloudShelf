#!/bin/zsh
set -eu
cd "$(dirname "$0")/.."
app="$PWD/.build/CloudShelf.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" .build/CloudShelf.iconset
cp Resources/Info.plist "$app/Contents/Info.plist"
if [[ ! -f "$app/Contents/Resources/CloudShelf.icns" || Scripts/Icon.swift -nt "$app/Contents/Resources/CloudShelf.icns" ]]; then
    swift Scripts/Icon.swift .build/CloudShelf.iconset
    iconutil -c icns .build/CloudShelf.iconset -o "$app/Contents/Resources/CloudShelf.icns"
fi
swiftc -swift-version 5 -target arm64-apple-macos14.0 -Osize -whole-module-optimization Sources/*.swift -o "$app/Contents/MacOS/CloudShelf"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict "$app"
du -sh "$app"
if [[ "${1:-}" == --install ]]; then
    mkdir -p "$HOME/Applications"
    if pgrep -x CloudShelf >/dev/null; then
        echo "Quit CloudShelf before replacing the running app."
        exit 1
    fi
    ditto "$app" "$HOME/Applications/CloudShelf.app"
    codesign --verify --strict "$HOME/Applications/CloudShelf.app"
fi
