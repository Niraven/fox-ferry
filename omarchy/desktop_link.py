#!/usr/bin/env python3
"""Controls for the user's paired Mac input on the Omarchy desktop."""

from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import argparse
import json
import os
import re
import shutil
import stat
import subprocess
import tempfile
import time
import zipfile

DEFAULT_INPUT_UNIT = "citadel-waynergy.service"


def command(*args):
    return subprocess.run(args, capture_output=True, text=True, timeout=5, check=False)


def input_unit():
    """Resolve the user's input unit, preferring an explicit valid override."""
    override = os.environ.get("HANDOFF_FOX_INPUT_UNIT", "").strip()
    if override and re.fullmatch(r"[A-Za-z0-9:_.@{}.-]+\.service", override):
        return override
    listed = command("systemctl", "--user", "list-units", "--type=service", "--state=running",
                     "--no-legend", "--plain")
    names = [line.split()[0] for line in listed.stdout.splitlines() if line.split()]
    if DEFAULT_INPUT_UNIT in names:
        return DEFAULT_INPUT_UNIT
    for name in names:
        if "waynergy" in name.lower():
            return name
    return DEFAULT_INPUT_UNIT


def read_status():
    result = command("systemctl", "--user", "show", "-p", "ActiveState", "-p", "MainPID",
                     "--", input_unit())
    fields = dict(line.split("=", 1) for line in result.stdout.splitlines() if "=" in line)
    active = fields.get("ActiveState") == "active"
    pid = fields.get("MainPID", "")
    connected = False
    if active and pid.isdecimal() and int(pid) > 0:
        sockets = command("ss", "-Htnp", "state", "established", "dport = :24800")
        connected = sockets.returncode == 0 and any(
            "127.0.0.1:24800" in line and re.search(rf'\("waynergy",pid={pid},', line)
            for line in sockets.stdout.splitlines()
        )
    return {"active": active, "connected": connected}


def just_connected(previous, current):
    return previous is False and current is True


def read_doctor():
    """Read the input service, its process, its socket, and its limits."""
    status = read_status()
    unit = input_unit()
    limits = command("systemctl", "--user", "show", "-p", "RuntimeMaxUSec", "-p", "Restart",
                     "--", unit)
    fields = dict(line.split("=", 1) for line in limits.stdout.splitlines() if "=" in line)
    process = command("pgrep", "-x", "waynergy")
    listener = command("ss", "-Hltn", "sport = :24800")
    return {
        "unit": unit,
        "active": status["active"],
        "connected": status["connected"],
        "waynergy": process.returncode == 0 and bool(process.stdout.strip()),
        "socket": listener.returncode == 0 and bool(listener.stdout.strip()),
        "runtimeMax": fields.get("RuntimeMaxUSec", ""),
        "restart": fields.get("Restart", ""),
    }


def read_json(*args):
    try:
        result = command(*args)
        return json.loads(result.stdout) if result.returncode == 0 else None
    except (OSError, ValueError, subprocess.SubprocessError):
        return None


def read_activity():
    health = command("curl", "-fsS", "--max-time", "3", "-o", "/dev/null", "http://127.0.0.1:8001/health")
    hermes = command("systemctl", "--user", "is-active", "hermes-gateway.service")
    herdr = read_json("herdr", "agent", "list")
    factory = read_json(str(Path.home() / ".local/bin/citadel-factory"), "stats", "--json")
    agents = herdr.get("result", herdr).get("agents") if isinstance(herdr, dict) else None
    statuses = factory.get("by_status") if isinstance(factory, dict) else None
    return {
        "scraperReady": health.returncode == 0,
        "hermesActive": hermes.returncode == 0,
        "herdrAgents": len(agents) if isinstance(agents, list) else None,
        "reviews": int(statuses.get("review", 0)) if isinstance(statuses, dict) else None,
        "workspaceFreeGiB": shutil.disk_usage("/workspace").free // 2**30
        if os.path.ismount("/workspace") else None,
    }


def control(verb):
    result = command("systemctl", "--user", verb, "--", input_unit())
    if result.returncode:
        if verb == "restart":
            return "Could not reconnect keyboard and mouse sharing."
        return f"Could not {verb} keyboard and mouse sharing."
    return None


SHORTCUTS = ("hermes", "herdr", "workspace")


def open_shortcut(target):
    if target == "workspace":
        args = ("xdg-open", "/workspace")
    elif target == "hermes":
        args = ("gtk-launch", "com.nousresearch.hermes")
    elif target == "herdr":
        herdr = shutil.which("herdr")
        if not herdr:
            raise OSError("Herdr is not installed")
        if shutil.which("omarchy-launch-terminal") and shutil.which("foot"):
            args = ("foot", "--app-id=io.github.niraven.handofffox.herdr", "--title=Herdr", herdr)
        else:
            args = ("xdg-terminal-exec", herdr)
    else:
        raise ValueError("Unknown Fox Ferry shortcut")
    if shutil.which("systemd-run"):
        result = command("systemd-run", "--user", "--quiet", "--collect", "--property=Type=exec",
                         "--property=ExitType=cgroup", "--", *args)
        if result.returncode == 0:
            return
        if not (os.environ.get("WAYLAND_DISPLAY") or os.environ.get("DISPLAY")):
            raise OSError("The graphical session is unavailable")
    subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                     stderr=subprocess.DEVNULL, start_new_session=True)


TRAY_ITEM = """
<node><interface name="org.kde.StatusNotifierItem">
    <property name="Category" type="s" access="read"/>
    <property name="Id" type="s" access="read"/>
    <property name="Title" type="s" access="read"/>
    <property name="Status" type="s" access="read"/>
    <property name="IconName" type="s" access="read"/>
    <property name="IconPixmap" type="a(iiay)" access="read"/>
    <property name="ItemIsMenu" type="b" access="read"/>
    <property name="ToolTip" type="(sa(iiay)ss)" access="read"/>
    <method name="Activate"><arg type="i" direction="in"/><arg type="i" direction="in"/></method>
    <method name="SecondaryActivate"><arg type="i" direction="in"/><arg type="i" direction="in"/></method>
    <method name="ContextMenu"><arg type="i" direction="in"/><arg type="i" direction="in"/></method>
    <signal name="NewIcon"/><signal name="NewToolTip"/>
</interface></node>
"""


