# Fox Ferry feature map

What the preview actually ships, where each behavior lives, and which checks
cover it. This map is deliberately narrower than the [roadmap](docs/ROADMAP.md):
a row exists only when the code path is reachable from the Mac app, the Linux
receiver, the tray, or a documented CLI. Planned work stays in the roadmap.

The **Recorded run** column copies the state in [docs/SUPPORT.md](docs/SUPPORT.md).
An existing test is listed under **Automated check** whether or not that test
has run on real hardware. Code and a regression test do not move a support cell;
only a recorded, named run does.

## User-facing features

| Feature | Implementation | Automated check | Recorded run |
| --- | --- | --- | --- |
| Pair a Linux host and check the connection | `pair` in [`peer/desktop_link_peer.py`](peer/desktop_link_peer.py); `PeerClient.request` and `ConnectionCheck` in [`Sources/DesktopLink/PeerClient.swift`](Sources/DesktopLink/PeerClient.swift); host-key policy in [`Sources/DesktopLink/HostTrust.swift`](Sources/DesktopLink/HostTrust.swift) | [`script/test_ssh_roundtrip.py`](script/test_ssh_roundtrip.py) drives the install bootstrap and exact remote command; [`script/test_installers.py`](script/test_installers.py) installs the receiver into a throwaway home; `script/check_mac.sh` compiles `PeerClient.swift` with `script/ConnectionChecks.swift` | Verified on Omarchy and a headless Debian host; [SUPPORT.md](docs/SUPPORT.md) row 1 and evidence [3][7][8] |
| Open Desktop in Mirror mode | `RemoteDesktop.open` and `DesktopMode.mirror` in [`Sources/DesktopLink/RemoteDesktop.swift`](Sources/DesktopLink/RemoteDesktop.swift); `desktop` action and `gliff-server` probe in the receiver; bundled launcher [`script/gliff-ssh/ssh`](script/gliff-ssh/ssh) | No automated viewer test; `script/check_mac.sh` builds the app | Verified on Omarchy over Tailscale; [SUPPORT.md](docs/SUPPORT.md) row 2 and evidence [1][7] |
| Open Desktop in Private Screen mode | `DesktopMode.privateScreen` passes `--headless` in [`Sources/DesktopLink/RemoteDesktop.swift`](Sources/DesktopLink/RemoteDesktop.swift) | No automated viewer test; `script/check_mac.sh` builds the app | Verified on Omarchy; [SUPPORT.md](docs/SUPPORT.md) row 3 and evidence [1][7] |
| Actual Size and reconnect after an interrupted SSH session | `actualSize`, `watchExit`, and `reconnect` in [`Sources/DesktopLink/RemoteDesktop.swift`](Sources/DesktopLink/RemoteDesktop.swift) | No automated viewer test; `script/check_mac.sh` builds the app | Verified on the preview hardware; [SUPPORT.md](docs/SUPPORT.md) rows 4 and 6 and evidence [2] |
| Shared keyboard and pointer input | [`Sources/DesktopLink/InputService.swift`](Sources/DesktopLink/InputService.swift), [`InputLayout.swift`](Sources/DesktopLink/InputLayout.swift), [`InputDiagnostics.swift`](Sources/DesktopLink/InputDiagnostics.swift), and [`InputLayoutPanel.swift`](Sources/DesktopLink/InputLayoutPanel.swift); upstream keymap patch [`dependencies/waynergy-macos-keymap.patch`](dependencies/waynergy-macos-keymap.patch) | `script/check_mac.sh` runs [`script/InputServiceChecks.swift`](script/InputServiceChecks.swift) and [`script/InputDiagnosticsChecks.swift`](script/InputDiagnosticsChecks.swift) | Verified on Omarchy; [SUPPORT.md](docs/SUPPORT.md) row 5 and evidence [1][2] |
| Manual clipboard in both directions | `clipboard-put` / `clipboard-get` in [`peer/desktop_link_peer.py`](peer/desktop_link_peer.py); [`Sources/DesktopLink/ClipboardTransfer.swift`](Sources/DesktopLink/ClipboardTransfer.swift) | [`script/test_clipboard_privacy.py`](script/test_clipboard_privacy.py) covers the receiver gate and oversized input; `script/check_mac.sh` compiles `ClipboardTransfer.swift` with `script/TransferInboxChecks.swift` | Verified with disposable fixtures; [SUPPORT.md](docs/SUPPORT.md) row 7 and evidence [4] |
| Automatic clipboard while a device is opted in | `clipboard_stream` and `--watch-clipboard` in [`peer/desktop_link_peer.py`](peer/desktop_link_peer.py); [`Sources/DesktopLink/ClipboardSync.swift`](Sources/DesktopLink/ClipboardSync.swift) | [`script/test_clipboard_privacy.py`](script/test_clipboard_privacy.py) checks the sensitivity gate around the watcher; no end-to-end stream test | **Untested** on every setup; [SUPPORT.md](docs/SUPPORT.md) row 8 says so explicitly |
| Send a file from the Mac | `--upload-ticket`, `upload-status`, `reveal-upload` in [`peer/desktop_link_peer.py`](peer/desktop_link_peer.py); `FileHandoff` in [`Sources/DesktopLink/Handoff.swift`](Sources/DesktopLink/Handoff.swift); [`Sources/DesktopLink/TransferInbox.swift`](Sources/DesktopLink/TransferInbox.swift) | [`script/test_transfer_receipts.py`](script/test_transfer_receipts.py) checks digests, resumption, and replayed paths; `script/TransferInboxChecks.swift` runs under `script/check_mac.sh` | Verified with disposable files; [SUPPORT.md](docs/SUPPORT.md) row 9 and evidence [4][6] |
| Receive a file queued on Linux | `--queue`, `pending`, `--download`, `ack` in [`peer/desktop_link_peer.py`](peer/desktop_link_peer.py); `HandoffInbox` in [`Sources/DesktopLink/TransferInbox.swift`](Sources/DesktopLink/TransferInbox.swift); tray queue in [`omarchy/desktop_link.py`](omarchy/desktop_link.py) | [`script/test_transfer_receipts.py`](script/test_transfer_receipts.py) covers queue, download, acknowledgment, and rejection | Verified on Omarchy; [SUPPORT.md](docs/SUPPORT.md) row 10 and evidence [6] |
| Send a link | `open-link` and `deliver-link` in [`peer/desktop_link_peer.py`](peer/desktop_link_peer.py) | [`script/test_transfer_receipts.py`](script/test_transfer_receipts.py) exercises link delivery receipts | **Untested** on hardware; [SUPPORT.md](docs/SUPPORT.md) row 12 |
| Open a saved project folder or terminal | `save`, `open`, and `open-terminal` in [`peer/desktop_link_peer.py`](peer/desktop_link_peer.py); project and preset types in [`Sources/DesktopLink/LinuxJobs.swift`](Sources/DesktopLink/LinuxJobs.swift); project actions in [`Sources/DesktopLink/QuickActions.swift`](Sources/DesktopLink/QuickActions.swift) | [`script/test_linux_jobs.py`](script/test_linux_jobs.py) covers project config errors, filtering, and the terminal command boundary | **Untested** on hardware for the folder/terminal shortcuts; [SUPPORT.md](docs/SUPPORT.md) row 13 |
| Add an approved build preset | `save-preset` in [`peer/desktop_link_peer.py`](peer/desktop_link_peer.py) | [`script/test_presets.py`](script/test_presets.py) covers relative executables, escaping, duplicates, limits, and concurrent saves | **Untested** on hardware; [SUPPORT.md](docs/SUPPORT.md) row 23 |
| Run an approved preset as a durable job | `build`, `job-start`, `job-list`, `job-status`, `job-cancel`, and `job-artifact` in [`peer/desktop_link_peer.py`](peer/desktop_link_peer.py); [`Sources/DesktopLink/JobPanel.swift`](Sources/DesktopLink/JobPanel.swift) and [`LinuxJobs.swift`](Sources/DesktopLink/LinuxJobs.swift) | [`script/test_linux_jobs.py`](script/test_linux_jobs.py) covers the lifecycle, locks, cancellation, recovery, and artifact boundaries | Verified on Omarchy; [SUPPORT.md](docs/SUPPORT.md) rows 14, 16, and 18 and evidence [6]. Cancellation is still untested (row 17) |
| List running coding-agent panes | `agents` in [`peer/desktop_link_peer.py`](peer/desktop_link_peer.py); activity in [`omarchy/desktop_link.py`](omarchy/desktop_link.py) | [`script/test_agent_probe.py`](script/test_agent_probe.py) uses a stand-in `tmux` and checks that only names, sessions, and panes cross the wire | **Untested** on hardware; [SUPPORT.md](docs/SUPPORT.md) row 21 |
| Report how Gliff would install | `setup-hint` in [`peer/desktop_link_peer.py`](peer/desktop_link_peer.py) | [`script/test_setup_hint.py`](script/test_setup_hint.py) covers Omarchy, Debian, pacman without an AUR helper, and an unknown release | **Untested** on hardware; [SUPPORT.md](docs/SUPPORT.md) row 22 |
| Fetch a public page for research tools | `scrape` in [`peer/desktop_link_peer.py`](peer/desktop_link_peer.py) | No dedicated automated test; the action is reachable from the receiver and documented in [`docs/PROTOCOL.md`](docs/PROTOCOL.md) | **Untested** on hardware; [SUPPORT.md](docs/SUPPORT.md) row 19 |
| Linux tray card and quick panel | [`omarchy/desktop_link.py`](omarchy/desktop_link.py); desktop entry [`omarchy/io.github.niraven.handofffox.desktop`](omarchy/io.github.niraven.handofffox.desktop) | [`script/test_installers.py`](script/test_installers.py) installs the tray and checks repeat installs; no automated UI test | Verified on Omarchy; [SUPPORT.md](docs/SUPPORT.md) row 20 and evidence [5][7] |
| Fox companion and transfer feedback | [`Sources/DesktopLink/FoxCompanion.swift`](Sources/DesktopLink/FoxCompanion.swift), [`FoxDesign.swift`](Sources/DesktopLink/FoxDesign.swift), [`FoxNotifier.swift`](Sources/DesktopLink/FoxNotifier.swift); shared sprites in [`assets/`](assets) and the motion preview [`previews/fox-motion.html`](previews/fox-motion.html) | No automated visual test; `script/check_mac.sh` builds the app | Not a separate support-matrix row; visual review only |
| Install the Linux receiver and tray | [`script/install_peer.sh`](script/install_peer.sh), [`script/install_omarchy.sh`](script/install_omarchy.sh), [`script/install_hypr_hotkey.sh`](script/install_hypr_hotkey.sh) | [`script/test_installers.py`](script/test_installers.py) runs each installer into a throwaway home and checks the installed receiver answers | Receiver install verified on a headless Debian host; [SUPPORT.md](docs/SUPPORT.md) evidence [8] |
| Record what a Linux distribution supports | [`script/verify_distro.sh`](script/verify_distro.sh) | [`script/test_verify_distro.py`](script/test_verify_distro.py) checks that it reports both passing and failing stages | Tooling for the support matrix; no product support cell of its own |

