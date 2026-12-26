#!/bin/zsh
set -euo pipefail
label="io.github.solips1sm.codex-touchbar"
agent="$HOME/Library/LaunchAgents/$label.plist"
app="$HOME/Applications/Codex Touch Bar.app"
if [[ -e "$app" || -L "$app" ]]; then
  if [[ -L "$app" || "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist" 2>/dev/null || true)" != "$label" ]]; then
    echo "Refusing to replace an unrelated app at $app" >&2
    exit 1
  fi
fi
launchctl bootout "gui/$(id -u)/$label" >/dev/null 2>&1 || true
rm -f "$agent"
rm -rf "$app"
echo "Removed Codex Touch Bar and its login agent. User preferences are preserved."
