#!/usr/bin/env bash
# Limit a half-open Waynergy session for the current user service.
#
# The TCP pair can outlive the TLS session, which leaves the pointer and
# keyboard claimed by a session nobody is talking to. A Restart policy plus a
# RuntimeMaxSec cap lets systemd reclaim that session. This installer only
# writes a drop-in: the running service is never restarted, so the limits take
# effect on the next input start or reconnect.
set -euo pipefail

unit=""
quiet=0

usage() {
    printf 'usage: %s [--unit NAME] [--quiet]\n' "${0##*/}" >&2
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --unit)
            if [ "$#" -lt 2 ]; then
                usage
                exit 2
            fi
            unit=$2
            shift 2
            ;;
        --unit=*)
            unit=${1#--unit=}
            shift
            ;;
        --quiet|-q)
            quiet=1
            shift
            ;;
        --help|-h)
            usage
            exit 0
            ;;
        *)
            usage
            exit 2
            ;;
    esac
done

say() { [ "$quiet" -eq 1 ] || printf '%s\n' "$*"; }
warn() { printf '%s\n' "$*" >&2; }

if [ -z "$unit" ] && [ -n "${HANDOFF_FOX_INPUT_UNIT:-}" ]; then
    unit=$HANDOFF_FOX_INPUT_UNIT
fi

if [ -z "$unit" ]; then
    if ! command -v systemctl >/dev/null 2>&1; then
        say "No user systemd here, so input watchdog limits were not installed."
        exit 0
    fi
    running=$(systemctl --user list-units --type=service --state=running --no-legend --plain 2>/dev/null || true)
    unit=$(printf '%s\n' "$running" | awk 'NF {print $1}' | grep -Fx 'citadel-waynergy.service' | head -n 1 || true)
    if [ -z "$unit" ]; then
        unit=$(printf '%s\n' "$running" | awk 'NF {print $1}' | grep -E '^[^[:space:]]*waynergy[^[:space:]]*\.service$' | head -n 1 || true)
    fi
fi

if [ -z "$unit" ]; then
    say "No running Waynergy user service was found, so input watchdog limits were not installed."
    exit 0
fi

if [[ ! "$unit" =~ ^[A-Za-z0-9:_.@{}.-]+\.service$ ]]; then
    warn "Not a user service name: $unit"
    exit 2
fi

config_home="${XDG_CONFIG_HOME:-$HOME/.config}"
dropin_dir="$config_home/systemd/user/$unit.d"
dropin="$dropin_dir/fox-ferry-runtime.conf"
desired='[Service]
Restart=always
RestartSec=2
RuntimeMaxSec=12h'

if [ -f "$dropin" ] && [ "$(cat "$dropin")" = "$desired" ]; then
    say "$dropin already limits half-open input sessions."
    exit 0
fi

mkdir -p "$dropin_dir"
if [ -e "$dropin" ]; then
    stamp=$(date +%Y%m%dT%H%M%S)
    backup="$dropin.bak.$stamp"
    suffix=1
    while [ -e "$backup" ]; do
        backup="$dropin.bak.$stamp.$suffix"
        suffix=$((suffix + 1))
    done
    cp "$dropin" "$backup"
    say "Backed up the previous drop-in to $backup."
fi

tmp=$(mktemp "$dropin_dir/.fox-ferry-runtime.XXXXXX")
trap 'rm -f -- "$tmp"' EXIT
printf '%s\n' "$desired" > "$tmp"
chmod 644 "$tmp"
mv -f -- "$tmp" "$dropin"
trap - EXIT

if ! command -v systemctl >/dev/null 2>&1 || ! systemctl --user daemon-reload; then
    warn "Wrote $dropin, but systemd did not reload. Run: systemctl --user daemon-reload"
    exit 1
fi

say "Installed $dropin. The next input start or reconnect applies it."
