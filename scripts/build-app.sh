#!/bin/bash
# Builds build/Friday.app. Add --install to copy it to Applications and open it,
# or --disk-image to make build/Friday.dmg for sharing.
set -euo pipefail
cd "$(dirname "$0")/.."

# Always for Apple chips, even when built on an Intel Mac.
options=(-c "${FRIDAY_BUILD:-release}" --product Friday --triple arm64-apple-macosx26.0)
swift build "${options[@]}"
products="$(swift build "${options[@]}" --show-bin-path)"

app=build/Friday.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$products/Friday" "$app/Contents/MacOS/"
cp scripts/Info.plist "$app/Contents/Info.plist"
cp scripts/AppIcon.icns "$app/Contents/Resources/"
find "$products" -maxdepth 1 -name '*.bundle' -exec cp -R {} "$app/Contents/Resources/" \;

# A real certificate lets macOS remember Friday's permissions after a rebuild.
identity="$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')"
if [[ -z "$identity" ]]; then
    identity="-"
    echo "Note: no Apple Development certificate found, so macOS will ask for Accessibility again after each rebuild."
    echo "To fix that, add your Apple Account in Xcode > Settings > Accounts, then Manage Certificates > + > Apple Development."
fi
codesign --force --sign "$identity" "$app"
echo "Built $app"

if [[ "${1:-}" == "--install" ]]; then
    osascript -e 'quit app id "local.friday.assistant"' 2>/dev/null || true
    rm -rf /Applications/Friday.app
    cp -R "$app" /Applications/
    open /Applications/Friday.app
    echo "Friday is running. Look for the orb at the bottom of your screen."
fi

if [[ "${1:-}" == "--disk-image" ]]; then
    rm -rf build/image build/Friday.dmg
    mkdir build/image
    ditto "$app" build/image/Friday.app
    ln -s /Applications build/image/Applications
    hdiutil create -volname Friday -srcfolder build/image -ov -format UDZO build/Friday.dmg
    rm -rf build/image
fi
