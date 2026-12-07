# Glossary

The words Fox Ferry uses in the menu, in the tray, and in these documents, with the module or command behind each one. Start here if a term in [Setup](SETUP.md) or [Architecture](ARCHITECTURE.md) needs a definition.

## Terms

| Term | What it means | Code and protocol |
| --- | --- | --- |
| **Ferry** | The app and the transport it runs: one Mac menu bar app, a user-level receiver on each paired machine, and the verified SSH connection between them. Nothing listens for inbound connections on the Mac. | `Sources/DesktopLink/`, `PeerClient.swift`, `peer/desktop_link_peer.py` |
| **Landing** | One paired machine. The Mac landing runs the menu bar app. A Linux desktop landing adds the tray and desktop sharing. A headless or cloud landing pairs the same way and runs no display. | Pairing state in `Workbench.swift`; the `pair` action |
| **Crossing** | Moving the pointer and keyboard across a screen edge, from the Mac to Linux and back over the opposite edge. | `InputService.swift`, `InputLayout.swift`; Deskflow on the Mac, Waynergy on Linux, over an SSH local forward to port 24800 |
| **Receiver** | `desktop-link-peer`, the user-level SSH endpoint on Linux. Pairing installs it under `~/.local/bin`; each request is one SSH command, one JSON document in, one JSON document out. | `peer/desktop_link_peer.py`, protocol version 1, [Receiver protocol](PROTOCOL.md) |
| **Ticket** | A stable 32-character ID for one file or link handoff. Every retry reuses it, so an interrupted transfer can finish without a second copy on Linux. | `--upload-ticket`, `upload-status`; `receipts/file-<ticket>.json` |
| **Receipt** | The receiver's confirmation of a handoff: the destination path and the SHA-256 of the bytes it wrote. A transfer is not delivered until the receipt says so. | `receipts/`, the `path` and `sha256` reply fields |
| **Control path** | The multiplexed SSH ControlMaster socket that probes, transfers, and streams reuse instead of opening a fresh connection for each request. When it is gone, the next request opens a new one. | `ssh -o ControlMaster=auto -S <socket> -o ControlPersist=300` in `PeerClient.swift` |
| **Headless bridge** | Display-free mode for a cloud VPS or GPU box. Files keep the ordinary ticket and receipt; clipboard items move with `--copy` and `--paste`, which read and write the shared clipboard without Wayland, X11, or the tray. | `desktop-link-peer --copy`, `desktop-link-peer --paste`, `--type image/png` |
| **Port handoff** | An on-demand loopback SSH tunnel that opens a service running on the remote `localhost:<port>` in your Mac browser, without exposing it to the network. A loopback link starts one; active tunnels are listed as **Forwarded Linux ports**. | `ssh -L 127.0.0.1:<local-port>:127.0.0.1:<port>`, `PortHandoff.swift` |
| **Peer discovery** | Filling **Discovered SSH addresses** in the pairing sheet for you: saved SSH aliases from your SSH configuration and Linux peers that Tailscale reports online, so you pick a name instead of typing an address. | SSH configuration lookup, `tailscale status --json`, `PeerDiscovery.swift` |
| **Sensitive selection** | A clipboard item that a password manager, a browser, or the app that copied it marked concealed or transient. Fox Ferry refuses to sync it and says so. | `protected_clipboard()` in the receiver; type hints `passwordmanagerhint`, `org.nspasteboard.concealedtype`, `org.nspasteboard.transienttype` |

## How the parts fit

```text
Mac landing                            Linux landing
─────────────────────────────────────  ────────────────────────────
Send file… ── ticket ───────────────►  receiver: desktop-link-peer
  ◄─ receipt: path, SHA-256 ───────    ~/.local/bin
Port handoff ── ssh -L <port> ──────►  localhost:<port>
Crossing ── pointer, keyboard ──────►  Waynergy
Headless ── --copy / --paste ───────►  no display needed
```

## How a file crosses

1. You pick a **landing** and choose **Send file…**. The app mints a **ticket** and names the destination before any bytes move.
2. The file travels over the **control path** to the **receiver**, which writes it inside the destination folder.
3. The receiver hashes what it wrote and returns a **receipt**. Only then does the transfer inbox say delivered and the fox react.
4. A retry reuses the same **ticket**, so the receiver can report where the file already landed instead of writing it twice.

## Related documents

[Setup](SETUP.md) · [Receiver protocol](PROTOCOL.md) · [Architecture](ARCHITECTURE.md) · [Support matrix](SUPPORT.md) · [Product vision](../VISION.md)
