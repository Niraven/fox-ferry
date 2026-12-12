#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
manifest="$root/dependencies/waynergy.json"
field() {
    python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$manifest" "$1"
}
install_client=false
if [[ "${1:-}" == --install ]]; then
    install_client=true
    shift
    [[ "$(uname -s)" == Linux && $# -le 1 ]] || { echo 'Usage on Linux: --install [upstream-repo]' >&2; exit 2; }
fi
source="${1:-}"
ref="${2:-$(field commit)}"
patch="$root/dependencies/$(field patch)"
stage="$(mktemp -d "${TMPDIR:-/tmp}/handoff-waynergy-check.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
if [[ -z "$source" ]]; then
    source="$stage/upstream"
    git clone -q --depth 1 --branch "$(field release)" "$(field upstream)" "$source"
fi
mkdir "$stage/snapshot"
git -C "$source" archive "$ref" | tar -xf - -C "$stage/snapshot"
git -C "$stage/snapshot" apply --check "$patch"
printf 'Waynergy Mac keymap patch applies cleanly to %s.\n' "$ref"
if ! "$install_client"; then exit 0; fi

git -C "$stage/snapshot" apply "$patch"
meson setup "$stage/build" "$stage/snapshot"
meson compile -C "$stage/build"
meson test -C "$stage/build" --print-errorlogs

bin="$HOME/.local/bin"
config="${XDG_CONFIG_HOME:-$HOME/.config}/waynergy"
mkdir -p "$bin" "$config"
if [[ -L "$bin/waynergy" || -L "$config" || -d "$bin/waynergy" ]]; then
    echo 'Custom Waynergy path detected. Install the patched build manually.' >&2
    exit 1
fi
if [[ -f "$bin/waynergy" ]]; then
    backup="$(mktemp "$bin/waynergy.bak.XXXXXXXX")"
    cp -p "$bin/waynergy" "$backup"
    printf 'Previous client saved to %s\n' "$backup"
fi
new="$(mktemp "$bin/.waynergy.XXXXXXXX")"
install -m 755 "$stage/build/waynergy" "$new"
mv -f "$new" "$bin/waynergy"
if [[ ! -e "$config/tap_letters" && ! -L "$config/tap_letters" ]]; then
    (umask 077; set -C; printf 'false\n' > "$config/tap_letters")
fi
printf 'Installed %s/waynergy. Reconnect when your pointer is back on the Mac.\n' "$bin"
