#!/bin/bash
# Builds build/RsyncDrop.app for this Mac.
#   --universal  Apple Silicon + Intel in one app
#   --install    also copy it to /Applications
set -euo pipefail
cd "$(dirname "$0")"

UNIVERSAL=0; INSTALL=0
for arg in "$@"; do
    case "$arg" in
        --universal) UNIVERSAL=1 ;;
        --install) INSTALL=1 ;;
        *) echo "Unknown option: $arg" >&2; exit 1 ;;
    esac
done

APP="build/RsyncDrop.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

if [[ $UNIVERSAL == 1 ]]; then
    bins=()
    for triple in arm64-apple-macosx14.0 x86_64-apple-macosx14.0; do
        swift build -c release --triple "$triple"
        bins+=("$(swift build -c release --triple "$triple" --show-bin-path)/RsyncDrop")
    done
    lipo -create "${bins[@]}" -output "$APP/Contents/MacOS/RsyncDrop"
else
    swift build -c release
    cp "$(swift build -c release --show-bin-path)/RsyncDrop" "$APP/Contents/MacOS/"
fi
cp Resources/Info.plist "$APP/Contents/"
codesign --force --sign - "$APP"
echo "Built $(pwd)/$APP"

if [[ $INSTALL == 1 ]]; then
    if pgrep -f 'rsync.*\.(rsyncdrop|nasdrop)-' >/dev/null; then
        echo "An RsyncDrop transfer is running; not replacing the app. Re-run when it finishes." >&2
        exit 1
    fi
    for old in RsyncDrop NASDrop; do   # NASDrop: old name
        osascript -e "quit app \"$old\"" 2>/dev/null || true
        for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x "$old" >/dev/null || break; sleep 0.5; done
    done
    rm -rf /Applications/RsyncDrop.app
    cp -R "$APP" /Applications/
    /System/Library/CoreServices/pbs -update   # register the Finder "Send via rsync…" service
    echo "Installed /Applications/RsyncDrop.app"
    if [[ -d /Applications/NASDrop.app ]]; then
        echo "Note: the old /Applications/NASDrop.app is still there. Delete it so Finder doesn't show two Send entries in the Services menu." >&2
    fi
fi