def attention_summary(info):
    if not info:
        return ""
    reasons = []
    if info["reviews"]:
        reasons.append(f'{info["reviews"]} in review')
    free = info["workspaceFreeGiB"]
    if free is not None and free < 15:
        reasons.append("Workspace low")
    return " · ".join(reasons)


MAX_DROP_BYTES = 10 * 1024 * 1024 * 1024
MAX_DROP_ENTRIES = 2_000
MAX_DROP_DEPTH = 32
SENSITIVE_DROP_EXTENSIONS = (".pem", ".key", ".p12", ".kdbx")
SENSITIVE_DROP_NAMES = {"credentials", "cookies"}
DROP_NAME_BYTES = 220


def drop_size_limit(max_bytes):
    if max_bytes >= 2**30 and max_bytes % 2**30 == 0:
        return f"{max_bytes // 2**30} GiB"
    if max_bytes >= 2**20 and max_bytes % 2**20 == 0:
        return f"{max_bytes // 2**20} MiB"
    return f"{max_bytes} bytes"


def archive_name(folder):
    """Name a dropped folder's archive so the receiver accepts the filename."""
    stem = folder.name.lstrip(".") or "folder"
    while len(f"{stem}.zip".encode()) > DROP_NAME_BYTES and stem:
        stem = stem[:-1]
    return f"{stem or 'folder'}.zip"


def zip_folder(folder, max_bytes):
    """Archive a dropped folder into a private temporary directory without following symlinks."""
    import stat as stat_mod

    filename = archive_name(folder)
    limit = drop_size_limit(max_bytes)
    dir_flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
    file_flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | os.O_NONBLOCK
    root_fd = os.open(folder, dir_flags)
    staging = Path(tempfile.mkdtemp(prefix="handoff-fox-drop-"))
    archive = staging / filename
    total = 0
    packed = 0
    entries = 0

    def walk_fd(dir_fd, prefix, depth, bundle):
        nonlocal total, packed, entries
        if depth > MAX_DROP_DEPTH:
            raise ValueError("That folder is nested too deeply to send.")
        dup_fd = os.dup(dir_fd)
        try:
            with os.scandir(dup_fd) as it:
                names = sorted(entry.name for entry in it)
        except BaseException:
            # os.scandir closes dup_fd on exit, only close if scandir itself failed before taking ownership.
            raise
        for name in names:
            if name == ".DS_Store":
                continue
            if "\\" in name or "/" in name or name in {".", ".."}:
                raise ValueError(f"The folder contains an unsupported filename ({name}).")
            entries += 1
            if entries > MAX_DROP_ENTRIES:
                raise ValueError("That folder has too many items to send at once.")
            st = os.stat(name, dir_fd=dir_fd, follow_symlinks=False)
            if stat_mod.S_ISLNK(st.st_mode):
                continue
            rel = f"{prefix}/{name}" if prefix else name
            if stat_mod.S_ISDIR(st.st_mode):
                child_fd = os.open(name, dir_flags, dir_fd=dir_fd)
                try:
                    walk_fd(child_fd, rel, depth + 1, bundle)
                finally:
                    os.close(child_fd)
            elif stat_mod.S_ISREG(st.st_mode):
                lower = name.lower()
                if lower in SENSITIVE_DROP_NAMES or lower.endswith(SENSITIVE_DROP_EXTENSIONS):
                    raise ValueError(f"{name} looks like a credential, so the folder was not sent.")
                child_fd = os.open(name, file_flags, dir_fd=dir_fd)
                try:
                    fst = os.fstat(child_fd)
                    if not stat_mod.S_ISREG(fst.st_mode):
                        raise ValueError(f"{name} changed while preparing the ZIP.")
                    with bundle.open(rel, "w", force_zip64=True) as out:
                        while True:
                            chunk = os.read(child_fd, 262_144)
                            if not chunk:
                                break
                            total += len(chunk)
                            if total > max_bytes:
                                raise ValueError(f"That folder is larger than {limit}.")
                            out.write(chunk)
                    packed += 1
                finally:
                    os.close(child_fd)

    try:
        with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_DEFLATED) as bundle:
            walk_fd(root_fd, "", 0, bundle)
        if not packed:
            raise ValueError("That folder has no files to send.")
        if archive.stat().st_size > max_bytes:
            raise ValueError(f"That folder is larger than {limit}.")
    except BaseException:
        shutil.rmtree(staging, ignore_errors=True)
        raise
    finally:
        os.close(root_fd)
    return archive, staging


def prepare_drop_item(path, max_bytes=MAX_DROP_BYTES):
    """Prepare one dropped file or folder for queueing, rejecting symlinks."""
    source = Path(path)
    if source.is_symlink():
        raise ValueError("Drop the original file or folder instead of a symbolic link.")
    if source.is_dir():
        return zip_folder(source, max_bytes)
    return source, None


def prepare_drop_paths(paths, max_bytes=MAX_DROP_BYTES):
    """Turn dropped files and folders into sendable paths plus their cleanup directories."""
    prepared = []
    try:
        for path in paths:
            prepared.append(prepare_drop_item(path, max_bytes))
    except BaseException:
        for _send_path, staging in prepared:
            if staging is not None:
                shutil.rmtree(staging, ignore_errors=True)
        raise
    return prepared


def queue_timeout(size):
    """Seconds to queue one payload at the 2 MiB/s transfer floor.

    The ceiling is the 10 GiB budget (5240s), the same cap as a Mac transfer.
    Hashing happens in that same read, so the limit is 5240 rather than
    600 plus the budget. A non-positive size stays at the 600s minimum, which
    is also what a directory drop uses.
    """
    rate = 2 * 1024 * 1024
    if size < 0:
        size = 0
    budget = 120 + size // rate
    cap = 120 + (10 * 1024 * 1024 * 1024) // rate
    return max(600, min(budget, cap))


def queue_timeout_for(path):
    """Regular files use their size. A directory path stays at the minimum.

    Queue the prepared archive, not the folder: the copy that can run long is the zip.
    """
    try:
        info = os.lstat(path)
    except OSError:
        return queue_timeout(0)
    if not stat.S_ISREG(info.st_mode):
        return queue_timeout(0)
    return queue_timeout(info.st_size)


def append_tickets(existing, new):
    """Keep ticket ids already being watched and append new ones."""
    watched = list(existing)
    for ticket in new:
        if ticket not in watched:
            watched.append(ticket)
    return watched


