#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
check_dir="$(mktemp -d "${TMPDIR:-/tmp}/handoff-fox-checks.XXXXXX")"
trap 'rm -r -- "$check_dir"' EXIT
source=Sources/DesktopLink

swift build
swiftc -parse-as-library "$source/LinuxJobs.swift" \
    script/LinuxJobChecks.swift -o "$check_dir/jobs"
"$check_dir/jobs"
swiftc -parse-as-library "$source"/{FoxDesign,PeerClient,LinuxJobs,Handoff,RemoteDesktop}.swift \
    script/ConnectionChecks.swift -o "$check_dir/connection"
"$check_dir/connection"
swiftc -parse-as-library "$source"/{Handoff,TransferInbox,PortHandoff,ClipboardSync,ClipboardTransfer,PeerClient,LinuxJobs}.swift \
    script/TransferInboxChecks.swift -o "$check_dir/transfer"
swiftc -parse-as-library "$source"/{PortHandoff,PeerDiscovery,PeerClient,LinuxJobs,Handoff}.swift \
    script/PortHandoffChecks.swift -o "$check_dir/port-handoff"
"$check_dir/port-handoff"
swiftc -parse-as-library "$source/PreferenceMigration.swift" \
    script/PreferenceMigrationChecks.swift -o "$check_dir/preferences"
"$check_dir/preferences"
"$check_dir/transfer"
swiftc -parse-as-library "$source"/{InputService,InputLayout,PeerClient,Handoff,LinuxJobs}.swift \
    script/InputServiceChecks.swift -o "$check_dir/input"
"$check_dir/input"
swiftc -parse-as-library "$source"/{InputService,InputLayout,InputDiagnostics,PeerClient,Handoff,LinuxJobs}.swift \
    script/InputDiagnosticsChecks.swift -o "$check_dir/input-diagnostics"
"$check_dir/input-diagnostics"
swiftc -swift-version 6 -parse-as-library "$source/FileDropSupport.swift" \
    script/FileDropChecks.swift -o "$check_dir/file-drop"
"$check_dir/file-drop"
swiftc -parse-as-library "$source"/{FoxDesign,PeerClient,LinuxJobs,Handoff,RemoteDesktop,EdgeDropShelf}.swift \
    script/EdgeDropShelfChecks.swift -o "$check_dir/edge-drop"
"$check_dir/edge-drop"
swiftc -parse-as-library "$source"/{Handoff,ClipboardSync,ClipboardTransfer,PeerClient,LinuxJobs}.swift \
    script/ClipboardSyncChecks.swift -o "$check_dir/clipboard"
"$check_dir/clipboard"
