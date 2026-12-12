# Development and upstream updates

## Build

- `./script/build_and_run.sh --verify` builds and opens the workspace app.
- `./script/build_and_run.sh --install` installs the app and its user login launcher.
- `./script/build_and_run.sh --package` emits `dist/Fox Ferry.zip` for local testing.
- `./script/install_peer.sh` and `./script/install_omarchy.sh` install the Linux-side receiver and tray when run on Linux.

The Mac menu uses SwiftUI and AppKit. The Linux tray uses GTK 4 and D-Bus. The versioned receiver protocol runs over verified OpenSSH. The Mac app ships **Open Desktop** as a bundled viewer built from mac-gliff, with its runtime and third-party notices.

GitHub Actions runs `bash script/check_mac.sh` on macOS and the receiver regression suite on Ubuntu. Use those same commands to reproduce a failure locally. The tests use temporary state and the workflow needs read access to the source.

The Mac panel, Omarchy tray card, and [motion previews](../previews/fox-motion.html) share the resting and alert sprites in `assets/`. Keep their 22-pixel grid when updating the artwork. A sender celebrates after a transfer receipt or acknowledgment is recorded. The receiver test suite checks that a queued or missing ticket never reports delivery.

## Local commit checks

Enable the repository hooks once per clone:

```sh
git config core.hooksPath .githooks
```

`.githooks/pre-commit` scans staged added lines for credential shapes, runs `bash -n` on each staged shell script using its index blob, and runs the Python unit tests that match the staged files. Receiver, tray, or helper-script changes run the full discovery command; a staged `script/test_*.py` module runs on its own. It uses the staged copy, so a partially staged edit is checked as it will be committed.

## Update upstream components

Open Desktop builds from a checksum-pinned mac-gliff source release and ships inside the Fox Ferry app as a hidden helper. There is no separate viewer app to install. `dependencies/mac-gliff-window-title.patch` adds the Fox Ferry window title, Actual Size and reconnect behavior. Retest both scaling modes, pointer alignment and reconnect after an outage when updating the patch. `dependencies/mac-gliff-event-frames.patch` is applied after it: a relay thread wakes the GTK main loop once per decoded frame, replacing upstream's fixed 8 ms poll, so an idle desktop costs no main-loop wake-ups. Retest that the picture keeps updating, that tabs switch and that reconnects do not leave stale sessions when updating either patch. Streaming and input use the upstream viewer and Linux server.

