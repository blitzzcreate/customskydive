#!/bin/bash
# Downloads Friday, puts it in Applications and opens it.
# Everything is inside main so a half-finished download can't run half a script.
main() {
    set -euo pipefail
    local download="https://github.com/blitzzcreate/customskydive/releases/download/preview/Friday.zip"

    if [[ "$(uname -s)" != Darwin || "$(sysctl -n hw.optional.arm64 2>/dev/null || echo 0)" != 1 ]]; then
        echo "Friday needs a Mac with an Apple chip."; exit 1
    fi
    if (( $(sw_vers -productVersion | cut -d. -f1) < 26 )); then
        echo "Friday needs macOS 26 or later. You can update in System Settings > General > Software Update."; exit 1
    fi

    folder="$(mktemp -d)"
    trap 'rm -rf "$folder"' EXIT
    echo "Downloading Friday..."
    curl -fL --progress-bar "$download" -o "$folder/Friday.zip"
    ditto -x -k "$folder/Friday.zip" "$folder"
    codesign --verify --strict "$folder/Friday.app"

    osascript -e 'if application id "local.friday.assistant" is running then quit app id "local.friday.assistant"' >/dev/null 2>&1 || true
    rm -rf /Applications/Friday.app
    ditto "$folder/Friday.app" /Applications/Friday.app
    echo "Friday is in your Applications folder."

    local claude
    claude="$(command -v claude || true)"
    [[ -z "$claude" && -x "$HOME/.local/bin/claude" ]] && claude="$HOME/.local/bin/claude"
    if [[ -z "$claude" ]]; then
        echo
        echo "One more thing: Friday thinks with Claude Code, which isn't installed yet. Paste this, then open Friday:"
        echo
        echo "    curl -fsSL https://claude.ai/install.sh | bash && ~/.local/bin/claude auth login"
    elif ! "$claude" auth status >/dev/null 2>&1; then
        echo
        echo "One more thing: Claude Code isn't signed in. Paste this, then open Friday:"
        echo
        echo "    $claude auth login"
    else
        open /Applications/Friday.app
        echo "Friday is starting. Look for the orb at the bottom of your screen."
    fi
}
main "$@"
