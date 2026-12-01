#!/usr/bin/env bash
# The Gliff viewer ships inside Handoff Fox.app (Contents/Helpers/Handoff Fox
# Desktop.app), built by script/build_mac_gliff.sh. This script only checks
# upstream releases and removes the standalone copy older versions installed.
set -euo pipefail
mode="${1:---latest}"
legacy="$HOME/Applications/Handoff Fox Gliff.app"

case "$mode" in
    --latest)
        /usr/bin/curl --fail --silent --show-error --location --max-time 20 \
            https://api.github.com/repos/teomurgi/mac-gliff/releases/latest |
            /usr/bin/plutil -extract tag_name raw -o - -
        ;;
    --remove-legacy)
        if [[ -d "$legacy" ]]; then
            /usr/bin/pkill -f "$legacy/Contents/MacOS/" || true
            rm -rf "$legacy"
            printf 'Removed the standalone viewer. Handoff Fox opens its built-in viewer.\n'
        fi
        ;;
    *)
        printf 'usage: %s [--latest|--remove-legacy]\n' "$0" >&2
        exit 2
        ;;
esac