Use `./script/install_mac_gliff.sh --latest` to check for a new release. Review the source, update the source release and checksums in `dependencies/mac-gliff.json`, and package with `./script/build_and_run.sh --package`. The build checks that both patches apply before compiling. Smoke-test Mirror, Private Screen, keyboard and reconnect against the Linux server version before publishing. [mac-gliff releases](https://github.com/teomurgi/mac-gliff/releases) · [Linux Gliff upstream](https://github.com/omacom/gliff)

The optional Waynergy Mac keymap is kept in `dependencies/waynergy-macos-keymap.patch`. Run `./script/check_waynergy_patch.sh` to check the pinned upstream revision. To try a newer revision, pass the path to a Waynergy checkout and the candidate Git ref. Apply the patch in a disposable checkout, run the upstream Meson tests, and verify Mac keyboard input before updating a working link. [Waynergy upstream](https://github.com/r-c-f/waynergy)

### Cross-device preview checks

On an Apple Silicon Mac and Omarchy, a disposable receiver home on the paired SSH connection received a Mac file. Replaying the same ticket returned the same path and produced one matching file. A Linux file reached a disposable Mac folder, matched its bytes and reported delivered after two acknowledgments. The test used the app’s Swift transfer code and bypassed paste-on-arrival.

Automatic sharing ran over the paired SSH connection using a private Mac pasteboard and a separate Sway session on the Linux host. Text and PNG bytes matched in both directions. The Mac suite also covers TIFF conversion, concealed items, intentional recopies, manual imports and disconnect during conversion. Exercise the daily Hyprland session separately before marking it verified.

The Mac queried the live Linux typing setting and Hyprland geometry over SSH. The saved layout did not need a restart. The patched Waynergy client reconnected to Deskflow with a fresh acceptance. Still to verify on physical hardware are docking changes, a silent session failure, and extended typing in everyday apps. For the recovery thresholds and test harness see [Waynergy recovery](WAYNERGY.md).

For UI checks, use fixture names in the native Mac panels and an isolated GTK session for file and folder drags. Confirm that ordinary crossings work with the shelf closed and that a Linux shelf expires after 30 seconds. The README pairs native captures of those panels with sample status data.

### Waynergy keyboard checks

In the patched checkout, run `meson setup build`, `meson compile -C build` and `meson test -C build --print-errorlogs`. The `key-events` test uses a mock output device to check duplicate presses, rapid double taps, modifier balance, release on exit, and the optional `tap_letters` setting. These checks send no input to the desktop.

For an application check, use an isolated Wayland session and an empty text field. Compare a held letter, `bookkeeper`, Shift+A, and held Backspace with the option off and on. A delayed release should produce only one letter in tap mode. Check a shortcut with Control released before the letter. An application may repeat a key even when the XKB keymap disables repeat for that key.

## Input session recovery

Mouse and keyboard sharing is Deskflow on the Mac and Waynergy on Linux, joined over the SSH `-R` forward to port 24800. The TCP pair can outlive the session inside it: when a TLS handshake fails, the previous connection can stay `ESTABLISHED`, so both ends still look connected and the Fox still reports **Connected** while the pointer does nothing. Only a fresh client connection clears that state, which is why recovery restarts the Linux client instead of retrying the old socket.

The Mac app detects the state from Deskflow's log. `InputService.sessionStaleness` resolves the log from the launch agent's `StandardOutPath` or `StandardErrorPath`, falling back to `~/Library/Deskflow/local.citadel.deskflow.log`. It reads the last 262,144 bytes, rejects a missing or non-regular file as `.unknown` instead of treating it as healthy, and treats `failed to accept secure socket` after the last `accepted client connection` as stale. It handles CRLF and a tail that starts mid-UTF-8 scalar. `LinkModel` retries with a 3-attempt cap and a 10/30/60-second backoff, falls back to kickstarting Deskflow when the receiver restart fails, and suppresses restart churn for 10 seconds after any kickstart.

`input-reconnect` is the receiver half. It resolves the unit from `HANDOFF_FOX_INPUT_UNIT`, then the exact `citadel-waynergy.service`, then any running user service whose name contains `waynergy`, and falls back to the default. It rejects globs, paths, and whitespace before calling `systemctl --user restart -- <unit>`, supplies `XDG_RUNTIME_DIR` when the SSH environment lacks it, and returns `{}`. A restart is only reported as **Reconnected** after a fresh `accepted client connection` line appears in the Deskflow log; otherwise it counts as a failed attempt and the Mac kickstarts Deskflow as the fallback. The receiver also exposes read-only `input-health` with the resolved unit, `ActiveState`, `MainPID`, an established 24800 socket, and whether a Waynergy process exists. `desktop-link --doctor` prints the same shape locally, with the unit's `RuntimeMaxUSec` and `Restart` policy.

`./script/install_input_watchdog.sh` writes a drop-in for the detected unit with `Restart=always`, `RestartSec=2`, and `RuntimeMaxSec=12h`; `install_omarchy.sh` calls it after installing the tray when a running Waynergy unit is present. The recycle bounds a silent session that never writes a failed-handshake line. A custom unit can be selected with `--unit NAME` or `HANDOFF_FOX_INPUT_UNIT`.

### Testing recovery without a failure

- `python3 -B -m unittest script.test_input_reconnect script.test_input_health` runs the receiver action and health probe against fake `systemctl`, `ss`, and `pgrep` binaries. No real unit is touched.
- `python3 -B -m unittest script.test_input_watchdog script.test_input_unit` checks the drop-in installer, idempotence, backups, unsafe unit rejection, and the tray's unit resolution.
- `bash script/check_mac.sh` compiles `InputServiceChecks.swift`. It covers the launch-agent log path, a missing/irregular log, CRLF, a split UTF-8 scalar, the accept-vs-failure ordering, the two-sample socket recovery, the backoff/cap, and the kickstart fence.
- To drive the automatic path end to end, append a `failed to accept secure socket` line to the Deskflow log after the last accepted client and leave its date current. The next refresh should restart Waynergy and report **Reconnected keyboard sharing.** A 900-second-old log is treated as idle rather than stale.
- `systemctl --user show -p NRestarts -- citadel-waynergy.service` before and after shows whether a restart happened. `desktop-link --doctor` shows the active state and socket without changing anything.

## Optional local tools

- The Mac’s pairing panel selects a verified device for incoming handoffs. Existing setups can use `initialLinuxPeer` for the Deskflow and Waynergy input controls and to migrate their previous incoming device.
- The Linux tray reads `HANDOFF_FOX_INPUT_UNIT` to select the relevant user systemd unit. Agent tools depend on the corresponding Linux apps being installed.
- Linux storage listings include home/system storage and a separately mounted `/workspace` when available.

### Build presets

Add a preset to an existing saved project in `~/.config/desktop-link/projects.json`. The receiver honors `XDG_CONFIG_HOME`. Keep the existing ID and path. Only presets configured by the Linux account owner can be started.

```json
{
  "id": "keep-the-existing-id",
  "name": "Example project",
  "path": "/home/you/work/example",
  "presets": [
    {"id": "test", "name": "Test", "argv": ["./ci/test.sh"], "artifact": "build/output.zip"}
  ]
}
```

Old `build` settings appear as a **Build** preset. The optional artifact stays inside the project and can be up to 2 MiB. The Mac and CLI verify its SHA-256 before writing it locally. **Research tools** can also fetch text from a public HTTPS page through the Linux receiver.

```sh
python3 script/handoff-fox-jobs.py user@host projects
python3 script/handoff-fox-jobs.py user@host start PROJECT_ID test
python3 script/handoff-fox-jobs.py user@host status JOB_ID
python3 script/handoff-fox-jobs.py user@host artifact JOB_ID ./result.zip
```

Use the printed job ID with `start PROJECT_ID test --ticket JOB_ID` when an acknowledgment is lost. Jobs run for up to 15 minutes and stay inspectable across SSH disconnects. If the Linux worker disappears, the job is marked failed and the preset is available to run again. Job records and artifacts live under `${XDG_STATE_HOME:-$HOME/.local/state}/desktop-link/jobs`. The app and CLI show the 50 newest records from this directory. Logs are bounded.

For an optional agent integration, register this as a local stdio command with a verified SSH alias and an absolute script path. Each registration covers one device and exposes device info, saved project names and presets, and job metadata. The Mac app and CLI handle job starts, cancellation, logs, and artifacts. [MCP Python SDK](https://github.com/modelcontextprotocol/python-sdk)

```sh
uv run --with 'mcp>=2,<3' python /absolute/path/to/script/handoff-fox-jobs.py user@host mcp
```

## Manual hardware checks

- With the Mac menu closed, drop an empty folder onto the fox. The menu should stay closed. Open it and verify the rejection remains readable after the connection check would normally finish. Repeat with Quick Actions. Switch apps and verify the panel disappears.
- On Hyprland, check that `hyprctl devices` lists `hl-virtual-keyboard-waynergy`. A generic virtual keyboard name will not match the per-device repeat rule. With Waynergy active, check the Wayland `repeat_info` event for 25 repeats per second and a 550 ms delay, then reconnect and check again. Confirm the local keyboard keeps its own settings.

Five programs under `script/` need a live Linux host and a real pasteboard, so CI does not build or run them. They are what produced the evidence lines in `docs/SUPPORT.md`, and they are the fastest way to re-record a cell after changing the transport, the transfer path, or pairing.

Fixtures differ per program, and every check leaves state behind, so start each from a fresh account. `PairingChecks first-pair` wants a headless login with no `gliff-server` and no Wayland clipboard tools: it asserts the freshly installed receiver reports `needsGliff` and `clipboardAvailable == false`, so pairing from a graphical desktop aborts it right after installation. `PeerChecks` with a config saves a project it never removes. The programs that open a desktop or share a clipboard need a graphical Wayland session, and the two clipboard checks leave their fixtures on that session's clipboard (`ClipboardChecks push` its Mac text, `AutomaticClipboardChecks` `Existing Linux selection` and then its own text), so run them in a disposable one.

| Program | Arguments | What it exercises |
| --- | --- | --- |
| `PeerChecks.swift` | `ALIAS [SSH_CONFIG]` | Address validation always. With a config, an installed receiver that has no saved projects, plus an existing `~/demo-project` directory: it pairs, saves `Debian project` there, and gets the same project back on reconnect. Without one, listing the saved projects, `open`, `scrape`, and a build with a verified artifact; the host must already have a buildable `Waynergy Mac keymap` project and an `Open Design` project. |
| `PairingChecks.swift` | `ALIAS SSH_CONFIG RECEIVER_PATH unknown-host\|first-pair` | An unknown host key, then a first pairing that installs the receiver. Needs a headless alias with no receiver yet, no `gliff-server`, and no clipboard tools. `unknown-host` leaves the key untrusted, so between the two runs verify the fingerprint, trust the key, and set up key authentication. |
| `HandoffChecks.swift` | `send\|receive\|link ALIAS SSH_CONFIG PATH` | `send`: one file into the workspace inbox with a matching checksum, needing an `Open Design` project with `home` and `workspace` volumes. `receive`: takes the 4 MiB `handoff-reconnect-sample.bin` left queued by the interrupted-acknowledgment step, downloads it twice into `PATH`, and asserts a single copy of the expected size. `link`: checks the URL filter and has the host open an HTTPS link. |
| `ClipboardChecks.swift` | `push\|pull ALIAS SSH_CONFIG` | `push` refuses a concealed item, then sends UTF-8 text. `pull` expects the Linux clipboard to hold two lines; set it with `printf 'Linux → Mac λ\nFinal newline\n' \| wl-copy`. Both use a private pasteboard on the Mac. |
| `AutomaticClipboardChecks.swift` | `ALIAS SSH_CONFIG` | The watcher stream from both sides: each direction arrives without echo, a concealed Mac item stays local, and pause and resume keep the starting selections before sharing the next copy. |

Compile them the way `script/check_mac.sh` compiles its checks, replacing the checks file.

## What CI runs

`script/check_mac.sh` builds the app on macOS. On Linux, unit discovery runs the receiver and CLI suites, the documentation-site tests, and `script/test_ssh_roundtrip.py`, which starts a local `sshd` and drives the exact remote command and install bootstrap the app uses. That transport test skips itself when it cannot start `sshd` or when a receiver is already installed in the home directory.

## Preview verification

- On Apple Silicon and Omarchy, the installed Mac app opened both a physical mirror and a separate virtual screen over Tailscale. The private screen accepted keyboard input with Shift and punctuation.
- The viewer opened a private screen in Actual Size and recovered an interrupted SSH connection in the same process. The Omarchy laptop later suspended, resumed, and re-established keyboard and mouse sharing. The Apple Silicon Mac recorded a brief sleep and wake, with the same Mirror viewer present afterward. A sustained Mac sleep and a switch between LAN and Tailscale still need verification.
- An isolated receiver test rejected an unknown host key, installed on a verified login, and preserved the existing receiver on repeat pairing.
- Disposable clipboard and file fixtures passed both clipboard directions and checksum verification for file delivery. The Waynergy patch applied at its pinned revision.
- The Mac shortcut and the Citadel tray opened their quick panels.
- Isolated Citadel jobs returned exit status, logs, and a verified artifact across new SSH sessions. The supervisor-loss regression verifies process cleanup and project unlock. An interrupted acknowledgment test kept one copy of a transferred file across app restart.
- Developer ID and notarization are pending for a public Mac installer.

To prepare the public installer after Developer ID becomes available, inventory licenses in the bundled viewer runtime, sign nested components before the containing app using the same Developer ID team, notarize and staple the app, then verify it with Gatekeeper on a clean Apple Silicon Mac. Time first pairing after preparing the Linux SSH key and confirming its host fingerprint. [Apple notarization steps](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)

## Verify a new distribution

`docs/SUPPORT.md` lists a column for a Hyprland distribution other than Omarchy. Filling a cell there takes one run on that machine, in two halves, and neither half is optional — the Mac rows say nothing about the Linux side, and the Linux rows say nothing about what a Mac can reach.

Start on the Linux machine, from a checkout of this repository:

```sh
./script/verify_distro.sh --report fox-ferry-distro.md
```

It runs the receiver over the same JSON interface the Mac uses (`pair`, `job-list`, `agents`, `setup-hint`), so the answers are the ones a Mac will get rather than a shell impression of them. It reports the distribution, the session type, and the compositor it saw, records each host-side stage as pass or fail with the message behind the failure, and exits non-zero when a stage fails. Keep the report: it is the evidence line the support matrix needs.

Then run the checklist the script prints, from the Mac, against that machine. Record a failure with its exact stage and message — a named failure is worth more to the next reader than a blank cell. Two of these steps have no substitute: a transfer that is interrupted and retried with the same ticket, and one job preset.

Write the results into `docs/SUPPORT.md` in the same commit that names the distribution in the evidence list, and update the column heading if the distribution deserves its own. Leave a cell untested until its half of the run actually happened.
