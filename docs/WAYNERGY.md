# Waynergy session recovery

The [pinned Waynergy patch](../dependencies/waynergy-macos-keymap.patch) watches the Synergy session inside the connection. [Deskflow](https://github.com/deskflow/deskflow/blob/554230c8fd885af8b54f1ba54bbce61f4be2f5c0/src/lib/deskflow/ProtocolTypes.h#L471-L491) sends a four-byte `CALV` every three seconds by default, including while the keyboard and pointer are idle. After hello, Waynergy echoes complete heartbeats. Partial frames and unrelated traffic cannot keep a silent session alive.

The default deadline is 10 seconds. A negotiated `HART` interval allows three intervals or 10 seconds, whichever is longer. Disabling heartbeats or using a server older than protocol 1.3 disables idle expiry. A working heartbeat cannot detect a fault confined to input injection.

On expiry, Waynergy releases held keys, closes the socket and retries through its normal connection loop. Connect, TLS handshake and writes have bounded waits. Certificate checks still apply. The watchdog never starts Deskflow or a stopped service and records no input. A fresh connection still depends on the server and tunnel being available.

To verify in a disposable checkout of the [pinned revision](../dependencies/waynergy.json), apply the patch, then run `meson setup build`, `meson compile -C build` and `meson test -C build --print-errorlogs`. The session test uses local sockets and a simulated clock. No desktop or paired device is required.
