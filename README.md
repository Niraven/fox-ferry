# Fox Ferry

**Move between your Mac and Linux desktop with one keyboard and mouse.**

Slide the pointer across the shared edge, paste a screenshot, or drop a folder onto the fox. Fox Ferry lives in the Mac menu bar and the Linux tray. You can also open the Linux desktop in a Mac window when the other screen is out of reach.

[Get started](docs/SETUP.md) · [Supported setups](docs/SUPPORT.md) · [Preview builds](https://github.com/Niraven/fox-ferry/releases) · [Report a problem](https://github.com/Niraven/fox-ferry/issues/new?template=preview-feedback.md)

![The Mac menu with Files, Link and Clipboard beside the Linux tray with the edge shelf and Protected typing](docs/images/mac-menu.png)

**Source preview** for Apple Silicon Macs running macOS 14 or later. Omarchy with Hyprland is the primary Linux desktop. The Mac app is signed locally. Developer ID signing and notarization are pending.

## Try a handoff

1. [Build Fox Ferry](docs/SETUP.md#what-you-need) and pair the Linux SSH address you already use. Check the host fingerprint before trusting a new device. Fox Ferry installs a user-level receiver over SSH.
2. On the Mac, choose **Files** or drop a file onto the menu-bar fox. Check the destination in **All controls → Transfer inbox**. Retry there if the connection drops.
3. For the return trip, enable **Receive handoffs** for that device and [install the Linux tray](docs/SETUP.md#quick-actions-clipboard-and-projects). Choose **Show edge shelf** on Linux and drop a file onto the fox. It can wait in the queue until the Mac returns.

## Work across both screens

| What you want to do | Where to start |
| --- | --- |
| Move the pointer between screens | With Deskflow and Waynergy configured, open **Mouse & keyboard** and choose the side Linux sits on. Fox Ferry checks for display changes while connected. |
| Stop a delayed key release from repeating a letter | Enable [Protected typing](docs/SETUP.md#protected-typing) with the patched Waynergy client. Holding a letter sends it once. Backspace and arrows still repeat. |
| Copy on one computer and paste on the other | Use **Clipboard** for plain text. Opt into automatic sync per device for new text and PNG screenshots over an active input or desktop connection. |
| See Linux on your Mac | Choose **Open Desktop** to mirror the display or use a private screen. Press **Shift + Esc** to release the viewer keyboard. |
| Pick up a project | Open a saved folder or run a Linux-approved job. A job can keep running while the Mac disconnects. |

Use **Control + Option + J** on Mac or the optional **Ctrl + Alt + J** shortcut on Linux for Quick Actions. Closing the panel leaves transfers running.

Files, links and clipboard data travel over your existing SSH connection. Linux-to-Mac files use a queue that the Mac checks, so the Mac needs no incoming SSH connection. [How handoffs work](docs/ARCHITECTURE.md) · [Security](SECURITY.md)

## Install and maintain

[Setup and upgrades](docs/SETUP.md) · [Optional hourly updates](docs/UPDATES.md) · [Input recovery](docs/WAYNERGY.md) · [Cloud and headless Linux](docs/SETUP.md#cloud-and-headless-linux)

[Watch the 11-second launch film](docs/media/fox-ferry-launch.mp4) · [Vertical cut](docs/media/fox-ferry-teaser.mp4)

## Contribute

[Vision](VISION.md) · [Roadmap](docs/ROADMAP.md) · [Development and tests](docs/DEVELOPMENT.md) · [Contributing](CONTRIBUTING.md) · [Receiver protocol](docs/PROTOCOL.md) · [Glossary](docs/GLOSSARY.md) · [Changelog](CHANGELOG.md)

[MIT license](LICENSE) · [Third-party notices](dependencies/licenses/README.md)