def peer_call(*args, payload=None, timeout=20):
    peer = str(Path.home() / ".local/bin/desktop-link-peer")
    completed = subprocess.run((peer, *args), input=json.dumps(payload) if payload else "",
                               capture_output=True, text=True, timeout=timeout, check=False)
    answer = json.loads(completed.stdout)
    if not answer.get("ok"):
        raise ValueError(answer.get("error") or "Handoff could not be completed.")
    return answer


def recent_project_file():
    state = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state")) / "desktop-link"
    return state / "gtk-last-project"


def remember_project(project_id):
    path = recent_project_file()
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    with tempfile.NamedTemporaryFile(dir=path.parent, mode="w", delete=False) as staging:
        staged = Path(staging.name)
        try:
            staging.write(project_id + "\n")
            staging.flush()
            os.replace(staged, path)
        finally:
            staged.unlink(missing_ok=True)


def protected_typing(enabled=None):
    """Read or set tap mode. Older receivers have no such action."""
    payload = {"version": 1, "action": "input-typing"}
    if enabled is not None:
        payload["enabled"] = enabled
    try:
        result = peer_call(payload=payload)
    except (OSError, ValueError, subprocess.SubprocessError):
        return None
    if result.get("supported") is True and isinstance(result.get("enabled"), bool):
        return result["enabled"]
    return None


def edge_monitor(monitors, side):
    """Choose a physical outer edge, skipping internal seams and using logical pixels."""
    def coordinate(monitor):
        frame = monitor.get_geometry()
        return -frame.x if side == "left" else frame.x + frame.width

    return max(monitors, key=coordinate, default=None)


def load_layer_shell(gi):
    # gtk4-layer-shell must load before GTK so it can wrap the Wayland calls.
    if not os.environ.get("WAYLAND_DISPLAY"):
        return None
    import ctypes
    try:
        gi.require_version("Gtk4LayerShell", "1.0")
        ctypes.CDLL("libgtk4-layer-shell.so.0", mode=ctypes.RTLD_GLOBAL)
        from gi.repository import Gtk4LayerShell
        return Gtk4LayerShell
    except (ImportError, ValueError, OSError):
        return None


