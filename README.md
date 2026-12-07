# Fox Ferry

**Send files to Linux and open your Linux desktop from the Mac menu bar.**

Pair a Linux computer you already reach over SSH. Use Fox Ferry to send it a file, return to a saved project, or check a running job. If Linux is running a supported graphical session, you can also open its desktop in a Mac window.

[Build from source](docs/SETUP.md) · [Preview releases](https://github.com/Niraven/handoff-fox/releases) · [Tell us what works on your setup](https://github.com/Niraven/handoff-fox/issues/new?template=preview-feedback.md)

**Experimental source preview.** The Mac build uses an ad-hoc signature. A signed and notarized installer is still planned. The support matrix lists which actions have been verified on each setup. [Support matrix](docs/SUPPORT.md)

[Watch the launch film (11 seconds)](docs/media/fox-ferry-launch.mp4) · [Watch the vertical cut (11 seconds)](docs/media/fox-ferry-teaser.mp4)

![Fox Ferry menu bar popover with Open Desktop, Send and projects, and Clipboard controls](docs/images/mac-menu.png)

## What you can do

| When you need to… | Use Fox Ferry to… |
| --- | --- |
| Finish something on Linux | Resume a Hyprland desktop in Mirror or Private Screen and keep your preferred scale. |
| Move a file, link, or snippet | Choose a destination, send a file, and check its receipt in the transfer inbox. Send links or share plain text with a graphical Linux session. |
| Use one keyboard and mouse | With input sharing already configured, choose which edge of the Mac screen leads to Linux. |
| Pick up a project or run a job | Open a saved Linux folder or start an approved build preset that keeps running if your Mac disconnects. |

Pairing uses your existing SSH access. The Mac checks the Linux host key and installs a user-level receiver when needed. A Tailscale connection was used in the live desktop test. The Linux machine can also be reached through a verified SSH alias on your network.

The fox reacts to reconnects and can show the state of an approved Linux job. Drop local files or folders onto the Mac menu-bar fox icon, Mac Quick Actions, or the Linux tray card to send them to the paired device.

## Try the source preview

1. Build the Mac app on Apple Silicon and pair a Linux SSH address. [Setup guide](docs/SETUP.md)
2. Open the fox menu, check the destination beside **Send file…**, then choose a small file. The transfer inbox shows where it landed and lets you retry an interrupted send. [Send your first file](docs/SETUP.md#send-your-first-file)
3. To see your Linux screen, sign in to a supported Hyprland session, set up desktop sharing, and choose **Open Desktop** on the Mac. [Desktop setup](docs/SETUP.md#open-the-linux-desktop)

## What’s next

1. Verify physical sleep and wake, LAN-to-Tailscale recovery, and different keyboard and display setups.
2. Time a first pairing on a clean Mac and verify which actions work on Omarchy, another Hyprland distro, and headless Linux.
3. Test a Developer ID-signed, notarized Mac installer on a clean Mac.

[Product vision](VISION.md) · [Roadmap and acceptance tests](docs/ROADMAP.md) · [Contributor instructions](AGENTS.md)

[Development and upstream updates](docs/DEVELOPMENT.md) · [MIT license](LICENSE) · [Third-party notices](dependencies/licenses/README.md)

**Project files** · [Glossary](docs/GLOSSARY.md) · [Security policy](SECURITY.md) · [Receiver protocol](docs/PROTOCOL.md) · [Support matrix](docs/SUPPORT.md) · [Architecture](docs/ARCHITECTURE.md) · [Contributing](CONTRIBUTING.md)

