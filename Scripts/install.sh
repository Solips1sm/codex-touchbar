#!/bin/zsh
set -euo pipefail
root="${0:A:h:h}"
app="$HOME/Applications/Codex Touch Bar.app"
label="io.github.solips1sm.codex-touchbar"
agent="$HOME/Library/LaunchAgents/$label.plist"
if [[ -e "$app" || -L "$app" ]]; then
  if [[ -L "$app" || "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist" 2>/dev/null || true)" != "$label" ]]; then
    echo "Refusing to replace an unrelated app at $app" >&2
    exit 1
  fi
fi
mkdir -p "$HOME/Applications" "$HOME/Library/LaunchAgents"
"$root/build.sh" >/dev/null
if launchctl print "gui/$(id -u)/$label" >/dev/null 2>&1; then
  launchctl bootout "gui/$(id -u)/$label"
fi
rm -rf "$app"
ditto "$root/build/Codex Touch Bar.app" "$app"
cat >"$agent" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$label</string>
<key>ProgramArguments</key><array><string>$app/Contents/MacOS/CodexTouchBar</string></array>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
<key>ProcessType</key><string>Interactive</string>
<key>LimitLoadToSessionType</key><string>Aqua</string>
</dict></plist>
PLIST
launchctl bootstrap "gui/$(id -u)" "$agent"
echo "Installed $app and enabled $label for this user login."
echo "Allow Accessibility access in System Settings if macOS requests it."