## Supporting surfaces

These are not user features, but they carry the release claims above and are
easy to break while editing.

| Surface | Where it lives | Check |
| --- | --- | --- |
| Wire protocol and limits | [`docs/PROTOCOL.md`](docs/PROTOCOL.md), `VERSION` in [`peer/desktop_link_peer.py`](peer/desktop_link_peer.py), `PeerRequest.version` in [`Sources/DesktopLink/PeerClient.swift`](Sources/DesktopLink/PeerClient.swift) | No schema test; keep both version fields and the document in the same change |
| Job CLI | [`script/handoff-fox-jobs.py`](script/handoff-fox-jobs.py) | No dedicated automated test; it speaks the same actions as the app |
| Documentation site | [`script/build_site.py`](script/build_site.py) and the page list in that file | [`script/test_site.py`](script/test_site.py) rebuilds the site, compares the support matrix, and rejects raw Markdown |
| Upstream viewer and keymap patches | [`dependencies/mac-gliff-window-title.patch`](dependencies/mac-gliff-window-title.patch), [`dependencies/waynergy-macos-keymap.patch`](dependencies/waynergy-macos-keymap.patch), [`dependencies/mac-gliff.json`](dependencies/mac-gliff.json) | `script/build_and_run.sh` applies the viewer patch; [`script/check_waynergy_patch.sh`](script/check_waynergy_patch.sh) checks the pinned keymap revision |

## Keeping this map grounded

1. Add a row only for a path a user or documented tool can reach today. Link the
   exact implementation file, not a directory guess.
2. Copy **Recorded run** from [docs/SUPPORT.md](docs/SUPPORT.md) without
   upgrading a cell. If the matrix says untested, this map says untested even
   when a regression test exists.
3. Name the test that actually exercises the path. A compile-only check belongs
   in the cell as a compile check, not as a behavioral test.
4. Update this map when a protocol action, app surface, installer, or support
   claim changes. A stale map is worse than no map because it looks audited.
