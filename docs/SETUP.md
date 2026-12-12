# Build and try Fox Ferry

## What you need

- An Apple Silicon Mac, Xcode Command Line Tools, and Homebrew. The current app targets macOS 14 or later. The preview was built and run on one Apple Silicon Mac.
- A Linux account accessible with an OpenSSH key and Python 3.9 or later. A saved SSH alias can specify a port, identity, or jump host.
- **Open Desktop** includes its Mac viewer. On Linux, set up desktop sharing by installing the Linux desktop-sharing server and signing in to Hyprland. Omarchy is the tested desktop. [Linux desktop sharing setup](https://github.com/omacom/gliff)
- For the optional Linux tray, GTK 4.12 or later and PyGObject. A StatusNotifier tray host displays the icon. The launcher also opens the card directly. [GTK version reference](https://docs.gtk.org/gtk4/method.CssProvider.load_from_string.html)

## Build the Mac app from `main`

```sh
brew install pkg-config gtk4 libadwaita rustup
git clone https://github.com/Niraven/fox-ferry.git
cd fox-ferry
./script/build_and_run.sh --install
```

Upgrading from Handoff Fox? Run the same install command. Fox Ferry keeps your paired devices, transfer history and receive folders.

The build uses `rustup` and `cargo` from your PATH. It verifies the desktop viewer’s pinned source checksum and packages the viewer with Fox Ferry. The fox uses the existing macOS SSH configuration and registers a user login item.

The preview is for local builds. `./script/build_and_run.sh --package` creates an ad-hoc signed test ZIP for local verification. Developer ID signing and notarization are needed for the planned public Mac installer. [Apple’s signing guidance](https://developer.apple.com/developer-id/)

For optional hourly source updates, see [Updates](UPDATES.md). Use one scheduler per computer and a dedicated clean checkout of `main`. The Mac stages a package for you to apply after quitting the app.

## Pair and open Linux

1. Click the fox in the Mac menu bar. Enter the SSH alias or `user@hostname` you use to sign in to Linux, then choose **Pair Linux**. To add another computer later, open **All controls** and choose **+**.
2. If Fox Ferry asks you to trust a new host, compare the fingerprint with the host key on the Linux computer. Choose **Trust and pair** once they match. Fox Ferry installs its receiver under `~/.local/bin` for that Linux account.
3. Choose **Files** for a first transfer, or **Open Desktop** if you have set up Linux desktop sharing. If an action is unavailable, open **All controls** and choose **Check connection** to see which part of the connection needs attention.

If you already installed the receiver with an earlier preview, run `./script/install_peer.sh` on Linux from the same checkout to update it. If you use the Linux tray, update it with `./script/install_omarchy.sh` and reopen it.

## Send your first file

1. In the Mac fox menu, check the Linux device and destination. Use the drive menu above **Files** to change where files land.
2. Choose **Files** and pick a small file. The file chooser shows the device, destination volume, and 10 GiB limit. Choose **Send** to confirm. You can select several files or folders at once. Fox Ferry sends each folder as a ZIP.
3. Open **All controls** and expand **Transfer inbox**. With the current receiver, a delivered file has a confirmed destination on Linux. If the connection drops, reconnect and choose **Retry** on the same entry.

File delivery works on a Linux machine without a graphical desktop.

### Drop at the screen edge, paste on arrival

- **Mac to Linux** — Drag files or folders to the shared edge and release on the fox. The shelf defaults to the right edge when there is no saved layout. You can also drop directly onto the menu-bar icon. The menu stays closed.
- **Linux to Mac** — Enable **Receive handoffs** for the device on Mac. On Wayland with GTK 4 Layer Shell and its introspection bindings, open the Linux tray card, choose **Left edge** or **Right edge**, then **Show edge shelf**. Drop onto **Drop to Mac** within 30 seconds. The shelf closes after a drop or timeout. It leaves ordinary edge crossings alone. You can also bind `desktop-link --shelf left` or `desktop-link --shelf right` to a shortcut. On unsupported desktops use the tray card.
- **Paste on arrival:** a landed file is also placed on the receiving computer’s clipboard as a file list. Click any chat box, editor, or upload field and press **Ctrl + V** on Linux or **Cmd + V** on Mac to attach the file without browsing for it. This is best effort: if no graphical clipboard is available, the transfer still completes normally.

## Open the Linux desktop

Sign in to Hyprland on Linux and install the desktop-sharing server. If setup is incomplete, **All controls** shows the setup guide or an installation command when available. [Linux server installation](https://github.com/omacom/gliff)

Choose **Open Desktop** to mirror the Linux display. For a separate virtual screen in the same Linux login, choose **Private Screen** in **Desktop options**. Press **Shift + Escape** to return input to the Mac.

**Actual Size** maps each streamed pixel to one Mac display pixel and can clip the edges. Changing between **Fit** and **Actual Size** reopens the viewer and can replace a private virtual screen. Fox Ferry remembers your choice for each device and retries after a lost connection. Closing the viewer ends the session and its retries.

## Mouse and keyboard sharing

Mouse crossing requires an existing Deskflow server on Mac and Waynergy user service on Linux. SSH pairing alone enables file transfers. For an existing input setup, make sure the Mac preference `initialLinuxPeer` matches the paired SSH address. If needed, quit Fox Ferry, run `defaults write io.github.niraven.handofffox initialLinuxPeer -string 'YOUR_SSH_ALIAS'` with that address and reopen the app. This also sets the fallback peer for incoming handoffs. Check **Receive handoffs** under **All controls**.

Fox Ferry refreshes input when the connection returns after wake or an interruption. A paused input service stays paused. If you turned Tailscale off, reconnect it from the Tailscale menu to make that route available again.

Open **Mouse & keyboard** in the Mac fox menu. Choose the diagram that matches where your Linux computer sits. The right edge means the far-right edge of your Mac’s combined desktop when you use an external display. This control works with an existing two-computer input setup where crossing the opposite edge takes you back. Applying it reloads the running input service briefly.

Cross the selected edge of the Mac desktop to move to Linux. Cross the opposite edge of the Linux desktop to return. The Fox status names the layer that needs attention, such as Tailscale, SSH, or mouse and keyboard sharing. Open **Mouse & keyboard** to see what to check next.

On Omarchy, run `./script/install_hypr_hotkey.sh` to install or refresh the shortcut and shared keyboard settings. The Waynergy virtual keyboard waits 550 ms before repeating a held key at 25 characters per second. This gives delayed key releases time to arrive. The physical keyboard keeps its usual settings.

### Protected typing

For repeated letters from the Mac keyboard, install the [patched client](WAYNERGY.md) on Linux. You need Git, Python 3, a C compiler, pkg-config, Meson, Ninja, Wayland development files, wayland-scanner, libxkbcommon and libtls.

```sh
bash script/check_waynergy_patch.sh --install
bash script/install_peer.sh
bash script/install_omarchy.sh
```

The first command builds and tests the pinned revision before replacing `~/.local/bin/waynergy`. It backs up an existing binary and leaves your current session running. Confirm that the user service uses that path. Move the pointer back to the Mac, reconnect sharing and reopen the tray.

Open **Mouse & keyboard → Protected typing** on Mac or use the switch on the Linux tray card. Changing it briefly reconnects active input. Each A–Z press sends a complete tap, including with Shift or Caps Lock. Double taps, navigation, Backspace and Control, Alt or Super shortcuts keep working. **Holding a letter for repeat or movement stops working** on the shared keyboard until you turn the switch off.

New installations default to off. The installer preserves an existing `~/.config/waynergy/tap_letters` file. An explicit `tap_letters` assignment in `config.ini` or `config.ini.d` takes precedence and hides the switch. Stock Waynergy does not provide this feature.

### If mouse or keyboard sharing stops

A live Waynergy client can keep a dead TLS session open, so the Fox can still say **Connected** while the pointer does nothing. Reconnect from either side.

- **Mac menu:** **Reconnect keyboard sharing** restarts the Linux input client over the paired SSH connection. It appears while sharing is running.
- **Linux tray:** the refresh button in the card header restarts the same user unit.
- **Linux terminal:** `~/.local/bin/desktop-link --reconnect-input` restarts the same unit and prints the status it reads afterwards.
- **Linux doctor:** `~/.local/bin/desktop-link --doctor` prints the resolved unit, active state, socket, Waynergy process, and the unit's restart limits.

The receiver and tray resolve a running Waynergy unit automatically. Set `HANDOFF_FOX_INPUT_UNIT` only when the unit has an unusual name. `./script/install_omarchy.sh` adds a 12-hour recycle for the detected unit; on a custom setup run `./script/install_input_watchdog.sh --unit NAME` once.

While connected, Fox Ferry checks for Mac display changes and samples the Linux layout about every 12 seconds. It waits for a stable sample, maps the usable outer edges and reloads Deskflow only if the links change. After docking, allow a few seconds and cross the outermost edge, away from the dock. For displays separated by a gap, Fox Ferry uses the longest continuous span. If the layout cannot be read, it keeps the saved links.

## Quick actions, clipboard, and projects

- **Control + Option + J** opens the Mac quick panel for the last desktop, file, link, screenshot, or saved project. On Omarchy, `./script/install_hypr_hotkey.sh` adds **Ctrl + Alt + J** for the Linux quick panel.
- The Mac menu and Quick Actions close when Fox Ferry loses focus. Press **Esc** or use the close button to dismiss them. Dropping files on the menu-bar fox or Edge Drop Shelf leaves the menu closed. Open it to see a recent delivery or retry a failed transfer. After five minutes, look under **All controls → Transfer inbox** for completed deliveries.
- Drop one or more files or folders directly onto the Mac menu-bar Fox icon to send them to the named Linux device. On Omarchy, drop them onto the fox on the tray card to queue them for the Mac. The card reports queued or delivered, offers **Retry** when a transfer fails, and confirms delivery from the Mac's receipt.
- A dropped folder is zipped automatically on either Mac or Linux before it is sent, so the receiving machine gets `<folder>.zip` with the folder's files inside. Folders that are empty, larger than 10 GiB, or contain a key or certificate file (`.pem`, `.key`, `.p12`, `.kdbx`, `credentials`, `cookies`) are not sent, and symlinks inside a dropped folder are skipped.
- To glance at Linux jobs, open **More actions** in the Mac menu and enable **Show Linux jobs**. Choose a job to see its logs or artifact. The glance view refreshes while the menu is open.
- To open a web link on the Linux desktop, choose **Link**. To return to a Linux project, open **All controls**, choose **Save folder…**, and enter its Linux path. Saved projects let you open a folder or terminal and run approved presets.
- **Clipboard** provides manual plain-text copy in both directions. Enable **Automatic** per device to share new text up to 64 KiB and PNG screenshots up to 16 MiB. On Wayland, install `wl-copy` and `wl-paste` and connect input sharing or open the desktop. Start copying after the menu says sharing is connected. Reconnecting starts with a fresh clipboard. Sensitive markers depend on the source app, so turn sharing off before handling secrets.
- For Linux-to-Mac handoffs, install the optional Linux tray using `./script/install_omarchy.sh`. Enable receiving from that device during pairing or under **Check connection**. The Linux quick panel queues files and links while the Mac is away. The Mac defaults to `~/Downloads/Handoff Fox` and lets you choose another folder for that peer.

## Cloud and headless Linux

A cloud VPS, a GPU box, or any server you reach over SSH pairs like a desktop. There is no display and no tray.

1. Enter its SSH alias or `user@hostname` and choose **Pair Linux**. Compare the host key fingerprint, then choose **Trust and pair**.
2. The receiver installs under `~/.local/bin`. **Files**, saved projects, approved jobs, and the shared clipboard work as they do on a desktop. **Open Desktop**, crossing, and the tray card need a graphical session, so they are unavailable here.
3. A host saved directly in `~/.ssh/config` appears under **Discovered SSH addresses** through peer discovery, beside Linux peers that Tailscale reports online.

Headless file delivery uses the same ticket and receipt as a desktop. Nothing about where the file lands changes.

### Clipboard without a display

The headless bridge moves clipboard items over the same SSH connection. `--copy` reads standard input and stores it as the shared clipboard. `--paste` writes the shared clipboard to standard output.

```sh
# Put the last 200 lines of a log on the shared clipboard
tail -n 200 build.log | desktop-link-peer --copy

# Save the shared clipboard into a file
desktop-link-peer --paste > note.txt

# Move a PNG in either direction
desktop-link-peer --copy --type image/png < diagram.png
desktop-link-peer --paste --type image/png > diagram.png
```

Text is capped at 64 KiB. A PNG image travels as `image/png`, up to 16 MiB. With **Automatic** clipboard enabled for the device, this is the same clipboard the Mac sees: copy on the box and paste on the Mac, or the other way. Automatic sharing skips a selection that its source marked concealed or transient, including a password-manager entry.

Inside `tmux`, `--copy` also loads the text into the tmux paste buffer, so it stays available when the SSH session drops.

### Open a dev server in your Mac browser

A dev server on a cloud box usually listens on `localhost` and cannot be reached from your Mac. Port handoff tunnels that port to your Mac instead of exposing it.

1. Start the server on the box as usual, for example `npm run dev`, and note the port it prints.
2. Queue its address from the box: `desktop-link-peer --queue link http://localhost:3000`.
3. Fox Ferry opens an SSH forward to that port and opens the page in your Mac browser at a loopback address.

Open the Fox Ferry menu-bar panel to see active tunnels under **Forwarded Linux ports**. Choose **Stop** to close one; switching devices or quitting Fox Ferry closes them all. If nothing opens, check that receiving is enabled for this device under **Check connection**.

Only the port you name is forwarded, and the tunnel listens on `127.0.0.1` on the Mac, so neither the tunnel nor the service is reachable from your network.

## Tested Linux setups

| Linux setup | Verified |
| --- | --- |
| Omarchy with Hyprland and desktop sharing | Pairing, Mirror and Private Screen over Tailscale, reconnect after interrupting SSH, and the GTK tray. |
| Debian 13 without a desktop | Fresh SSH receiver installation and job listing. Receiver installation took under two seconds after key and host trust setup in the test fixture. |

Keyboard and clipboard support depend on the desktop session and input pairing. First-time onboarding on a clean Mac and desktop control on a second Hyprland distro remain to be verified.

## Send feedback

Tell us your Mac version, Linux distro and compositor, whether you used LAN or Tailscale, and where you got stuck. [Preview feedback](https://github.com/Niraven/fox-ferry/issues/new?template=preview-feedback.md)
