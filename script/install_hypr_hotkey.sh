#!/usr/bin/env bash
set -euo pipefail
hypr="${XDG_CONFIG_HOME:-$HOME/.config}/hypr"
test -f "$hypr/bindings.lua"
module="$hypr/handoff-fox.lua"
launcher="$HOME/.local/bin/desktop-link"
printf 'o.bind("CTRL + ALT + J", "Fox Ferry handoff", "%s --handoff")\n' "$launcher" > "$module"
cat >> "$module" <<'LUA'

-- Allow time for a remote key-up before Wayland starts repeating.
hl.device({
    name = "hl-virtual-keyboard-waynergy",
    repeat_delay = 550,
    repeat_rate = 25,
})
LUA
requirement='require("hypr.handoff-fox")'
if ! grep -Fxq "$requirement" "$hypr/bindings.lua"; then
    printf '\n-- Fox Ferry\n%s\n' "$requirement" >> "$hypr/bindings.lua"
fi
hyprctl reload
