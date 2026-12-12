# Automatic source preview updates

Updates are off by default. Enable them separately on each computer where you want to follow `main`. This gives new code from the official repository permission to build and run as your user. The updater uses GitHub over verified HTTPS. It does not verify individual commit signatures or install a notarized release.

## Set up one checkout per computer

Use Python 3.9 or later and a dedicated, clean clone with the exact HTTPS origin below. If you already have that clone, run the commands from its root. On Mac, first [build and install Fox Ferry](SETUP.md) and keep the build tools installed. On Linux, the updater installs the receiver and refreshes the tray if you already use it.

```sh
git clone https://github.com/Niraven/fox-ferry.git
cd fox-ferry
python3 script/update_preview.py check
python3 script/update_preview.py run
python3 script/update_preview.py enable
python3 script/update_preview.py status
```

- `check` fetches the upstream revision and compares it with the checkout. It leaves the checkout and installed files alone.
- `run` does one update without enabling a schedule. The first run verifies and prepares the current revision even if the clone is already up to date.
- `enable` schedules hourly runs for this account. Linux uses the persistent systemd user timer `fox-ferry-preview.timer`. Mac uses the LaunchAgent `io.github.niraven.handofffox.preview`. The scheduler runs a private copy of the updater. Run `enable` again to refresh that copy or after moving the clone.
- `status` shows the local schedule setting, pause state, installed and staged revisions recorded by this updater, and last attempt. Check the actual scheduler with `systemctl --user status fox-ferry-preview.timer` or `launchctl print "gui/$(id -u)/io.github.niraven.handofffox.preview"`.

## Finish an update

**Linux** runs the protocol, transfer receipt and tray drop checks in a temporary home. New receiver requests use the new executable. Reopen the tray when convenient to load its new code. The updater leaves the running tray, input service, hotkeys, autostart files and pairing settings alone.

**Mac** runs the Mac checks and the release workflow’s `--package` build in a temporary clone. It stages a locally built, ad-hoc signed ZIP. Finish your transfers, close the viewer and forwarded ports, and quit Fox Ferry. Then run the following command and open Fox Ferry from your Applications folder.

```sh
python3 script/update_preview.py apply
```

`apply` works offline. It checks the staged revision against the clean checkout, verifies the ZIP digest, bundle identifier and code signature, and replaces only `~/Applications/Fox Ferry.app`. The previous app's backup location appears in the result. The updater never quits or relaunches the app.

## Pause, resume or disable

```sh
python3 script/update_preview.py pause
python3 script/update_preview.py resume
python3 script/update_preview.py disable
```

Pause takes effect at the next safety check. Resume allows the next scheduled run. Disable stops future scheduling and keeps installed files and staged work. If another update holds the lock, pause first and retry disable after it finishes.

## If an update waits or fails

The updater defers on a dirty or non-`main` checkout, a Git operation in progress, another update, or detected transfer, viewer or port-forward activity. Process checks are conservative and may also match another SSH forward. Leave your work in place and use a separate clone if needed. Only clean fast-forwards are allowed. The updater never resets, rebases or stashes work.

A failed fetch, test or build leaves the installed version in place. The next run retries, including when the checkout advanced but installation failed. Linux saves the prior files beside their replacements with the suffix `.preview.bak`. Pause updates before restoring a backup. On Mac, quit the app before moving the previous bundle back. To diagnose a build failure, run the [development checks](DEVELOPMENT.md) in a separate clone.

State lives under `${XDG_STATE_HOME:-$HOME/.local/state}/fox-ferry`, including `sync.lock` and `sync-pause`. Use only one scheduler per account. Disable any earlier custom sync job yourself before enabling this one.