def open_panel(start_hidden, show_handoff=False, shelf_side=None):
    os.environ.setdefault("GSK_RENDERER", "cairo")
    import gi

    gi.require_version("Gtk", "4.0")
    gi.require_version("Gdk", "4.0")
    gi.require_version("GdkPixbuf", "2.0")
    layer = load_layer_shell(gi)
    from gi.repository import Gdk, GdkPixbuf, Gio, GLib, Gtk, Pango

    app = Gtk.Application(application_id="io.github.niraven.handofffox")

    def activate(application):
        if application.get_windows():
            window = next(window for window in application.get_windows() if window.get_title() == "Fox Ferry")
            if window.get_visible():
                window.hide()
            else:
                window.present()
            return

        application.hold()
        executor = ThreadPoolExecutor(max_workers=2)
        state = {"status": None, "busy": False, "loading": False, "attention": "", "title": "Checking link"}
        window = Gtk.ApplicationWindow(application=application, title="Fox Ferry", hide_on_close=True)
        window.set_resizable(False)
        window.add_css_class("desktop-link")
        style = Gtk.CssProvider()
        style.load_from_string("""
            window.desktop-link { border-radius: 20px; }
            window.desktop-link headerbar {
                min-height: 0; padding: 10px 12px 4px; background: transparent;
                box-shadow: none; border: 0;
            }
            .desktop-link button, .desktop-link entry {
                min-height: 28px; padding: 3px 10px; border-radius: 20px;
            }
            .desktop-link button.image-button { min-width: 28px; padding: 3px; }
            .desktop-link .fox-heading { font-weight: 800; font-size: 1.2em; }
            .desktop-link .fox-status, .desktop-link .fox-key { font-size: .9em; opacity: .8; }
            .desktop-link .fox-status.connected { opacity: 1; }
            .desktop-link .fox-emblem {
                min-width: 50px; min-height: 50px; background-color: rgba(255,145,50,.17);
                border: 1px solid rgba(249,134,38,.4); border-radius: 28px;
            }
            .desktop-link .fox-face { transition: transform 135ms ease-out; }
            .desktop-link .fox-face.perked { transform: rotate(-5deg); }
            .desktop-link .fox-face.hop { transform: translateY(-4px); }
            .desktop-link .fox-spark { background-color: #ff952e; }
            .desktop-link .fox-primary, .desktop-link switch:checked {
                background: #ff994a; color: #39200d; border: 1px solid rgba(145,62,10,.42);
                text-shadow: none; box-shadow: none;
            }
            .desktop-link .fox-primary { min-height: 32px; font-weight: 700; }
            .desktop-link .fox-primary:hover { background: #ffac68; }
            .desktop-link .fox-primary:active { background: #f58938; }
            .desktop-link .fox-details, .desktop-link .fox-receipt {
                padding: 9px 12px; background: alpha(currentColor, .055);
                border-radius: 18px;
            }
            .desktop-link .fox-receipt { background: rgba(255,145,50,.14); }
            .desktop-link .fox-transfer-error, .desktop-link .warning { font-weight: bold; }
            .desktop-link .fox-key { font-family: monospace; }
            .desktop-link:drop(active) .fox-emblem, .desktop-link .fox-shelf > box:drop(active) {
                background: rgba(255,145,50,.32); border-color: #ff994a;
            }
            .desktop-link .fox-shelf {
                border: 2px solid #ff994a; border-radius: 20px; padding: 12px;
            }
        """)
        Gtk.StyleContext.add_provider_for_display(
            Gdk.Display.get_default(), style, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION
        )
        header = Gtk.HeaderBar()
        header.set_decoration_layout(":close")
        data_home = Path(os.environ.get("XDG_DATA_HOME", Path.home() / ".local/share"))
        sprites = {}
        for active, name in ((False, "FoxRest.png"), (True, "FoxAlert.png")):
            try:
                sprites[active] = GdkPixbuf.Pixbuf.new_from_file_at_scale(
                    str(data_home / "desktop-link" / name), 44, 44, True
                )
            except GLib.Error:
                pass
        face = Gtk.Image.new_from_icon_name("io.github.niraven.handofffox")
        face.set_pixel_size(44)
        face.add_css_class("fox-face")
        emblem = Gtk.Overlay()
        emblem.set_child(face)
        emblem.add_css_class("fox-emblem")
        emblem.set_tooltip_text("Drop files or folders to send to your Mac")
        spark = Gtk.Overlay(halign=Gtk.Align.END, valign=Gtk.Align.START,
                            width_request=10, height_request=10, can_target=False, visible=False)
        spark.set_child(Gtk.Box(width_request=2, height_request=10, halign=Gtk.Align.CENTER))
        crossbar = Gtk.Box(width_request=10, height_request=2, valign=Gtk.Align.CENTER)
        spark.get_child().add_css_class("fox-spark")
        crossbar.add_css_class("fox-spark")
        spark.add_overlay(crossbar)
        emblem.add_overlay(spark)
        fox = {"hover": False, "drag": False, "landing": 0}

        def animations_enabled():
            return Gtk.Settings.get_default().get_property("gtk-enable-animations")

        def update_fox():
            active = fox["drag"] or (fox["hover"] and animations_enabled())
            if sprite := sprites.get(active, sprites.get(False)):
                face.set_from_pixbuf(sprite)
            if active and animations_enabled():
                face.add_css_class("perked")
            else:
                face.remove_css_class("perked")

        def hover(active):
            fox["hover"] = active
            update_fox()

        def land():
            fox["landing"] = 0
            face.remove_css_class("hop")
            spark.set_visible(False)
            return False

        def celebrate():
            if not animations_enabled() or not window.get_mapped():
                return
            if fox["landing"]:
                GLib.source_remove(fox["landing"])
            face.add_css_class("hop")
            spark.set_visible(True)
            fox["landing"] = GLib.timeout_add(135, land)

        motion = Gtk.EventControllerMotion()
        motion.connect("enter", lambda *_: hover(True))
        motion.connect("leave", lambda *_: hover(False))
        emblem.add_controller(motion)
        update_fox()
        header.pack_start(emblem)
        title = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2, valign=Gtk.Align.CENTER)
        destination = Gtk.Label(label="Mac", xalign=0)
        destination.add_css_class("fox-heading")
        title.append(destination)
        status = Gtk.Label(label="Checking link", xalign=0)
        status.add_css_class("fox-status")
        title.append(status)
        header.pack_start(title)
        header.set_title_widget(Gtk.Box())
        action = Gtk.Button(icon_name="media-playback-pause-symbolic", tooltip_text="Pause input", sensitive=False)
        header.pack_end(action)
        reconnect = Gtk.Button(icon_name="view-refresh-symbolic", tooltip_text="Reconnect input", sensitive=False)
        header.pack_end(reconnect)
        window.set_titlebar(header)

        card = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10, width_request=300)
        for edge in ("top", "bottom", "start", "end"):
            getattr(card, f"set_margin_{edge}")(14)

        send_actions = Gtk.Box(spacing=7, homogeneous=True)
        for label, folder in (("Send file…", False), ("Send folder…", True)):
            button = Gtk.Button(label=label)
            button.add_css_class("fox-primary")
            button.connect("clicked", lambda _, folder=folder: choose_file(window, folder=folder))
            send_actions.append(button)
        card.append(send_actions)
        drop_hint = Gtk.Label(label="Or drop files and folders here")
        drop_hint.add_css_class("fox-status")
        card.append(drop_hint)
        transfer = {"tickets": [], "queueing": False, "checking": False, "retry": None,
                    "attempts": 0, "failed": False}
        palette = None

        def receipt_row():
            row = Gtk.Box(spacing=6, visible=False)
            row.add_css_class("fox-receipt")
            row.message = Gtk.Label(xalign=0, wrap=True, wrap_mode=Pango.WrapMode.WORD_CHAR,
                                    max_width_chars=18, hexpand=True)
            row.retry = Gtk.Button(visible=False, valign=Gtk.Align.CENTER)
            row.retry.connect("clicked", lambda button: retry_or_check(button))
            row.append(row.message)
            row.append(row.retry)
            return row

        transfer_row = receipt_row()
        card.append(transfer_row)

        def show_drop_feedback(message, retry_paths=None, check_ticket=False):
            if isinstance(retry_paths, (str, Path)):
                retry_paths = [retry_paths]
            transfer["retry"] = retry_paths
            rows = [transfer_row]
            if palette:
                rows.append(palette.receipt)
            for row in rows:
                row.message.set_label(message)
                row.retry.set_label("Retry" if retry_paths else "Check again")
                row.retry.set_visible(bool(retry_paths or check_ticket))
                if retry_paths or check_ticket:
                    row.message.add_css_class("fox-transfer-error")
                else:
                    row.message.remove_css_class("fox-transfer-error")
                row.set_visible(True)
            return False

        def report_queue(tickets, message, retry_paths, failed):
            transfer.update(
                tickets=append_tickets(transfer["tickets"], tickets),
                queueing=False, attempts=0, failed=failed,
            )
            set_send_enabled(True)
            return show_drop_feedback(message, retry_paths)

        def queued_message(count):
            return "Queued for Mac" if count == 1 else f"Queued {count} items for Mac"

        def set_send_enabled(enabled):
            send_actions.set_sensitive(enabled)
            shelf_row.set_sensitive(enabled)
            if palette:
                palette.send_row.set_sensitive(enabled)
                palette.folder.set_sensitive(enabled)

        def queue_files(paths):
            if transfer["queueing"]:
                return False
            # Leave ticket ids that are still awaiting delivery. A retry passes only the failed paths.
            transfer["queueing"] = True
            set_send_enabled(False)
            show_drop_feedback("Preparing…" if len(paths) == 1 else f"Preparing {len(paths)} items…")

            def send():
                tickets, sent, retryable, unretryable, reason = [], 0, [], 0, None
                try:
                    for raw_path in paths:
                        label = Path(raw_path).name or str(raw_path)
                        staging = None
                        try:
                            send_path, staging = prepare_drop_item(raw_path)
                        except (ValueError, OSError) as error:
                            unretryable += 1
                            reason = f"{label}: {error}" if str(error) else f"Could not prepare {label}."
                            continue
                        try:
                            ticket = peer_call(
                                "--queue", "file", str(send_path), timeout=queue_timeout_for(send_path),
                            )["handoffs"][0]["id"]
                            tickets.append(ticket)
                            sent += 1
                        except (json.JSONDecodeError, KeyError, IndexError):
                            unretryable += 1
                            reason = f"{label}: Could not confirm that the file was queued."
                        except subprocess.TimeoutExpired:
                            # The receiver may already have published a ticket before
                            # the reply was lost. Requeueing would create a duplicate.
                            unretryable += 1
                            reason = f"{label}: Check the Mac inbox before sending again."
                        except (ValueError, OSError, subprocess.SubprocessError) as error:
                            retryable.append(raw_path)
                            reason = f"{label}: {error}" if str(error) else f"Could not queue {label}."
                        finally:
                            if staging is not None:
                                shutil.rmtree(staging, ignore_errors=True)
                except Exception as error:
                    reason = str(error) or "Could not queue that item."
                if not sent:
                    message = reason or "Could not queue that item."
                elif retryable or unretryable:
                    message = f"Queued {sent} of {len(paths)}. {reason or 'Retry the rest.'}"
                else:
                    message = queued_message(sent)
                GLib.idle_add(report_queue, tickets, message, retryable or None, sent < len(paths))

            executor.submit(send)
            return True

        def drop_ended():
            fox["drag"] = False
            drop_hint.set_label("Or drop files and folders here")
            update_fox()

        def drop_entered(*_):
            if transfer["queueing"]:
                return Gdk.DragAction(0)
            fox["drag"] = True
            drop_hint.set_label("Release to send to Mac")
            update_fox()
            return Gdk.DragAction.COPY

        def drop_file(_target, files, _x, _y):
            drop_ended()
            paths = [path for file in files.get_files() if (path := file.get_path())]
            if not paths:
                return False
            accepted = queue_files(paths)
            if accepted and shelf is not None:
                GLib.idle_add(close_shelf)
            return accepted

        def apply_confirmation(ticket, result):
            transfer["checking"] = False
            if ticket not in transfer["tickets"]:
                return False
            if result == "delivered":
                transfer["tickets"].remove(ticket)
                transfer["attempts"] = 0
                if not transfer["tickets"] and not transfer["failed"] and not transfer["queueing"]:
                    show_drop_feedback("Delivered to Mac")
                    celebrate()
            elif result == "unknown" or result is None:
                transfer["attempts"] += 1
                if transfer["attempts"] >= 5 and not transfer["failed"] and not transfer["queueing"]:
                    show_drop_feedback("Delivery unconfirmed", check_ticket=True)
            else:
                transfer["attempts"] = 0
            return False

        def check_delivery(*_, force=False):
            visible = window.get_mapped() or (palette and palette.get_mapped())
            if not transfer["tickets"] or transfer["checking"] or transfer["queueing"]:
                return
            if not force and (not visible or transfer["attempts"] >= 5):
                return
            ticket = transfer["tickets"][0]
            transfer["checking"] = True

            def check():
                try:
                    result = peer_call(payload={"version": 1, "action": "mac-file-status", "project": ticket})
                except (ValueError, OSError, subprocess.SubprocessError):
                    result = {}
                GLib.idle_add(apply_confirmation, ticket, result.get("transferStatus"))

            executor.submit(check)

        def retry_or_check(_):
            if transfer["retry"]:
                queue_files(list(transfer["retry"]))
            elif transfer["tickets"]:
                transfer["attempts"] = 0
                show_drop_feedback("Checking delivery…")
                check_delivery(force=True)

        def accept_files(widget):
            target = Gtk.DropTarget.new(Gdk.FileList.__gtype__, Gdk.DragAction.COPY)
            target.connect("enter", drop_entered)
            target.connect("leave", lambda *_: drop_ended())
            target.connect("drop", drop_file)
            widget.add_controller(target)

        accept_files(window)

        def settle_fox(*_):
            fox["hover"] = False
            drop_ended()
            if fox["landing"]:
                GLib.source_remove(fox["landing"])
            land()

        window.connect("unmap", settle_fox)
        Gtk.Settings.get_default().connect("notify::gtk-enable-animations", settle_fox)

        # Wayland routes drops through the pointer input region. Never keep a
        # transparent hit target at the crossing. Map a small, visible shelf
        # only on request, without focus, struts, pointer grabs or global hooks.
        shelf = None
        shelf_timer = 0
        shelf_available = layer is not None and layer.is_supported()
        shelf_row = Gtk.Box(spacing=7, visible=shelf_available)
        shelf_button = Gtk.Button(label="Show edge shelf", hexpand=True,
                                  tooltip_text="Open a drop target for 30 seconds")
        side_button = Gtk.DropDown.new_from_strings(["Left edge", "Right edge"])
        side_button.set_selected(1)
        side_button.set_tooltip_text("Choose the Linux edge facing your Mac")
        shelf_row.append(shelf_button)
        shelf_row.append(side_button)
        card.append(shelf_row)

        def close_shelf(*_):
            nonlocal shelf, shelf_timer
            if shelf_timer:
                GLib.source_remove(shelf_timer)
                shelf_timer = 0
            if shelf is not None:
                shelf.destroy()
                shelf = None
            shelf_button.set_label("Show edge shelf")
            side_button.set_sensitive(True)
            drop_ended()
            return False

        def open_shelf(side):
            nonlocal shelf, shelf_timer
            if not shelf_available or transfer["queueing"]:
                window.present()
                return
            monitor = edge_monitor(Gdk.Display.get_default().get_monitors(), side)
            if monitor is None:
                window.present()
                return
            close_shelf()
            side_button.set_selected(0 if side == "left" else 1)
            side_button.set_sensitive(False)
            shelf_button.set_label("Hide edge shelf")
            shelf = Gtk.Window(decorated=False, resizable=False, title="Send to Mac")
            shelf.add_css_class("desktop-link")
            layer.init_for_window(shelf)
            layer.set_namespace(shelf, "fox-ferry-drop")
            layer.set_layer(shelf, layer.Layer.OVERLAY)
            layer.set_monitor(shelf, monitor)
            layer.set_keyboard_mode(shelf, layer.KeyboardMode.NONE)
            edge = layer.Edge.LEFT if side == "left" else layer.Edge.RIGHT
            layer.set_anchor(shelf, edge, True)
            layer.set_margin(shelf, edge, 16)
            body = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
            body.add_css_class("fox-shelf")
            image = Gtk.Image.new_from_icon_name("folder-send-symbolic")
            image.set_pixel_size(44)
            if sprites.get(False):
                image.set_from_pixbuf(sprites[False])
            target = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
            target.append(image)
            target.append(Gtk.Label(label="Drop to Mac"))
            body.append(target)
            dismiss = Gtk.Button(label="Cancel")
            dismiss.connect("clicked", close_shelf)
            body.append(dismiss)
            shelf.set_child(body)
            accept_files(target)
            shelf.set_visible(True)
            shelf_timer = GLib.timeout_add_seconds(30, close_shelf)

        shelf_button.connect("clicked", lambda _: close_shelf() if shelf else
                             open_shelf("left" if side_button.get_selected() == 0 else "right"))
        for side in ("left", "right"):
            show_edge = Gio.SimpleAction.new("shelf-" + side, None)
            show_edge.connect("activate", lambda *_, side=side: open_shelf(side))
            application.add_action(show_edge)

        handoff_button = Gtk.Button(label="More actions…", tooltip_text="Send a link, screenshot or desktop")
        handoff_button.connect("clicked", lambda _: present_handoff())
        card.append(handoff_button)
        details = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        details.add_css_class("fox-details")
        card.append(details)
        typing_row = Gtk.Box(spacing=8, visible=False)
        typing_row.set_tooltip_text("Tap shared letters once per press. Holding A–Z will no longer repeat. "
                                    "Changing this reconnects active sharing.")
        typing_text = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=1, hexpand=True)
        typing_text.append(Gtk.Label(label="Protected typing", xalign=0))
        typing_hint = Gtk.Label(label="Held letters won’t repeat", xalign=0)
        typing_hint.add_css_class("fox-status")
        typing_text.append(typing_hint)
        typing_row.append(typing_text)
        typing_switch = Gtk.Switch(valign=Gtk.Align.CENTER, sensitive=False)
        typing_switch.update_property([Gtk.AccessibleProperty.LABEL], ["Protected typing"])
        typing_row.append(typing_switch)
        details.append(typing_row)
        typing_error = Gtk.Label(xalign=0, visible=False, wrap=True, max_width_chars=30)
        details.append(typing_error)
        typing_busy = False

        def sync_typing(requested=None):
            nonlocal typing_busy
            if typing_busy:
                return
            typing_busy = True
            typing_switch.set_sensitive(False)

            def finish(enabled):
                nonlocal typing_busy
                if enabled is not None:
                    typing_switch.set_active(enabled)
                typing_row.set_visible(enabled is not None)
                typing_switch.set_sensitive(enabled is not None)
                failed = requested is not None and enabled != requested
                typing_error.set_label("Couldn’t confirm typing mode. Reopen the card to check." if failed else "")
                typing_error.set_visible(failed)
                typing_busy = False
                if requested is not None:
                    update()
                return False

            def task():
                GLib.idle_add(finish, protected_typing(requested))

            executor.submit(task)

        typing_switch.connect("notify::active", lambda switch, _: sync_typing(switch.get_active()))
        window.connect("map", lambda *_: sync_typing())
        agents = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
        values = []
        for name, target in zip(("Hermes", "Herdr", "Workspace"), SHORTCUTS):
            row = Gtk.Box(spacing=6)
            row.append(Gtk.Label(label=name, xalign=0, hexpand=True))
            value = Gtk.Label(label="…", xalign=1)
            row.append(value)
            row.append(Gtk.Image.new_from_icon_name("go-next-symbolic"))
            button = Gtk.Button(child=row, has_frame=False, tooltip_text=f"Open {name} on this desktop")
            button.connect("clicked", lambda _, target=target: launch(target))
            (details if target == "workspace" else agents).append(button)
            values.append(value)
        tools = Gtk.Expander(label="Agent tools", child=agents)
        details.append(tools)
        notice = Gtk.Label(xalign=0, visible=False, wrap=True, max_width_chars=30)
        notice.add_css_class("warning")
        details.append(notice)
        hint = Gtk.Box(spacing=8)
        hint.append(Gtk.Label(label="Return to Mac", xalign=0, hexpand=True))
        key = Gtk.Label(label="Ctrl+Option+Esc")
        key.add_css_class("fox-key")
        hint.append(key)
        details.append(hint)
        window.set_child(card)

        def choose_file(parent, folder=False, images_only=False):
            action = Gtk.FileChooserAction.SELECT_FOLDER if folder else Gtk.FileChooserAction.OPEN
            picker = Gtk.FileChooserNative.new("Send folder to Mac" if folder else "Send file to Mac",
                                               parent, action, "Send", "Cancel")
            parent.file_picker = picker
            picker.set_select_multiple(True)
            if images_only:
                image_filter = Gtk.FileFilter()
                image_filter.set_name("Images")
                image_filter.add_mime_type("image/*")
                picker.add_filter(image_filter)

            def selected(dialog, answer):
                if answer == Gtk.ResponseType.ACCEPT:
                    paths = [path for item in dialog.get_files() if (path := item.get_path())]
                    if paths:
                        queue_files(paths)
                dialog.destroy()
                parent.file_picker = None

            picker.connect("response", selected)
            picker.show()

        def present_handoff():
            nonlocal palette
            if palette is not None:
                # Reusing a hidden window leaves it on Hyprland's special:minimized
                # workspace, so present() cannot bring it back to the active one.
                # Recreate it on the workspace the user is looking at.
                previous = palette
                palette = None
                previous.destroy()
            palette = Gtk.ApplicationWindow(application=application, title="Send to Mac · Fox Ferry",
                                            default_width=350, hide_on_close=True)
            palette.set_resizable(False)
            palette.add_css_class("desktop-link")
            palette_header = Gtk.HeaderBar()
            palette_header.set_decoration_layout(":close")
            palette_title = Gtk.Label(label="Send to Mac")
            palette_title.add_css_class("fox-heading")
            palette_header.set_title_widget(palette_title)
            palette.set_titlebar(palette_header)
            panel = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=9)
            for side in ("top", "bottom", "start", "end"):
                getattr(panel, f"set_margin_{side}")(14)
            palette.set_child(panel)
            feedback = Gtk.Label(xalign=0, wrap=True)

            def run_action(fn, success, result=None):
                def work():
                    try:
                        answer = fn()
                        if result:
                            GLib.idle_add(result, answer)
                        elif success:
                            GLib.idle_add(feedback.set_label, success)
                    except (ValueError, KeyError, OSError, subprocess.SubprocessError) as error:
                        GLib.idle_add(feedback.set_label, str(error))
                executor.submit(work)

            desktop_on_mac = Gtk.Button(label="Show this desktop on Mac")
            desktop_on_mac.add_css_class("fox-primary")
            desktop_on_mac.connect("clicked", lambda _: run_action(
                lambda: peer_call("--queue", "desktop"), "Desktop queued for your Mac."
            ))
            panel.append(desktop_on_mac)

            send_row = Gtk.Box(spacing=6)
            send = Gtk.Button(label="Send file…", hexpand=True)
            send.connect("clicked", lambda _: choose_file(palette))
            send_row.append(send)
            screenshot = Gtk.Button(label="Send screenshot…", hexpand=True)
            screenshot.connect("clicked", lambda _: choose_file(palette, images_only=True))
            send_row.append(screenshot)
            panel.append(send_row)
            folder = Gtk.Button(label="Send folder…")
            folder.connect("clicked", lambda _: choose_file(palette, folder=True))
            panel.append(folder)
            palette.send_row = send_row
            palette.folder = folder
            set_send_enabled(not transfer["queueing"])
            palette.receipt = receipt_row()
            panel.append(palette.receipt)
            if transfer_row.get_visible():
                show_drop_feedback(transfer_row.message.get_label(), transfer["retry"],
                                   transfer_row.retry.get_visible())
            link_row = Gtk.Box(spacing=5)
            link = Gtk.Entry(placeholder_text="https://…", hexpand=True)
            link_row.append(link)
            send_link = Gtk.Button(label="Open link on Mac")

            link_pending = False

            def update_link_button(*_):
                send_link.set_sensitive(bool(link.get_text().strip()) and not link_pending)

            def finish_link(address, error):
                nonlocal link_pending
                link_pending = False
                if error is None and link.get_text().strip() == address:
                    link.set_text("")
                feedback.set_label(error or "Link queued for your Mac.")
                update_link_button()
                return False

            def forward_link(_button):
                nonlocal link_pending
                if not send_link.get_sensitive():
                    return
                link_pending = True
                update_link_button()
                address = link.get_text().strip()

                def queue_link():
                    try:
                        peer_call("--queue", "link", address)
                    except (ValueError, KeyError, OSError, subprocess.SubprocessError) as error:
                        GLib.idle_add(finish_link, address, str(error))
                    else:
                        GLib.idle_add(finish_link, address, None)

                executor.submit(queue_link)

            link.update_property([Gtk.AccessibleProperty.LABEL], ["Link to open on Mac"])
            link.connect("changed", update_link_button)
            update_link_button()

            send_link.connect("clicked", forward_link)
            link.connect("activate", forward_link)
            link_row.append(send_link)
            panel.append(link_row)

            last = Gtk.Button(label="Open last Linux project", sensitive=False)
            panel.append(last)
            recent = {}

            def open_saved(project):
                answer = peer_call(payload={"version": 1, "action": "open", "project": project["id"]})
                remember_project(project["id"])
                return answer

            def show_recent(project):
                recent.update(project)
                last.set_label(f'Open {recent["name"]} on Linux')
                last.set_sensitive(True)
                feedback.set_label("Opened on Linux.")
                return False

            def open_recent(_):
                project = dict(recent)
                run_action(lambda: open_saved(project), None, lambda _reply: show_recent(project))

            last.connect("clicked", open_recent)
            project_actions = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=5)
            panel.append(Gtk.Expander(label="Saved projects", child=project_actions))
            projects_on_mac = Gtk.Button(label="Show projects on Mac")
            projects_on_mac.connect("clicked", lambda _: run_action(
                lambda: peer_call("--queue", "projects"), "Projects queued for your Mac."
            ))
            project_actions.append(projects_on_mac)
            saved = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
            project_actions.append(saved)
            panel.append(feedback)

            def show_projects(info):
                try:
                    recent_id = recent_project_file().read_text().strip()
                except OSError:
                    recent_id = None
                for project in info.get("projects", []):
                    jump = Gtk.Button(label=project["name"])
                    jump.connect("clicked", lambda _button, selected=project: run_action(
                        lambda: open_saved(selected), None, lambda _reply: show_recent(selected)
                    ))
                    saved.append(jump)
                    if project["id"] == recent_id:
                        recent.update(project)
                        last.set_label(f'Open {project["name"]} on Linux')
                        last.set_sensitive(True)

            run_action(lambda: peer_call(payload={"version": 1, "action": "pair"}), None, show_projects)
            palette.present()

        handoff = Gio.SimpleAction.new("handoff", None)
        handoff.connect("activate", lambda *_: present_handoff())
        application.add_action(handoff)

        def launch(target):
            try:
                open_shortcut(target)
            except (OSError, subprocess.SubprocessError):
                notice.set_label(f"Could not open {target}.")
                notice.set_visible(True)

        def toggle():
            if window.get_visible():
                window.hide()
            else:
                window.present()

        def key_pressed(_controller, key, _keycode, _modifiers):
            if key != Gdk.KEY_Escape:
                return False
            window.hide()
            return True

        keys = Gtk.EventControllerKey()
        keys.connect("key-pressed", key_pressed)
        window.add_controller(keys)

        art = GdkPixbuf.Pixbuf.new_from_file(str(data_home / "desktop-link/TrayFox.png"))
        source = art.get_pixels()
        size = art.get_width()

        def pixmap(lift=0):
            pixels = bytearray(size * size * 4)
            for y in range(lift, size):
                for x in range(size):
                    offset = y * art.get_rowstride() + x * 4
                    r, g, b, a = source[offset:offset + 4]
                    dest = ((y - lift) * size + x) * 4
                    pixels[dest:dest + 4] = bytes((a, r, g, b))
            if state["attention"]:
                for x, y in ((19, 2), (20, 1), (20, 2), (20, 3), (21, 2)):
                    offset = (y * size + x) * 4
                    pixels[offset:offset + 4] = bytes((255, 255, 224, 127))
            return [(size, size, bytes(pixels))]

        item = "org.kde.StatusNotifierItem"
        path = "/StatusNotifierItem"
        watcher = "org.kde.StatusNotifierWatcher"
        bus = application.get_dbus_connection()
        icon = pixmap()

        def tray_property(_connection, _sender, _path, _interface, prop):
            properties = {
                "Category": ("s", "ApplicationStatus"), "Id": ("s", "desktop-link"),
                "Title": ("s", "Fox Ferry"), "Status": ("s", "Active"),
                "IconName": ("s", ""), "IconPixmap": ("a(iiay)", icon), "ItemIsMenu": ("b", False),
                "ToolTip": ("(sa(iiay)ss)", ("", [], "Fox Ferry",
                            " · ".join(filter(None, (state["title"], state["attention"]))))),
            }
            return GLib.Variant(*properties[prop])

        def tray_action(_connection, _sender, _path, _interface, _method, _args, invocation):
            toggle()
            invocation.return_value(None)

        def notify_tray(signal):
            if bus:
                bus.emit_signal(None, path, item, signal, None)

        def redraw(lift=0):
            nonlocal icon
            icon = pixmap(lift)
            notify_tray("NewIcon")
            return False

        if bus:
            interface = Gio.DBusNodeInfo.new_for_xml(TRAY_ITEM).interfaces[0]
            bus.register_object(path, interface, tray_action, tray_property, None)

            def register(connection, _name, _owner):
                connection.call(watcher, "/StatusNotifierWatcher", watcher, "RegisterStatusNotifierItem",
                                GLib.Variant("(s)", (path,)), None, Gio.DBusCallFlags.NONE, 3000,
                                None, None, None)

            Gio.bus_watch_name_on_connection(bus, watcher, Gio.BusNameWatcherFlags.NONE, register, None)

        def show_status(value, error, change):
            previous = state["status"]
            state.update(status=value or previous, busy=False)
            if value:
                connected = value["connected"]
                title = "Connected" if connected else "Waiting for Mac" if value["active"] else "Input paused"
                if title != state["title"]:
                    state["title"] = title
                    status.set_label(title)
                    notify_tray("NewToolTip")
                if connected:
                    status.add_css_class("connected")
                    status.remove_css_class("paused")
                elif not value["active"]:
                    status.remove_css_class("connected")
                    status.add_css_class("paused")
                else:
                    status.remove_css_class("connected")
                    status.remove_css_class("paused")
                if (just_connected(previous["connected"] if previous else None, connected)
                        and Gtk.Settings.get_default().get_property("gtk-enable-animations")):
                    redraw(2)
                    celebrate()
                    GLib.timeout_add(170, redraw)
                action.set_icon_name("media-playback-pause-symbolic" if value["active"] else "media-playback-start-symbolic")
                action.set_tooltip_text("Pause input" if value["active"] else "Resume input")
            elif not previous:
                status.set_label("Link unavailable")
            if error or change:
                notice.set_label(error or state["attention"])
                notice.set_visible(bool(error or state["attention"]))
            action.set_sensitive(state["status"] is not None)
            reconnect.set_sensitive(state["status"] is not None)
            return False

        def update(verb=None):
            if state["busy"]:
                return
            state["busy"] = True
            if verb:
                action.set_sensitive(False)

            def task():
                try:
                    error = control(verb) if verb else None
                    value = read_status()
                except (OSError, subprocess.SubprocessError):
                    value, error = None, "Could not read the input service."
                GLib.idle_add(show_status, value, error, verb is not None)

            executor.submit(task)

        def show_activity(info):
            state["loading"] = False
            if not info:
                for label in values:
                    label.set_label("Unavailable")
            else:
                agents, free = info["herdrAgents"], info["workspaceFreeGiB"]
                values[0].set_label("Running" if info["hermesActive"] else "Stopped")
                values[1].set_label(f"{agents} tracked" if agents is not None else "Unavailable")
                values[2].set_label(f"{free} GiB free" if free is not None else "Unavailable")
            attention = attention_summary(info)
            if attention != state["attention"]:
                state["attention"] = attention
                redraw()
                notify_tray("NewToolTip")
            notice.set_label(attention)
            notice.set_visible(bool(attention))
            return False

        def load_activity(*_, force=False):
            if state["loading"] or (not force and not window.get_mapped()):
                return True
            state["loading"] = True

            def task():
                try:
                    info = read_activity()
                except (OSError, ValueError, subprocess.SubprocessError):
                    info = None
                GLib.idle_add(show_activity, info)

            executor.submit(task)
            return True

        poll = {"last_hidden": 0.0}

        def tick():
            now = time.monotonic()
            check_delivery()
            if window.get_mapped():
                update()
            elif now - poll["last_hidden"] >= 30.0:
                poll["last_hidden"] = now
                update()
            return True

        action.connect("clicked", lambda _: state["status"] and update("stop" if state["status"]["active"] else "start"))
        reconnect.connect("clicked", lambda _: state["status"] and update("restart"))
        window.connect("map", lambda *_: (update(), load_activity(force=True), check_delivery()))
        app.connect("shutdown", lambda *_: executor.shutdown(wait=False))
        GLib.timeout_add_seconds(4, tick)
        GLib.timeout_add_seconds(120, load_activity)
        update()
        if shelf_side:
            open_shelf(shelf_side)
        elif show_handoff:
            present_handoff()
        elif not start_hidden:
            load_activity(force=True)
            window.present()

    app.connect("activate", activate)
    return app.run([])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--status", action="store_true", help="read the local link status as JSON")
    group.add_argument("--doctor", action="store_true", help="read the input service diagnostics as JSON")
    group.add_argument("--activity", action="store_true", help="read tool and agent health as JSON")
    group.add_argument("--tray", action="store_true", help="start with the card closed")
    group.add_argument("--open", choices=SHORTCUTS, help="open an installed desktop shortcut")
    group.add_argument("--shelf", choices=("left", "right"), help="show a temporary Mac drop shelf")
    group.add_argument("--handoff", action="store_true", help="open the handoff palette")
    group.add_argument("--reconnect-input", action="store_true", help="restart mouse and keyboard sharing")
    args = parser.parse_args()
    if args.reconnect_input:
        error = control("restart")
        if error:
            print(json.dumps({"ok": False, "error": error}))
            return 1
        print(json.dumps(read_status()))
        return 0
    if args.handoff or args.shelf:
        name = "handoff" if args.handoff else "shelf-" + args.shelf
        action = command("gdbus", "call", "--session", "--dest", "io.github.niraven.handofffox",
                         "--object-path", "/io/github/niraven/handofffox", "--method",
                         "org.gtk.Actions.Activate", name, "[]", "{}")
        if action.returncode == 0:
            return 0
        return open_panel(True, show_handoff=args.handoff, shelf_side=args.shelf)
    if args.activity:
        print(json.dumps(read_activity()))
        return 0
    if args.status:
        print(json.dumps(read_status()))
        return 0
    if args.doctor:
        print(json.dumps(read_doctor()))
        return 0
    if args.open:
        open_shortcut(args.open)
        return 0
    return open_panel(args.tray)


if __name__ == "__main__":
    raise SystemExit(main())
