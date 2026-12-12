#!/usr/bin/env python3
"""Fox Ferry's user-level SSH receiver. Accept one JSON request on stdin."""

import base64
from collections import deque
from contextlib import contextmanager
import fcntl
from hashlib import sha256
from html.parser import HTMLParser
import http.client
import ipaddress
import json
import os
from pathlib import Path
import re
import select
import shutil
import signal
import socket
import ssl
from stat import S_ISREG, S_IXUSR
import subprocess
import sys
import tempfile
import threading
import time
from typing import NamedTuple, Optional
from urllib.parse import urljoin, urlsplit
import uuid

VERSION = 1
DEFAULT_INPUT_UNIT = "citadel-waynergy.service"
CONFIG = Path(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config")) / "desktop-link/projects.json"
MAX_REQUEST = 420_000
MAX_OUTPUT = 48_000
MAX_PAGE = 512_000
MAX_ARTIFACT = 2 * 1024 * 1024
MAX_CLIPBOARD = 64 * 1024
MAX_CLIPBOARD_IMAGE = 16 * 1024 * 1024
MAX_CLIPBOARD_IMAGE_FRAME = 24 * 1024 * 1024
PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
MAX_FILE = 10 * 1024 * 1024 * 1024
OUTBOX = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state")) / "desktop-link/outbox"
JOBS = OUTBOX.parent / "jobs"
HEADLESS_TYPES = {"text": ("clipboard", "text/plain;charset=utf-8"),
                  "image/png": ("clipboard-image", "image/png")}
JOB_TIMEOUT = 900
QUEUE_TTL = 7 * 24 * 60 * 60
ORPHAN_TTL = 24 * 60 * 60
# How long a program that hands its work to the session may take before the
# receiver calls the action dispatched instead of waiting for a code.
LAUNCH_CONFIRM = 2.5
ACTIVE_JOB_STATES = {"queued", "running", "cancelling"}
MAX_PRESETS = 20
GLIFF_DOCS = "https://github.com/omacom/gliff"
OS_RELEASE = Path("/etc/os-release")


class RequestError(Exception):
    pass


class ConfigError(RequestError):
    pass


def projects():
    if not CONFIG.exists():
        return []
    try:
        document = json.loads(CONFIG.read_text())
    except ValueError as error:
        raise ConfigError(f"Fix the project list at {CONFIG}; it is not valid JSON.") from error
    entries = document.get("projects") if isinstance(document, dict) else None
    if not isinstance(entries, list):
        raise ConfigError(f"Add a projects list to {CONFIG}.")
    return [entry for entry in entries if valid_project(entry)]


def valid_project(entry):
    return (isinstance(entry, dict)
            and all(isinstance(entry.get(field), str) and entry[field] for field in ("id", "name", "path")))


def display(project):
    return {key: project[key] for key in ("id", "name")} | {
        "canBuild": bool(project.get("build")),
        "presets": [{"id": preset["id"], "name": preset["name"]} for preset in job_presets(project)],
    }


def save_project(name, path):
    if not isinstance(name, str) or not name.strip() or len(name) > 64:
        raise RequestError("Enter a project name of up to 64 characters.")
    if not isinstance(path, str) or not Path(path).expanduser().is_absolute():
        raise RequestError("Enter an absolute folder path on Linux.")
    directory = Path(path).expanduser().resolve(strict=True)
    if not directory.is_dir():
        raise RequestError("The saved path must be a directory.")
    CONFIG.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    with CONFIG.with_suffix(".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        entries = projects()
        if any(entry["path"] == str(directory) for entry in entries):
            raise RequestError("That folder is already saved.")
        if len(entries) >= 50:
            raise RequestError("This receiver can hold up to 50 projects.")
        entry = {"id": uuid.uuid4().hex, "name": name.strip(), "path": str(directory)}
        entries.append(entry)
        write_projects(entries)
    return {"projects": [display(item) for item in entries]}


def write_projects(entries):
    with tempfile.NamedTemporaryFile(mode="w", dir=CONFIG.parent, delete=False) as temp:
        try:
            json.dump({"projects": entries}, temp)
            temp.flush()
            os.fsync(temp.fileno())
            os.replace(temp.name, CONFIG)
        finally:
            Path(temp.name).unlink(missing_ok=True)


def preset_identifier(name):
    identifier = re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")[:40].strip("-")
    if not identifier:
        raise RequestError("Give the preset a name with at least one letter or digit.")
    return identifier


def preset_argv(directory, argv):
    if (not isinstance(argv, list) or not 1 <= len(argv) <= 8
            or not all(isinstance(argument, str) and len(argument) <= 200 for argument in argv)):
        raise RequestError("Give a preset 1 to 8 arguments of up to 200 characters each.")
    if any("\x00" in argument for argument in argv):
        raise RequestError("A preset argument cannot contain a NUL byte.")
    command = Path(argv[0])
    if not argv[0] or command.is_absolute() or ".." in command.parts:
        raise RequestError("Start the preset with a relative command path inside the project.")
    resolved = (directory / command).resolve()
    if directory not in resolved.parents:
        raise RequestError("The preset command must be an executable file inside the project.")
    try:
        status = resolved.stat()
    except OSError as error:
        raise RequestError("The preset command must be an executable file inside the project.") from error
    if not S_ISREG(status.st_mode) or not status.st_mode & S_IXUSR:
        raise RequestError("The preset command must be an executable file inside the project.")
    # A bare name would be looked up on PATH at run time, which can be a
    # different program from the file just checked.
    return [f"./{resolved.relative_to(directory).as_posix()}", *argv[1:]]


def preset_artifact(artifact):
    if artifact is None or artifact == "":
        return None
    path = Path(artifact) if isinstance(artifact, str) else None
    if path is None or "\x00" in artifact or path.is_absolute() or ".." in path.parts:
        raise RequestError("Make the preset artifact a relative path inside the project.")
    return artifact


def save_preset(payload):
    name = payload.get("name")
    if not isinstance(name, str) or not name.strip() or len(name.strip()) > 64:
        raise RequestError("Enter a preset name of up to 64 characters.")
    name = name.strip()
    identifier = preset_identifier(name)
    artifact = preset_artifact(payload.get("artifact"))
    CONFIG.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    with CONFIG.with_suffix(".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        entries = projects()
        project = next((entry for entry in entries if entry["id"] == payload.get("project")), None)
        if project is None:
            raise RequestError("This project is no longer saved on Linux.")
        try:
            directory = Path(project["path"]).expanduser().resolve(strict=True)
        except OSError as error:
            raise RequestError("The project folder is unavailable.") from error
        argv = preset_argv(directory, payload.get("argv"))
        configured = project.get("presets")
        configured = configured if isinstance(configured, list) else []
        for existing in job_presets(project):
            if existing["id"] == identifier or existing["name"] == name:
                raise RequestError(f"This project already has a preset named {existing['name']}.")
        if len(configured) >= MAX_PRESETS:
            raise RequestError(f"A project can hold up to {MAX_PRESETS} presets.")
        preset = {"id": identifier, "name": name, "argv": argv}
        if artifact is not None:
            preset["artifact"] = artifact
        project["presets"] = [*configured, preset]
        write_projects(entries)
    return {"projects": [display(item) for item in entries]}


def launch_graphical(arguments, directory=None):
    # OpenSSH sessions normally have no display variables. Use the Linux user's
    # graphical service manager or the current graphical session, if available.
    if shutil.which("systemd-run"):
        session = subprocess.run(["systemctl", "--user", "is-active", "graphical-session.target"],
                                 capture_output=True, timeout=4, check=False)
        if session.returncode == 0:
            found = subprocess.run(
                ["systemd-run", "--user", "--quiet", "--collect", "--property=Type=exec",
                 "--property=ExitType=cgroup",
                 *([f"--working-directory={directory}"] if directory else []), "--", *arguments],
                capture_output=True, timeout=4, check=False,
            )
            if found.returncode == 0:
                return
    env = graphical_environment()
    if env.get("WAYLAND_DISPLAY") or env.get("DISPLAY"):
        try:
            process = subprocess.Popen(arguments, cwd=directory, env=env, stdin=subprocess.DEVNULL,
                                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                       start_new_session=True)
        except OSError as error:
            raise RequestError("Linux could not start the program that opens this.") from error
        # A program that hands the work to the session and exits says whether
        # it managed it. One that keeps running is the viewer itself.
        try:
            code = process.wait(timeout=LAUNCH_CONFIRM)
        except subprocess.TimeoutExpired:
            return
        if code:
            raise RequestError("The program that opens this failed on Linux.")
        return
    raise RequestError("Open a graphical Linux session before using this action.")


def open_desktop(target):
    launch_graphical(["xdg-open", str(target)])


def open_terminal(directory):
    candidates = [
        ("xdg-terminal-exec", [f"--dir={directory}"]),
        ("foot", [f"--working-directory={directory}"]),
        ("alacritty", ["--working-directory", str(directory)]),
        ("ghostty", [f"--working-directory={directory}"]),
        ("kitty", ["--directory", str(directory)]),
        ("gnome-terminal", [f"--working-directory={directory}"]),
        ("konsole", ["--workdir", str(directory)]),
        ("xterm", []),
    ]
    for program, arguments in candidates:
        if executable := shutil.which(program):
            launch_graphical([executable, *arguments], directory)
            return
    raise RequestError("Install a graphical terminal on Linux before opening this project.")


def storage():
    volumes = [("home", "System & home", Path.home())]
    if os.path.ismount("/workspace") and os.access("/workspace", os.W_OK):
        volumes.append(("workspace", "Workspace", Path("/workspace")))
    summaries = []
    for key, name, path in volumes:
        usage = shutil.disk_usage(path)
        summaries.append({"id": key, "name": name, "path": str(path),
                          "free": usage.free, "total": usage.total})
    return summaries


def file_name(name):
    if (not isinstance(name, str) or not name or len(name.encode()) > 220
            or name.startswith(".") or "/" in name or "\\" in name
            or re.search(r"[\x00-\x1f\x7f]", name)):
        raise RequestError("Choose a regular file with a visible filename.")
    if name.lower().endswith((".pem", ".key", ".p12", ".kdbx")) or name.lower() in {"credentials", "cookies"}:
        raise RequestError("Choose a project file without credentials.")
    return name


def browser_url(url):
    if not isinstance(url, str) or not url or len(url) > 4096 or re.search(r"[\x00-\x20\x7f]", url):
        raise RequestError("Enter a complete HTTP or HTTPS link.")
    parts = urlsplit(url)
    if parts.scheme not in {"http", "https"} or not parts.hostname or parts.username or parts.password:
        raise RequestError("Enter an HTTP or HTTPS link without embedded credentials.")
    return url


def ticket_id(token):
    if not isinstance(token, str) or not re.fullmatch("[0-9a-f]{32}", token):
        raise RequestError("Invalid handoff ID.")
    return token


def sweep_outbox():
    now = time.time()
    for manifest in OUTBOX.glob("*.json"):
        if now - manifest.stat().st_mtime > QUEUE_TTL:
            manifest.unlink(missing_ok=True)
            (OUTBOX / f"{manifest.stem}.bin").unlink(missing_ok=True)
    for stray in (*OUTBOX.glob("*.part"), *OUTBOX.glob("*.bin")):
        # Nothing refers to a payload or a half-written manifest until its
        # manifest is renamed into place, so neither holds a queue slot.
        token = stray.name.partition(".")[0]
        if (now - stray.stat().st_mtime > ORPHAN_TTL
                and not (OUTBOX / f"{token}.json").is_file()):
            stray.unlink(missing_ok=True)


def mailbox():
    OUTBOX.mkdir(parents=True, exist_ok=True, mode=0o700)
    # Sweeping, listing and reading happen under the lock that publishing,
    # acknowledging and rejecting also take, so a manifest cannot disappear
    # between the listing and the read.
    with outbox_transaction():
        sweep_outbox()
        queued = sorted(OUTBOX.glob("*.json"), key=lambda path: path.stat().st_mtime_ns)
        handoffs = []
        for path in queued:
            try:
                handoffs.append(json.loads(path.read_text()))
            except (OSError, ValueError):
                continue
        return handoffs


@contextmanager
def outbox_transaction():
    OUTBOX.mkdir(parents=True, exist_ok=True, mode=0o700)
    with (OUTBOX.parent / "outbox.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def queue_for_mac(kind, value=None):
    token = uuid.uuid4().hex
    item = {"id": token, "kind": kind}
    partial = OUTBOX / f"{token}.part"
    OUTBOX.mkdir(parents=True, exist_ok=True, mode=0o700)
    if kind == "file":
        selected = Path(value)
        item["name"] = file_name(selected.name)
        try:
            fd = os.open(selected, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | os.O_NONBLOCK)
        except OSError as error:
            raise RequestError("Choose a regular file.") from error
        try:
            if not S_ISREG(os.fstat(fd).st_mode):
                raise RequestError("Choose a regular file.")
            with os.fdopen(fd, "rb") as source, partial.open("xb") as target:
                fd = None
                try:
                    item["size"], item["sha256"] = copy_file(source, target)
                except BaseException:
                    partial.unlink(missing_ok=True)
                    raise
        finally:
            if fd is not None:
                os.close(fd)
    elif kind == "link":
        item["url"] = browser_url(value)
    elif kind not in {"projects", "desktop"}:
        raise RequestError("Unknown handoff.")
    publish_handoff(item, partial)
    return item


def fsync_file(path):
    descriptor = os.open(path, os.O_RDONLY)
    try:
        os.fsync(descriptor)
    finally:
        os.close(descriptor)


def fsync_directory(directory):
    # Persist the renamed directory entry as well as the file content.
    descriptor = os.open(directory, os.O_RDONLY | getattr(os, "O_DIRECTORY", 0))
    try:
        os.fsync(descriptor)
    finally:
        os.close(descriptor)


def publish_handoff(item, partial):
    manifest = OUTBOX / f"{item['id']}.json"
    temporary = OUTBOX / f"{item['id']}.json.part"
    try:
        with outbox_transaction():
            # The lock is already held here, so sweep and count directly
            # rather than through mailbox(), which takes it again.
            sweep_outbox()
            if len(list(OUTBOX.glob("*.json"))) >= 12:
                raise RequestError("There are 12 transfers waiting for your Mac.")
            if partial.exists():
                payload = OUTBOX / f"{item['id']}.bin"
                os.replace(partial, payload)
                # The payload has to be durable before the manifest names it.
                fsync_file(payload)
            temporary.write_text(json.dumps(item))
            os.replace(temporary, manifest)
            # Persist the renamed manifest directory entry before the queue is visible.
            fsync_directory(OUTBOX)
    except (OSError, RequestError):
        partial.unlink(missing_ok=True)
        manifest.unlink(missing_ok=True)
        temporary.unlink(missing_ok=True)
        (OUTBOX / f"{item['id']}.bin").unlink(missing_ok=True)
        raise


def copy_file(source, target, expected=None):
    digest = sha256()
    total = 0
    while buffer := source.read(min(262_144, MAX_FILE + 1 - total)):
        total += len(buffer)
        if total > MAX_FILE or (expected is not None and total > expected):
            raise RequestError("Files can be up to 10 GiB.")
        digest.update(buffer)
        if target is not None:
            target.write(buffer)
    if expected is not None and total != expected:
        raise RequestError("The transfer stopped before all bytes arrived.")
    return total, digest.hexdigest()


def upload_file(durable=False):
    header = json.loads(sys.stdin.buffer.readline(8192))
    name = file_name(header["name"])
    token = ticket_id(header["id"])
    size = header["size"]
    volume = header["volume"]
    if type(size) is not int or not 0 <= size <= MAX_FILE:
        raise RequestError("Files can be up to 10 GiB.")
    expected = header.get("sha256")
    if durable and (not isinstance(expected, str) or not re.fullmatch("[0-9a-f]{64}", expected)):
        raise RequestError("The file checksum is missing or invalid.")
    if volume == "home":
        folder = Path.home() / "Downloads/Handoff Fox"
    elif volume == "workspace" and any(item["id"] == "workspace" for item in storage()):
        folder = Path("/workspace/Handoff Fox/Inbox")
    else:
        raise RequestError("The selected Linux volume is unavailable.")
    folder.mkdir(parents=True, exist_ok=True, mode=0o700)
    if shutil.disk_usage(folder).free < size:
        raise RequestError("The selected Linux volume is full.")
    destination = folder / name
    if destination.exists():
        path = Path(name)
        destination = folder / f"{path.stem[:140]}-{token[:8]}{path.suffix}"
    with tempfile.NamedTemporaryFile(dir=folder) as temp:
        _, digest = copy_file(sys.stdin.buffer, temp, size)
        temp.flush()
        if durable:
            if digest != expected:
                raise RequestError("The file checksum did not match.")
            os.fsync(temp.fileno())
            return commit_upload(folder, Path(temp.name), token, name, volume, size, digest)
        os.link(temp.name, destination)
    # Durable directory entry before the success reply. The sender can then drop its copy.
    fsync_directory(folder)
    return {"path": str(destination), "sha256": digest}


def transfer_receipts():
    receipts = OUTBOX.with_name("receipts")
    receipts.mkdir(parents=True, exist_ok=True, mode=0o700)
    return receipts


def save_transfer_receipt(path, value):
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as temp:
        temporary = Path(temp.name)
        try:
            json.dump(value, temp)
            temp.flush()
            os.fsync(temp.fileno())
            os.replace(temporary, path)
        finally:
            temporary.unlink(missing_ok=True)


def remember_acknowledgment(receipts, token, outcome):
    """Keep one terminal outcome per ticket so a lost reply replays the same one."""
    save_transfer_receipt(receipts / f"ack-{token}.json", {"outcome": outcome})
    stale = sorted(receipts.glob("ack-*.json"),
                   key=lambda path: path.stat().st_mtime_ns, reverse=True)
    for old in stale[100:]:
        old.unlink(missing_ok=True)
    return {"acknowledged": outcome}


def acknowledge_handoff(token):
    receipts = transfer_receipts()
    queued = OUTBOX / f"{token}.json"
    receipt = receipts / f"mac-file-{token}.json"
    acknowledged = receipts / f"ack-{token}.json"
    with outbox_transaction(), (receipts / "mac-files.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        kind = None
        if queued.exists():
            try:
                kind = json.loads(queued.read_text()).get("kind")
            except (OSError, ValueError):
                kind = None
            queued.unlink(missing_ok=True)
            (OUTBOX / f"{token}.bin").unlink(missing_ok=True)
            if kind == "file":
                save_transfer_receipt(receipt, {"delivered": True})
                confirmed = sorted(receipts.glob("mac-file-*.json"),
                                   key=lambda path: path.stat().st_mtime_ns, reverse=True)
                for old in confirmed[100:]:
                    old.unlink(missing_ok=True)
                return remember_acknowledgment(receipts, token, "confirmed")
            if kind == "link":
                return remember_acknowledgment(receipts, token, "dispatched")
            if kind in {"desktop", "projects"}:
                return remember_acknowledgment(receipts, token, "dispatched")
            queued = None
        # A retry after a lost reply resolves to the record the first attempt
        # wrote; a ticket that was rejected stays rejected.
        if (receipts / f"mac-reject-{token}.json").exists():
            return {"acknowledged": "rejected"}
        if acknowledged.exists():
            try:
                return {"acknowledged": json.loads(acknowledged.read_text())["outcome"]}
            except (OSError, ValueError, KeyError):
                pass
        if receipt.exists():
            return {"acknowledged": "confirmed"}
        if (receipts / f"link-{token}.json").exists():
            return {"acknowledged": "dispatched"}
        raise RequestError("This handoff ticket is no longer known on Linux.")


def reject_handoff(token):
    receipts = transfer_receipts()
    queued = OUTBOX / f"{token}.json"
    rejection = receipts / f"mac-reject-{token}.json"
    with outbox_transaction(), (receipts / "mac-files.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not (queued.exists() or rejection.exists() or (receipts / f"mac-file-{token}.json").exists()):
            raise RequestError("This handoff ticket is unknown.")
        save_transfer_receipt(rejection, {"rejected": True})
        queued.unlink(missing_ok=True)
        (OUTBOX / f"{token}.bin").unlink(missing_ok=True)
        rejected = sorted(receipts.glob("mac-reject-*.json"),
                          key=lambda path: path.stat().st_mtime_ns, reverse=True)
        for old in rejected[100:]:
            old.unlink(missing_ok=True)
    return {}


def mac_file_status(token):
    if (OUTBOX / f"{token}.json").is_file():
        return "queued"
    receipt = OUTBOX.with_name("receipts") / f"mac-file-{token}.json"
    return "delivered" if receipt.is_file() else "unknown"


def commit_upload(folder, staged, token, name, volume, size, digest):
    receipts = transfer_receipts()
    receipt = receipts / f"file-{token}.json"
    manifest = {"name": name, "volume": volume, "size": size, "sha256": digest}
    path = Path(name)
    collision = folder / f"{path.stem}-{token}{path.suffix}"

    # Record the destination before publishing the file. A retry can verify
    # the same file after a lost receipt or an interrupted SSH command.
    with (receipts / "files.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        state = json.loads(receipt.read_text()) if receipt.exists() else None
        if state is not None:
            if state.get("manifest") != manifest:
                raise RequestError("This transfer ticket belongs to a different file.")
            destination = Path(state["path"])
            if destination not in {folder / name, collision}:
                raise RequestError("The destination for this transfer has changed.")
            if state.get("delivered"):
                return delivered_reply(state, digest)
        else:
            destination = folder / name
            if os.path.lexists(destination):
                destination = collision
            state = {"manifest": manifest, "path": str(destination), "delivered": False}
            save_transfer_receipt(receipt, state)

        if not publish_upload(staged, destination, size, digest):
            if destination == collision:
                raise RequestError("A different file occupies the transfer destination.")
            destination = collision
            state["path"] = str(destination)
            save_transfer_receipt(receipt, state)
            if not publish_upload(staged, destination, size, digest):
                raise RequestError("A different file occupies the transfer destination.")
        # Durable directory entry before the receipt says delivered. The ack
        # can then delete the only other copy.
        fsync_directory(destination.parent)
        state["delivered"] = True
        save_transfer_receipt(receipt, state)
        return {"path": str(destination), "sha256": digest}


def publish_upload(staged, destination, size, digest):
    try:
        os.link(staged, destination)
        return True
    except FileExistsError:
        # Never follow a symlink or read a special file when recovering
        # an interrupted commit at a planned destination.
        descriptor = os.open(destination, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(descriptor, "rb") as existing:
        status = os.fstat(existing.fileno())
        if not S_ISREG(status.st_mode):
            raise RequestError("The transfer destination is occupied.")
        if status.st_size != size:
            return False
        _, actual = copy_file(existing, None, size)
    return actual == digest


def deliver_link(value, ticket):
    token = ticket_id(ticket)
    url = browser_url(value)
    digest = sha256(url.encode()).hexdigest()
    receipts = transfer_receipts()
    receipt = receipts / f"link-{token}.json"
    with (receipts / "links.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if receipt.exists():
            state = json.loads(receipt.read_text())
            if state.get("sha256") != digest:
                raise RequestError("This transfer ticket belongs to a different link.")
            if state.get("delivered"):
                return {}
            raise RequestError("The earlier link attempt may have opened. Send the link again to open a new copy.")
        state = {"sha256": digest, "delivered": False}
        save_transfer_receipt(receipt, state)
        try:
            open_desktop(url)
        except RequestError:
            receipt.unlink(missing_ok=True)
            raise
        state["delivered"] = True
        save_transfer_receipt(receipt, state)
        return {}


def reveal_upload(ticket):
    token = ticket_id(ticket)
    path = transfer_receipts() / f"file-{token}.json"
    if not path.is_file():
        raise RequestError("The saved transfer receipt is unavailable on Linux.")
    state = json.loads(path.read_text())
    if not state.get("delivered"):
        raise RequestError("This file has not finished transferring.")
    folder = Path(state["path"]).parent
    if not folder.is_dir():
        raise RequestError("The transfer destination is unavailable on Linux.")
    open_desktop(folder)
    return {}


def recorded_digest(path):
    digest = sha256()
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(descriptor, "rb") as handle:
        while chunk := handle.read(262_144):
            digest.update(chunk)
    return digest.hexdigest()


def delivered_reply(state, digest):
    destination = Path(state["path"])
    verified = False
    try:
        status = os.lstat(destination)
        verified = (S_ISREG(status.st_mode)
                    and status.st_size == state["manifest"]["size"]
                    and recorded_digest(destination) == digest)
    except (OSError, ValueError):
        verified = False
    return {"path": str(destination), "sha256": digest, "verified": verified}


def upload_status(ticket, digest):
    token = ticket_id(ticket)
    path = transfer_receipts() / f"file-{token}.json"
    if not path.is_file():
        return {}
    state = json.loads(path.read_text())
    if state["manifest"]["sha256"] != digest:
        raise RequestError("This transfer ticket belongs to a different file.")
    if not state.get("delivered"):
        return {}
    return delivered_reply(state, digest)


def stage_landed_file_clipboard(path):
    """Best effort: offer a landed file as a file URI on the Wayland clipboard.

    A paste target such as a chat box can then receive the file directly. Every
    failure, including running without a display, must leave the transfer alone.
    """
    try:
        env = graphical_environment()
        if not env.get("WAYLAND_DISPLAY") or not shutil.which("wl-copy", path=env.get("PATH")):
            return
        uri_list = (Path(path).resolve().as_uri() + "\r\n").encode("utf-8")
        subprocess.run(["wl-copy", "--type", "text/uri-list"], input=uri_list, env=env,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                       timeout=2, check=False)
    except (OSError, subprocess.SubprocessError):
        pass


def graphical_environment(*, hyprland=False):
    env = os.environ.copy()
    missing = not (env.get("WAYLAND_DISPLAY") or env.get("DISPLAY"))
    if (missing or (hyprland and not env.get("HYPRLAND_INSTANCE_SIGNATURE"))) and shutil.which("systemctl"):
        env.setdefault("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}")
        session = subprocess.run(["systemctl", "--user", "show-environment"], env=env,
                                 capture_output=True, text=True, timeout=4, check=False)
        for line in session.stdout.splitlines():
            name, _, value = line.partition("=")
            if missing and name in {"WAYLAND_DISPLAY", "DISPLAY", "XAUTHORITY", "XDG_RUNTIME_DIR"}:
                env[name] = value
            if hyprland and name == "HYPRLAND_INSTANCE_SIGNATURE" and not env.get(name):
                env[name] = value
    return env


class ClipboardTools(NamedTuple):
    mode: str
    copy: Optional[list]
    paste: Optional[list]
    formats: Optional[list]
    env: dict


HEADLESS_RECORD = "record.bin"
MAX_HEADLESS_META = 1024


def headless_clipboard_dir():
    """Where a Linux machine without a display keeps its shared clipboard."""
    base = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state"))
    return base / "desktop-link/headless-clipboard"


@contextmanager
def open_headless_clipboard_dir(create=False):
    directory = headless_clipboard_dir()
    if create:
        if directory.is_symlink():
            raise RequestError("Headless clipboard directory cannot be a symlink.")
        directory.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        try:
            os.mkdir(directory, 0o700)
        except FileExistsError:
            pass
    flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
    dir_fd = os.open(directory, flags)
    try:
        st = os.fstat(dir_fd)
        if not os.path.isdir(directory) or st.st_uid != os.getuid():
            raise RequestError("Headless clipboard directory must be owned by the current user.")
        if create:
            os.fchmod(dir_fd, 0o700)
        yield dir_fd, directory
    finally:
        os.close(dir_fd)


def headless_clipboard_signature():
    # The stream only needs to know whether the store changed, not what it
    # holds, so each poll costs one no-follow stat instead of a payload read.
    try:
        with open_headless_clipboard_dir(create=False) as (dir_fd, _):
            status = os.stat(HEADLESS_RECORD, dir_fd=dir_fd, follow_symlinks=False)
    except (OSError, RequestError):
        return None
    if not S_ISREG(status.st_mode):
        return None
    return (status.st_mtime_ns, status.st_size, status.st_ino)


def _read_headless_record_fd(dir_fd):
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(HEADLESS_RECORD, flags, dir_fd=dir_fd)
    except OSError:
        return None
    try:
        status = os.fstat(fd)
        if (not S_ISREG(status.st_mode) or status.st_uid != os.getuid()
                or not 0 < status.st_size <= MAX_CLIPBOARD_IMAGE + MAX_HEADLESS_META):
            return None
        chunks = []
        remaining = MAX_CLIPBOARD_IMAGE + MAX_HEADLESS_META + 1
        while remaining > 0:
            chunk = os.read(fd, min(65_536, remaining))
            if not chunk:
                break
            chunks.append(chunk)
            remaining -= len(chunk)
        blob = b"".join(chunks)
    finally:
        os.close(fd)
    if len(blob) > MAX_CLIPBOARD_IMAGE + MAX_HEADLESS_META or b"\n" not in blob:
        return None
    header, raw = blob.split(b"\n", 1)
    if len(header) > MAX_HEADLESS_META or not 0 < len(raw) <= MAX_CLIPBOARD_IMAGE:
        return None
    try:
        meta = json.loads(header.decode("utf-8"))
    except (UnicodeDecodeError, ValueError):
        return None
    if (not isinstance(meta, dict) or not isinstance(meta.get("kind"), str)
            or meta.get("kind") not in {"clipboard", "clipboard-image"}
            or (meta["kind"], meta.get("mime")) not in HEADLESS_TYPES.values()
            or (meta["kind"] == "clipboard" and (len(raw) > MAX_CLIPBOARD or b"\x00" in raw))
            or (meta["kind"] == "clipboard-image" and not raw.startswith(PNG_SIGNATURE))
            or not isinstance(meta.get("seq"), int)
            or sha256(raw).hexdigest() != meta.get("sha256")):
        return None
    return meta | {"data": raw}


def write_headless_clipboard(raw, kind, mime):
    if not raw or len(raw) > MAX_CLIPBOARD_IMAGE:
        raise RequestError("Copy a clipboard item up to 16 MiB.")
    digest = sha256(raw).hexdigest()
    lock_flags = os.O_RDWR | os.O_CREAT | getattr(os, "O_NOFOLLOW", 0)
    with open_headless_clipboard_dir(create=True) as (dir_fd, _):
        lock_fd = os.open(".lock", lock_flags, 0o600, dir_fd=dir_fd)
        try:
            lock_st = os.fstat(lock_fd)
            if not S_ISREG(lock_st.st_mode) or lock_st.st_uid != os.getuid():
                raise RequestError("Headless clipboard lock file is invalid.")
            os.fchmod(lock_fd, 0o600)
            fcntl.flock(lock_fd, fcntl.LOCK_EX)
            previous = _read_headless_record_fd(dir_fd)
            seq = previous.get("seq") if previous else 0
            seq = seq + 1 if isinstance(seq, int) and seq >= 0 else 1
            meta = {"kind": kind, "mime": mime, "sha256": digest, "seq": seq}
            blob = json.dumps(meta, separators=(",", ":")).encode("utf-8") + b"\n" + raw
            temp_name = f".record.{os.getpid()}.{uuid.uuid4().hex}.tmp"
            temp_fd = os.open(temp_name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0),
                              0o600, dir_fd=dir_fd)
            try:
                os.fchmod(temp_fd, 0o600)
                view = memoryview(blob)
                written = 0
                while written < len(view):
                    written += os.write(temp_fd, view[written:])
                os.fsync(temp_fd)
                os.close(temp_fd)
                temp_fd = None
                os.replace(temp_name, HEADLESS_RECORD, src_dir_fd=dir_fd, dst_dir_fd=dir_fd)
                os.fsync(dir_fd)
            finally:
                if temp_fd is not None:
                    os.close(temp_fd)
                try:
                    os.unlink(temp_name, dir_fd=dir_fd)
                except FileNotFoundError:
                    pass
        finally:
            os.close(lock_fd)
    return meta


def read_headless_clipboard():
    try:
        with open_headless_clipboard_dir(create=False) as (dir_fd, _):
            return _read_headless_record_fd(dir_fd)
    except (OSError, RequestError):
        return None


def headless_clipboard_type(options):
    media = "text"
    if options:
        if len(options) != 2 or options[0] != "--type" or options[1] not in HEADLESS_TYPES:
            raise RequestError("Use --type text or --type image/png.")
        media = options[1]
    return HEADLESS_TYPES[media]


def mirror_text_to_tmux(raw):
    # Best effort: a headless session's only other clipboard may be tmux's.
    if not os.environ.get("TMUX") or not shutil.which("tmux"):
        return
    try:
        subprocess.run(["tmux", "load-buffer", "-"], input=raw, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, timeout=3, check=False)
    except (OSError, subprocess.SubprocessError):
        pass


def headless_copy(options):
    kind, mime = headless_clipboard_type(options)
    limit = MAX_CLIPBOARD if kind == "clipboard" else MAX_CLIPBOARD_IMAGE
    raw = sys.stdin.buffer.read(limit + 1)
    if not 0 < len(raw) <= limit or (kind == "clipboard-image" and not raw.startswith(PNG_SIGNATURE)):
        raise RequestError("Copy nonempty plain text up to 64 KiB." if kind == "clipboard"
                           else "Copy a PNG image up to 16 MiB.")
    if kind == "clipboard":
        try:
            raw.decode("utf-8")
        except UnicodeDecodeError as error:
            raise RequestError("Copy nonempty plain UTF-8 text up to 64 KiB.") from error
        if b"\x00" in raw:
            raise RequestError("Copy nonempty plain text up to 64 KiB.")
    write_headless_clipboard(raw, kind, mime)
    if kind == "clipboard":
        mirror_text_to_tmux(raw)


def headless_paste(options):
    kind, _ = headless_clipboard_type(options)
    item = read_headless_clipboard()
    if item is None:
        raise RequestError("The headless clipboard is empty. Copy something with --copy first.")
    if item["kind"] != kind:
        raise RequestError("The headless clipboard holds an image, not text."
                           if kind == "clipboard" else
                           "The headless clipboard holds text, not an image.")
    sys.stdout.buffer.write(item["data"])
    sys.stdout.buffer.flush()


def run_headless_clipboard(copy, options):
    try:
        if copy:
            headless_copy(options)
        else:
            headless_paste(options)
    except RequestError as error:
        print(error, file=sys.stderr)
        raise SystemExit(1) from error


def clipboard_tool(name, env):
    return shutil.which(name, path=env.get("PATH"))


def clipboard_tools():
    env = graphical_environment()
    if env.get("WAYLAND_DISPLAY") and clipboard_tool("wl-copy", env) and clipboard_tool("wl-paste", env):
        return ClipboardTools("wayland",
                              ["wl-copy", "--type", "text/plain;charset=utf-8"],
                              ["wl-paste", "--no-newline", "--type", "text"],
                              ["wl-paste", "--list-types"], env)
    if env.get("DISPLAY") and clipboard_tool("xclip", env):
        base = ["xclip", "-selection", "clipboard"]
        return ClipboardTools("x11", base + ["-in"], base + ["-out", "-target", "UTF8_STRING"],
                              base + ["-out", "-target", "TARGETS"], env)
    if not (env.get("WAYLAND_DISPLAY") or env.get("DISPLAY")):
        # A VPS or GPU pod has no selection owner at all. The receiver keeps
        # the shared clipboard itself so copy and paste still work there.
        return ClipboardTools("headless", None, None, None, env)
    raise RequestError("Start a Linux desktop session with wl-clipboard or xclip installed.")


def clipboard_text(value):
    if not isinstance(value, str) or not value or "\x00" in value or len(value.encode()) > MAX_CLIPBOARD:
        raise RequestError("Copy nonempty plain text up to 64 KiB.")
    return value.encode()


def put_clipboard(value, copy, env):
    completed = subprocess.run(copy, input=clipboard_text(value), env=env, stdout=subprocess.DEVNULL,
                               stderr=subprocess.DEVNULL, timeout=6, check=False)
    if completed.returncode:
        raise RequestError("Linux could not write its desktop clipboard.")


def clipboard_image_bytes(data_b64, expected_sha=None):
    if not isinstance(data_b64, str) or not data_b64 or len(data_b64) > MAX_CLIPBOARD_IMAGE_FRAME:
        raise RequestError("Copy a PNG image up to 16 MiB.")
    try:
        raw = base64.b64decode(data_b64, validate=True)
    except ValueError as error:
        raise RequestError("Clipboard image payload is not valid base64.") from error
    if not raw.startswith(PNG_SIGNATURE) or len(raw) > MAX_CLIPBOARD_IMAGE:
        raise RequestError("Copy a PNG image up to 16 MiB.")
    digest = sha256(raw).hexdigest()
    if expected_sha is not None and expected_sha != digest:
        raise RequestError("Clipboard image failed integrity verification.")
    return raw, digest


def clipboard_image_command(env):
    if env.get("WAYLAND_DISPLAY") and clipboard_tool("wl-paste", env):
        return ["wl-paste", "--no-newline", "--type", "image/png"]
    if env.get("DISPLAY") and clipboard_tool("xclip", env):
        return ["xclip", "-selection", "clipboard", "-out", "-target", "image/png"]
    return None


def read_clipboard_image(env):
    command = clipboard_image_command(env)
    if command is None:
        return None
    with subprocess.Popen(command, env=env, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL) as process:
        try:
            image = read_before_deadline(process.stdout.fileno(), MAX_CLIPBOARD_IMAGE, 6)
            if process.wait(timeout=2) or not image or len(image) > MAX_CLIPBOARD_IMAGE:
                return None
            return image
        finally:
            if process.poll() is None:
                process.kill()


def put_clipboard_image(raw, env):
    if env.get("WAYLAND_DISPLAY"):
        command = ["wl-copy", "--type", "image/png"]
    elif env.get("DISPLAY") and clipboard_tool("xclip", env):
        command = ["xclip", "-selection", "clipboard", "-t", "image/png", "-i"]
    else:
        write_headless_clipboard(raw, *HEADLESS_TYPES["image/png"])
        return
    completed = subprocess.run(command, input=raw, env=env, stdout=subprocess.DEVNULL,
                               stderr=subprocess.DEVNULL, timeout=8, check=False)
    if completed.returncode:
        raise RequestError("Linux could not write an image to its desktop clipboard.")


def protected_clipboard(names):
    names = names.lower()
    return any(hint in names for hint in (
        b"passwordmanagerhint", b"org.nspasteboard.concealedtype", b"org.nspasteboard.transienttype",
    ))


def clipboard(action, value=None):
    tools = clipboard_tools()
    if tools.mode == "headless":
        if action == "clipboard-put":
            write_headless_clipboard(clipboard_text(value), *HEADLESS_TYPES["text"])
            return {}
        item = read_headless_clipboard()
        if item is None:
            raise RequestError("Copy some text on Linux first.")
        if item["kind"] != "clipboard":
            raise RequestError("The headless clipboard holds an image, not text.")
        return {"text": item["data"].decode("utf-8")}
    copy, paste, formats, env = tools.copy, tools.paste, tools.formats, tools.env
    if action == "clipboard-put":
        put_clipboard(value, copy, env)
        return {}
    available = subprocess.run(formats, env=env, capture_output=True, timeout=5, check=False)
    if available.returncode:
        raise RequestError("Copy some text on Linux first.")
    if protected_clipboard(available.stdout):
        raise RequestError("Linux marked this clipboard item as sensitive.")
    with subprocess.Popen(paste, env=env, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as process:
        try:
            data = read_before_deadline(process.stdout.fileno(), MAX_CLIPBOARD, 6)
            if len(data) > MAX_CLIPBOARD:
                raise RequestError("Linux clipboard text exceeds 64 KiB.")
            if process.wait(timeout=2) or not data:
                raise RequestError("The Linux clipboard has no supported text.")
            return {"text": data.decode("utf-8")}
        finally:
            if process.poll() is None:
                process.kill()


def read_before_deadline(descriptor, limit, seconds):
    # A clipboard helper can hold its pipe open past the text it sent, so
    # poll the descriptor instead of blocking inside a read.
    deadline_at = time.monotonic() + seconds
    data = bytearray()
    while len(data) <= limit:
        remaining = deadline_at - time.monotonic()
        if remaining <= 0:
            raise RequestError("The Linux action took too long to respond.")
        if select.select([descriptor], [], [], remaining)[0]:
            chunk = os.read(descriptor, 65_536)
            if not chunk:
                break
            data.extend(chunk)
    return bytes(data)


def drain_before_deadline(descriptor, keep_limit, seconds):
    # Always consume the full selection pipe (discarding excess) so early exits
    # never abort a Wayland compositor data transfer mid-write.
    deadline_at = time.monotonic() + seconds
    data = bytearray()
    exceeded = False
    while True:
        remaining = deadline_at - time.monotonic()
        if remaining <= 0:
            return None  # A partial selection is never a copy.
        if select.select([descriptor], [], [], remaining)[0]:
            chunk = os.read(descriptor, 65_536)
            if not chunk:
                break
            if not exceeded:
                if len(data) + len(chunk) <= keep_limit:
                    data.extend(chunk)
                else:
                    exceeded = True
                    data.clear()
    return None if exceeded else bytes(data)


def send_clipboard_frame(kind, **fields):
    print(json.dumps({"kind": kind} | fields), flush=True)


def clipboard_event(marker):
    # wl-paste invokes this once per selection and waits for the helper to exit.
    baseline = not marker.exists()
    mime = os.environ.get("CLIPBOARD_TYPE")
    # Older watchers omit the MIME type, even for screenshots. Retain the
    # event itself: a second paste can already belong to another selection.
    limit = MAX_CLIPBOARD if mime and mime.startswith("text/") else MAX_CLIPBOARD_IMAGE
    raw = drain_before_deadline(sys.stdin.fileno(), 0 if baseline else limit, 4)
    if baseline:
        marker.touch()
        send_clipboard_frame("ready")
        return
    # Older wl-clipboard versions omit both event metadata variables.
    state = os.environ.get("CLIPBOARD_STATE")
    if state is not None and state != "data":
        return
    if not raw or mime == "text/uri-list":
        return
    if not mime and raw.startswith(b"file://") and b"\r\n" in raw:
        return
    formats = subprocess.run(["wl-paste", "--list-types"], capture_output=True, timeout=3, check=False)
    if formats.returncode or protected_clipboard(formats.stdout):
        return
    names = [name.strip() for name in formats.stdout.splitlines() if name.strip()]
    # A landed-file file list is only for local paste targets. Never echo it
    # back to the Mac as shared clipboard text.
    if b"text/uri-list" in names:
        return
    if mime == "image/png" or (not mime and raw.startswith(PNG_SIGNATURE)):
        if b"image/png" in names and raw.startswith(PNG_SIGNATURE):
            send_clipboard_frame("clipboard-image", mime="image/png",
                                 sha256=sha256(raw).hexdigest(),
                                 data=base64.b64encode(raw).decode("ascii"))
        return
    has_text = any(name.startswith(b"text/plain") or name == b"UTF8_STRING" for name in names)
    if has_text and (not mime or mime.startswith("text/plain") or mime in {"UTF8_STRING", "TEXT", "STRING"}):
        if b"\x00" not in raw and len(raw) <= MAX_CLIPBOARD:
            try:
                send_clipboard_frame("clipboard", text=raw.decode("utf-8"))
            except UnicodeDecodeError:
                pass


def _stop_watch(watch):
    if watch is None:
        return
    if watch.poll() is None:
        watch.terminate()
        try:
            watch.wait(timeout=2)
        except subprocess.TimeoutExpired:
            watch.kill()
            watch.wait()
    if watch.stdout:
        watch.stdout.close()


def clipboard_echo(echoes, digest):
    now = time.monotonic()
    # Watch events are ordered, but adjacent writes can coalesce. Once the
    # newer write is observed, earlier missing events cannot still be echoes.
    for index, (pending, deadline) in enumerate(echoes):
        if pending == digest and now <= deadline:
            for _ in range(index + 1):
                echoes.popleft()
            return True
    return False


def relay_headless_clipboard(item):
    if item["kind"] == "clipboard":
        try:
            text = item["data"].decode("utf-8")
        except UnicodeDecodeError:
            return
        if text and b"\x00" not in item["data"]:
            send_clipboard_frame("clipboard", text=text)
    else:
        send_clipboard_frame("clipboard-image", mime="image/png", sha256=item["sha256"],
                             data=base64.b64encode(item["data"]).decode("ascii"))


def headless_clipboard_stream():
    """Share the receiver's own clipboard on a machine with no display server."""
    incoming = sys.stdin.fileno()
    incoming_buf = bytearray()
    stored = read_headless_clipboard()
    last_seq = stored["seq"] if stored else 0
    # The first poll refreshes this after whatever was already stored, so a
    # local copy that lands while the stream starts is still relayed.
    last_signature = None
    next_poll = time.monotonic()
    expires = time.monotonic() + 28
    send_clipboard_frame("ready")
    while time.monotonic() < expires:
        now = time.monotonic()
        if now >= next_poll:
            next_poll = now + 0.25
            signature = headless_clipboard_signature()
            if signature != last_signature:
                item = read_headless_clipboard()
                if item is not None:
                    last_signature = signature
                    if item["seq"] > last_seq:
                        last_seq = item["seq"]
                        relay_headless_clipboard(item)
        remaining = expires - time.monotonic()
        if remaining <= 0:
            break
        if not select.select([incoming], [], [], min(0.25, remaining))[0]:
            continue
        chunk = os.read(incoming, 65_536)
        if not chunk:
            return
        # Any incoming bytes extend the idle deadline. A large image is one
        # line, so waiting for the newline would let the 28s timer expire mid-frame.
        expires = time.monotonic() + 28
        incoming_buf.extend(chunk)
        if b"\n" not in chunk and len(incoming_buf) <= MAX_CLIPBOARD_IMAGE_FRAME:
            continue
        while b"\n" in incoming_buf:
            at = incoming_buf.index(b"\n")
            if at > MAX_CLIPBOARD_IMAGE_FRAME:
                raise RequestError("Clipboard frame is too large.")
            frame = json.loads(incoming_buf[:at])
            del incoming_buf[:at + 1]
            expires = time.monotonic() + 28
            kind = frame.get("kind")
            if kind == "clipboard":
                item = write_headless_clipboard(clipboard_text(frame.get("text")),
                                                *HEADLESS_TYPES["text"])
            elif kind == "clipboard-image" and frame.get("mime") == "image/png":
                raw, _ = clipboard_image_bytes(frame.get("data"), frame.get("sha256"))
                item = write_headless_clipboard(raw, *HEADLESS_TYPES["image/png"])
            else:
                continue
            last_seq = item["seq"]
            # A local copy may already have replaced this write. Poll its
            # sequence before accepting the new file signature as observed.
            last_signature = None
        if len(incoming_buf) > MAX_CLIPBOARD_IMAGE_FRAME:
            raise RequestError("Clipboard frame is too large.")


def clipboard_stream():
    tools = clipboard_tools()
    if tools.mode == "headless":
        headless_clipboard_stream()
        return
    if tools.mode != "wayland":
        raise RequestError("Automatic text sharing requires a Wayland session.")
    copy, env = tools.copy, tools.env
    with tempfile.TemporaryDirectory(prefix="handoff-fox-clip-") as temp:
        marker = Path(temp) / "ready"

        def spawn_watch():
            marker.unlink(missing_ok=True)
            return subprocess.Popen(
                ["wl-paste", "--no-newline", "--watch", sys.executable,
                 os.path.realpath(__file__), "--clipboard-event", str(marker)],
                env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
            )

        incoming = sys.stdin.fileno()
        watch = spawn_watch()
        source = watch.stdout.fileno()
        watch_buf = bytearray()
        incoming_buf = bytearray()
        ready = False
        echoes = deque(maxlen=16)
        expires = time.monotonic() + 28
        restart_failures = 0
        respawn_at = None

        try:
            while time.monotonic() < expires:
                now = time.monotonic()
                if watch is None and respawn_at is not None and now >= respawn_at:
                    watch = spawn_watch()
                    source = watch.stdout.fileno()
                    watch_buf.clear()
                    respawn_at = None
                fds = [incoming] + ([source] if watch is not None else [])
                timeout = 0.25 if respawn_at is not None else 1.0
                available, _, _ = select.select(fds, [], [], timeout)
                for fd in available:
                    chunk = os.read(fd, 65_536)
                    if not chunk:
                        if fd == incoming:
                            return
                        # Watcher exited: respawn in place with bounded backoff and fresh baseline.
                        _stop_watch(watch)
                        watch = None
                        source = None
                        watch_buf.clear()
                        restart_failures = min(restart_failures + 1, 5)
                        respawn_at = time.monotonic() + min(0.25 * (2 ** (restart_failures - 1)), 4.0)
                        continue
                    if fd == incoming:
                        # Refresh before the newline. A 16 MiB image is one line and can exceed 28s.
                        expires = time.monotonic() + 28
                    buf = incoming_buf if fd == incoming else watch_buf
                    buf.extend(chunk)
                    # Scan only new data until the end of a large screenshot.
                    if b"\n" not in chunk and len(buf) <= MAX_CLIPBOARD_IMAGE_FRAME:
                        continue
                    while b"\n" in buf:
                        at = buf.index(b"\n")
                        if at > MAX_CLIPBOARD_IMAGE_FRAME:
                            raise RequestError("Clipboard frame is too large.")
                        frame = json.loads(buf[:at])
                        del buf[:at + 1]
                        kind = frame.get("kind")
                        if fd == incoming:
                            expires = time.monotonic() + 28
                            if kind == "clipboard" and ready:
                                value = frame.get("text")
                                data = clipboard_text(value)
                                put_clipboard(value, copy, env)
                                echoes.append((sha256(data).digest(), time.monotonic() + 3))
                            elif kind == "clipboard-image" and ready and frame.get("mime") == "image/png":
                                raw, digest_hex = clipboard_image_bytes(frame.get("data"), frame.get("sha256"))
                                put_clipboard_image(raw, env)
                                echoes.append((bytes.fromhex(digest_hex), time.monotonic() + 6))
                        elif kind == "ready":
                            echoes.clear()  # New watcher, new selection baseline.
                            restart_failures = 0
                            if not ready:
                                ready = True
                                send_clipboard_frame("ready")
                        elif kind == "clipboard" and ready:
                            value = frame.get("text")
                            digest = sha256(clipboard_text(value)).digest()
                            if not clipboard_echo(echoes, digest):
                                send_clipboard_frame("clipboard", text=value)
                        elif kind == "clipboard-image" and ready and frame.get("mime") == "image/png":
                            raw, digest_hex = clipboard_image_bytes(frame.get("data"), frame.get("sha256"))
                            if not clipboard_echo(echoes, bytes.fromhex(digest_hex)):
                                send_clipboard_frame("clipboard-image", mime="image/png",
                                                     sha256=digest_hex, data=frame.get("data"))
                    if len(buf) > MAX_CLIPBOARD_IMAGE_FRAME:
                        raise RequestError("Clipboard frame is too large.")
        finally:
            _stop_watch(watch)


def build_project(project, directory):
    args = project.get("build")
    if not args:
        raise RequestError("This project has no build preset on Linux.")
    if not isinstance(args, list) or not all(isinstance(argument, str) for argument in args):
        raise RequestError("The Linux build preset must be a list of executable arguments.")
    # The preset lives on Linux. Requests never supply command arguments.
    env = {key: value for key, value in os.environ.items()
           if key in {"HOME", "USER", "PATH", "LANG", "LC_ALL", "TMPDIR", "XDG_CACHE_HOME"}}
    start = time.monotonic()
    process = subprocess.Popen(args, cwd=directory, env=env, stdin=subprocess.DEVNULL,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True)
    tail = bytearray()
    length = 0

    def collect():
        nonlocal length
        with process.stdout as output:
            while chunk := output.read1(8192):
                length += len(chunk)
                tail.extend(chunk)
                del tail[:-MAX_OUTPUT]

    reader = threading.Thread(target=collect, daemon=True)
    reader.start()
    try:
        code = process.wait(timeout=90)
        reader.join(timeout=1)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        process.wait()
        reader.join(timeout=1)
        raise RequestError("Build exceeded the 90-second limit.")

    if reader.is_alive():
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        reader.join(timeout=1)
        raise RequestError("Build left a process running after exit.")

    receipt = {"title": project["name"], "output": tail.decode(errors="replace"), "exitCode": code,
               "truncated": length > MAX_OUTPUT, "elapsedMs": round((time.monotonic() - start) * 1000)}
    if code == 0 and project.get("artifact"):
        path = (directory / project["artifact"]).resolve()
        if directory not in path.parents or not path.is_file():
            receipt["artifactError"] = "The configured build file is missing or outside the project."
        else:
            with path.open("rb") as file:
                data = file.read(MAX_ARTIFACT + 1)
            if len(data) > MAX_ARTIFACT:
                receipt["artifactError"] = "The build file is above the 2 MiB transfer limit."
            else:
                receipt["artifact"] = {"name": path.name, "data": base64.b64encode(data).decode("ascii"),
                                       "sha256": sha256(data).hexdigest()}
    return receipt


def job_presets(project):
    configured = project.get("presets", [])
    presets = []
    if project.get("build"):
        presets.append({"id": "build", "name": "Build", "argv": project["build"],
                        "artifact": project.get("artifact")})
    if isinstance(configured, list):
        for position, preset in enumerate(configured, start=1):
            if isinstance(preset, dict) and ("id" not in preset or "argv" not in preset):
                raise ConfigError(f"Add an id and argv to preset {position} of "
                                  f"{project['name']} in {CONFIG}.")
        presets.extend(configured)
    known = set()
    for preset in presets:
        if not isinstance(preset, dict):
            continue
        key, name, argv = (preset.get(field) for field in ("id", "name", "argv"))
        if (not isinstance(key, str) or not re.fullmatch(r"[a-zA-Z0-9_-]{1,64}", key)
                or key in known or not isinstance(name, str) or not name.strip() or len(name) > 64
                or not isinstance(argv, list) or not argv or not argv[0]
                or not all(isinstance(arg, str) and "\x00" not in arg for arg in argv)):
            continue
        known.add(key)
        yield preset


def job_id(value):
    if not isinstance(value, str) or not re.fullmatch(r"[0-9a-f]{32}", value):
        raise RequestError("Invalid job ID.")
    return value


def atomic_private_file(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as temporary:
        try:
            temporary.write(data)
            temporary.flush()
            os.fsync(temporary.fileno())
            os.replace(temporary.name, path)
        finally:
            Path(temporary.name).unlink(missing_ok=True)


@contextmanager
def job_transaction():
    JOBS.mkdir(parents=True, exist_ok=True, mode=0o700)
    with (JOBS / ".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def write_job(directory, job, **changes):
    job.update(changes, updatedAt=time.time())
    atomic_private_file(directory / "job.json", json.dumps(job).encode())
    # Persist the renamed directory entry as well as the file content.
    descriptor = os.open(directory, os.O_RDONLY)
    try:
        os.fsync(descriptor)
    finally:
        os.close(descriptor)
    return job


def read_job(directory):
    try:
        job = json.loads((directory / "job.json").read_text())
    except FileNotFoundError as error:
        raise RequestError("This job was not found on Linux.") from error
    if "artifactError" not in job and "artifactNote" in job:
        job["artifactError"] = job.pop("artifactNote")
    return job


def process_started_at(pid):
    """The kernel's start time for a pid, which no later process can reuse."""
    try:
        with open(f"/proc/{pid}/stat", "rb") as handle:
            fields = handle.read(4096).rsplit(b")", 1)[1].split()
    except (OSError, IndexError):
        return None
    try:
        return fields[19].decode()
    except IndexError:
        return None


def process_state(pid):
    try:
        with open(f"/proc/{pid}/stat", "rb") as handle:
            fields = handle.read(4096).rsplit(b")", 1)[1].split()
        return fields[0].decode()
    except (OSError, IndexError):
        return None


def worker_group_alive(pid):
    """A killed group whose leader waits to be reaped is no longer running."""
    try:
        os.killpg(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    return process_state(pid) not in {None, "Z", "X"}


def stop_recorded_worker(directory):
    """Kill the job process group a dead monitor left behind.

    The record holds the process group and the start time the kernel gave it,
    so a pid recycled for another process is not signalled.
    """
    record = directory / "worker.pid"
    try:
        saved = json.loads(record.read_text())
    except (OSError, ValueError):
        record.unlink(missing_ok=True)
        return False
    pid = saved.get("pid") if isinstance(saved, dict) else None
    started = saved.get("started") if isinstance(saved, dict) else None
    if not isinstance(pid, int) or pid <= 1 or not isinstance(started, str):
        record.unlink(missing_ok=True)
        return False
    if process_started_at(pid) != started:
        record.unlink(missing_ok=True)
        return False
    try:
        os.killpg(pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        record.unlink(missing_ok=True)
        return False
    deadline_at = time.monotonic() + 5
    stopped = False
    while time.monotonic() < deadline_at:
        if not worker_group_alive(pid):
            stopped = True
            break
        time.sleep(0.05)
    record.unlink(missing_ok=True)
    return stopped


def recover_job(directory, job):
    if job["state"] not in ACTIVE_JOB_STATES:
        return job
    with (directory / "worker.lock").open("a") as owner:
        try:
            fcntl.flock(owner, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return job
        stopped = stop_recorded_worker(directory)
        reason = ("The Linux job monitor stopped, so the job was killed to release the project."
                  if stopped else "The Linux job worker stopped.")
        return write_job(directory, job, state="failed", error=reason)


def project_build_lock(project_id):
    return CONFIG.parent / f"build-{sha256(project_id.encode()).hexdigest()}.lock"


def start_job(payload):
    identifier = job_id(payload.get("job"))
    directory = JOBS / identifier
    project_id = payload.get("project")
    preset_id = payload.get("preset", "build")
    with job_transaction():
        if (directory / "job.json").is_file():
            job = read_job(directory)
            if (job["project"], job["preset"]) != (project_id, preset_id):
                raise RequestError("This job ID already refers to another project or preset.")
            return recover_job(directory, job)

        project = next((entry for entry in projects() if entry["id"] == project_id), None)
        if project is None:
            raise RequestError("This project is no longer saved on Linux.")
        preset = next((entry for entry in job_presets(project) if entry["id"] == preset_id), None)
        if preset is None:
            raise RequestError("This job preset is not configured on Linux.")
        cwd = Path(project["path"]).expanduser().resolve(strict=True)
        if not cwd.is_dir():
            raise RequestError("The project folder is unavailable.")
        spec = {"cwd": str(cwd), "argv": preset["argv"], "artifact": preset.get("artifact")}
        if spec["artifact"] is not None and not isinstance(spec["artifact"], str):
            raise RequestError("The Linux artifact must be a file path.")
        with project_build_lock(project_id).open("a") as project_lock:
            try:
                fcntl.flock(project_lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError as error:
                raise RequestError("This project already has a build or job running.") from error

            directory.mkdir(exist_ok=True, mode=0o700)
            created = {"id": identifier, "project": project_id, "preset": preset_id,
                       "title": f"{project['name']} · {preset['name']}", "createdAt": time.time()}
            with (directory / "worker.lock").open("a") as worker_lock:
                fcntl.flock(worker_lock, fcntl.LOCK_EX)
                result = write_job(directory, created, state="queued")
                descriptors = (worker_lock.fileno(), project_lock.fileno())
                try:
                    # Pass the approved snapshot without keeping the command in the
                    # job history or making its arguments visible in the worker argv.
                    with tempfile.TemporaryFile(dir=directory) as specification:
                        specification.write(json.dumps(spec).encode())
                        specification.seek(0)
                        subprocess.Popen(
                            [sys.executable, str(Path(__file__).resolve()), "--run-job", identifier,
                             *(str(fd) for fd in descriptors)],
                            stdin=specification, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                            start_new_session=True, pass_fds=descriptors,
                        )
                except (OSError, subprocess.SubprocessError):
                    result = write_job(directory, result, state="failed",
                                       error="The Linux job worker could not start.")
                return result


def stop_job_group(pid, signum):
    try:
        os.killpg(pid, signum)
    except ProcessLookupError:
        pass


def read_job_file(path, limit, parent=None):
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
    with os.fdopen(descriptor, "rb") as file:
        if not S_ISREG(os.fstat(file.fileno()).st_mode):
            raise OSError("Expected a regular job file.")
        return file.read(limit + 1)


def collect_job_output(process, directory, supervisor):
    tail = bytearray()
    length = 0
    saved_length = 0
    last_save = time.monotonic()
    started = last_save
    exited = None
    ended = False
    error = None
    try:
        while True:
            now = time.monotonic()
            state = read_job(directory)["state"]
            if state == "cancelling":
                stop_job_group(process.pid, signal.SIGTERM)
                time.sleep(0.3)
                break
            if now - started >= JOB_TIMEOUT:
                error = f"The job exceeded the {JOB_TIMEOUT}-second limit."
                break
            # Observe exit without reaping the process-group leader. Its ID stays
            # allocated until we've stopped leftover descendants.
            if os.waitid(os.P_PID, process.pid, os.WEXITED | os.WNOHANG | os.WNOWAIT):
                exited = now if exited is None else exited
                if ended:
                    break
                if now - exited > 1:
                    error = "The preset left a process running after exit."
                    break
            readable = select.select([supervisor] if ended else [supervisor, process.stdout],
                                     [], [], 0.12)[0]
            if supervisor in readable:
                error = "The Linux job supervisor stopped."
                break
            if process.stdout in readable:
                chunk = os.read(process.stdout.fileno(), 8192)
                if chunk:
                    length += len(chunk)
                    tail.extend(chunk)
                    del tail[:-MAX_OUTPUT]
                else:
                    ended = True
            if length != saved_length and now - last_save >= 0.4:
                atomic_private_file(directory / "output.log", tail)
                last_save, saved_length = now, length
    finally:
        try:
            stop_job_group(process.pid, signal.SIGKILL)
        except PermissionError:
            # Darwin reports EPERM for a group containing only its zombie
            # leader. When descendants remain it still delivers the signal.
            if sys.platform != "darwin" or not os.waitid(
                os.P_PID, process.pid, os.WEXITED | os.WNOHANG | os.WNOWAIT,
            ):
                raise
        finally:
            code = process.wait()
    atomic_private_file(directory / "output.log", tail)
    return code, length > MAX_OUTPUT, error


def artifact_fingerprint(root, name):
    """What the configured artifact looked like before the run started."""
    if not name:
        return None
    try:
        status = os.stat(root / Path(name))
    except OSError:
        return None
    return [status.st_mtime_ns, status.st_size, status.st_ino]


def save_job_artifact(directory, root, name):
    if not name:
        return {}
    try:
        path = Path(name)
        if path.is_absolute() or ".." in path.parts:
            raise RequestError("The configured job artifact must be relative to the project.")
        visible_name = file_name(path.name)
        # Open each component relative to its already-open parent. A linked
        # output folder must not turn a project artifact into a read elsewhere.
        directory_flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
        parent = os.open(root, directory_flags)
        try:
            for part in path.parts[:-1]:
                child = os.open(part, directory_flags, dir_fd=parent)
                os.close(parent)
                parent = child
            data = read_job_file(visible_name, MAX_ARTIFACT, parent)
        finally:
            os.close(parent)
        if len(data) > MAX_ARTIFACT:
            raise RequestError("The job artifact is above the 2 MiB transfer limit.")
        atomic_private_file(directory / "artifact.bin", data)
        return {"artifactName": visible_name, "artifactSha256": sha256(data).hexdigest()}
    except RequestError as error:
        return {"artifactError": str(error)}
    except (OSError, ValueError):
        return {"artifactError": "The configured job artifact could not be collected."}


def run_job(identifier, worker_fd, project_fd):
    # Only this supervisor owns the write end. The monitor survives a signal
    # to the supervisor's PID or process group and observes EOF immediately.
    read_end, write_end = os.pipe()
    with os.fdopen(read_end, "rb"), os.fdopen(write_end, "wb"):
        with subprocess.Popen(
            [sys.executable, str(Path(__file__).resolve()), "--watch-job", identifier,
             str(worker_fd), str(project_fd), str(read_end)],
            stdin=sys.stdin, start_new_session=True, pass_fds=(worker_fd, project_fd, read_end),
        ) as monitor:
            monitor.wait()
    directory = JOBS / identifier
    try:
        job = read_job(directory)
    except RequestError:
        return
    if job["state"] not in ACTIVE_JOB_STATES:
        return
    stopped = stop_recorded_worker(directory)
    write_job(directory, job, state="failed",
              error=("The Linux job monitor stopped, so the job was killed to release the project."
                     if stopped else "The Linux job monitor stopped."))


def watch_job(identifier, worker_fd, project_fd, supervisor_fd):
    directory = JOBS / job_id(identifier)
    # These are inherited open file descriptions from start_job. Keep both
    # locks held through the final job state write.
    with (os.fdopen(worker_fd, "rb") as owner, os.fdopen(project_fd, "rb") as project_lock,
          os.fdopen(supervisor_fd, "rb") as supervisor):
        if not os.path.samestat(os.fstat(owner.fileno()), (directory / "worker.lock").stat()):
            return
        fcntl.flock(owner, fcntl.LOCK_EX | fcntl.LOCK_NB)
        with job_transaction():
            job = read_job(directory)
            if job["state"] == "cancelling":
                write_job(directory, job, state="cancelled")
                return
            if job["state"] != "queued":
                return
            if select.select([supervisor], [], [], 0)[0]:
                write_job(directory, job, state="failed", error="The Linux job supervisor stopped.")
                return
            write_job(directory, job, state="running")

        started = time.monotonic()
        fields = {}
        try:
            spec = json.load(sys.stdin)
            artifact_before = artifact_fingerprint(Path(spec["cwd"]), spec.get("artifact"))
            env = {key: os.environ[key] for key in
                   ("HOME", "USER", "PATH", "LANG", "LC_ALL", "TMPDIR", "XDG_CACHE_HOME")
                   if key in os.environ}
            with subprocess.Popen(
                spec["argv"], cwd=spec["cwd"], env=env, stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, start_new_session=True,
                pass_fds=(project_lock.fileno(),),
            ) as process:
                atomic_private_file(directory / "worker.pid", json.dumps(
                    {"pid": process.pid, "started": process_started_at(process.pid)}).encode())
                try:
                    code, truncated, error = collect_job_output(process, directory, supervisor)
                finally:
                    (directory / "worker.pid").unlink(missing_ok=True)
            fields.update(exitCode=code, truncated=truncated)
            if error:
                fields["error"] = error
            elif code == 0 and read_job(directory)["state"] != "cancelling":
                collected = save_job_artifact(directory, Path(spec["cwd"]), spec.get("artifact"))
                if "artifactSha256" in collected:
                    after = artifact_fingerprint(Path(spec["cwd"]), spec.get("artifact"))
                    stale = artifact_before is not None and after == artifact_before
                    if stale:
                        # Withholding the bytes is the only way a save button
                        # cannot hand over the previous run's output.
                        (directory / "artifact.bin").unlink(missing_ok=True)
                        collected = {"artifactStale": True,
                                     "artifactError": "This run left the configured artifact untouched."}
                fields.update(collected)
        except (OSError, TypeError, ValueError, KeyError, subprocess.SubprocessError):
            fields["error"] = "The Linux job could not run. Check the configured executable and folder."

        with job_transaction():
            job = read_job(directory)
            if job["state"] == "cancelling":
                fields = {key: value for key, value in fields.items() if key in {"exitCode", "truncated"}}
                state = "cancelled"
            else:
                state = "succeeded" if fields.get("exitCode") == 0 and not fields.get("error") else "failed"
            write_job(directory, job, state=state, elapsedMs=round((time.monotonic() - started) * 1000),
                      **fields)


def job_request(action, payload):
    if action == "job-start":
        return {"job": start_job(payload)}
    with job_transaction():
        if action == "job-list":
            records = sorted(JOBS.glob("*/job.json"), key=lambda path: path.stat().st_mtime_ns, reverse=True)
            return {"jobs": [recover_job(path.parent, read_job(path.parent)) for path in records[:50]]}
        directory = JOBS / job_id(payload.get("job"))
        job = recover_job(directory, read_job(directory))
        if action == "job-cancel" and job["state"] in {"queued", "running"}:
            job = write_job(directory, job, state="cancelling")
    if action == "job-status":
        try:
            output = read_job_file(directory / "output.log", MAX_OUTPUT)
        except FileNotFoundError:
            output = b""
        return {"job": job, "output": output[:MAX_OUTPUT].decode(errors="replace"),
                "truncated": job.get("truncated", False) or len(output) > MAX_OUTPUT}
    if action == "job-artifact":
        if job["state"] != "succeeded" or not job.get("artifactName"):
            raise RequestError(job.get("artifactError") or "This job has no available artifact.")
        try:
            data = read_job_file(directory / "artifact.bin", MAX_ARTIFACT)
        except OSError as error:
            raise RequestError("This job artifact is no longer available.") from error
        digest = sha256(data).hexdigest()
        if len(data) > MAX_ARTIFACT or digest != job["artifactSha256"]:
            raise RequestError("The saved job artifact failed its checksum check.")
        return {"job": job, "artifact": {"name": job["artifactName"],
                                        "data": base64.b64encode(data).decode("ascii"), "sha256": digest}}
    return {"job": job}


def public_addresses(host):
    records = socket.getaddrinfo(host, 443, type=socket.SOCK_STREAM)
    for family, _, _, _, address in records:
        ip = ipaddress.ip_address(address[0])
        if (family not in (socket.AF_INET, socket.AF_INET6)
                or not ip.is_global or ip.is_multicast or ip.is_reserved):
            raise RequestError("Scrape is limited to public HTTPS destinations.")
    return list(dict.fromkeys(record[4][0] for record in records))


class PublicHTTPSConnection(http.client.HTTPSConnection):
    def connect(self):
        # Validate and connect to the same address, with TLS still checked for the hostname.
        last_error = OSError("The hostname has no public address.")
        for address in public_addresses(self.host):
            try:
                with_socket = socket.create_connection((address, 443), self.timeout)
                try:
                    self.sock = self._context.wrap_socket(with_socket, server_hostname=self.host)
                except BaseException:
                    with_socket.close()
                    raise
                return
            except OSError as error:
                last_error = error
        raise last_error


class PageText(HTMLParser):
    blocks = {"p", "div", "section", "article", "h1", "h2", "h3", "li", "br"}
    ignored = {"script", "style", "noscript", "template"}

    def __init__(self):
        super().__init__()
        self.parts = []
        self.skip = 0
        self.in_title = False
        self.title = ""

    def handle_starttag(self, tag, attrs):
        if tag in self.ignored:
            self.skip += 1
        if tag == "title":
            self.in_title = True
        if tag in self.blocks and not self.skip:
            self.parts.append("\n")

    def handle_endtag(self, tag):
        if tag in self.ignored:
            self.skip = max(0, self.skip - 1)
        if tag == "title":
            self.in_title = False
        if tag in self.blocks and not self.skip:
            self.parts.append("\n")

    def handle_data(self, data):
        if self.in_title:
            self.title += data
        elif not self.skip:
            self.parts.append(data)


def scrape(url):
    if not isinstance(url, str) or len(url) > 2048:
        raise RequestError("Enter a public HTTPS URL.")
    start = time.monotonic()
    deadline_at = start + 20
    for _ in range(5):
        remaining = deadline_at - time.monotonic()
        if remaining <= 0:
            raise RequestError("The Linux action took too long to respond.")
        if re.search(r"[\x00-\x20\x7f]", url):
            raise RequestError("The URL contains unescaped spaces or controls.")
        parsed = urlsplit(url)
        if parsed.scheme != "https" or not parsed.hostname or parsed.username or parsed.password:
            raise RequestError("Use a public HTTPS URL without credentials.")
        if parsed.port not in (None, 443):
            raise RequestError("Only the standard HTTPS port is supported.")
        host = parsed.hostname.encode("idna").decode()
        connection = PublicHTTPSConnection(host, timeout=min(5, remaining),
                                           context=ssl.create_default_context())
        try:
            target = parsed.path or "/"
            if parsed.query:
                target += "?" + parsed.query
            connection.request("GET", target, headers={"Accept": "text/html,text/plain",
                                                       "Accept-Encoding": "identity",
                                                       "User-Agent": "DesktopLink/1.0"})
            response = connection.getresponse()
            if response.status in (301, 302, 303, 307, 308) and response.getheader("Location"):
                url = urljoin(url, response.getheader("Location"))
                continue
            if response.status != 200:
                raise RequestError(f"The site returned HTTP {response.status}.")
            mime = response.headers.get_content_type()
            if mime not in {"text/html", "text/plain", "application/xhtml+xml"}:
                raise RequestError("The page must contain HTML or plain text.")
            if response.getheader("Content-Encoding", "identity").lower() != "identity":
                raise RequestError("The website returned an unsupported text encoding.")
            raw = response.read(MAX_PAGE + 1)
            if time.monotonic() > deadline_at:
                raise RequestError("The Linux action took too long to respond.")
            page = raw[:MAX_PAGE].decode(response.headers.get_content_charset() or "utf-8", errors="replace")
        finally:
            connection.close()
        if mime == "text/plain":
            title, output = host, page
        else:
            parser = PageText()
            parser.feed(page)
            title = " ".join(parser.title.split())[:120] or host
            lines = [" ".join(line.split()) for line in "".join(parser.parts).splitlines()]
            output = "\n".join(line for line in lines if line)
        return {"title": title, "output": output[:MAX_OUTPUT], "exitCode": 0,
                "truncated": len(raw) > MAX_PAGE or len(output) > MAX_OUTPUT,
                "elapsedMs": round((time.monotonic() - start) * 1000)}
    raise RequestError("The website redirected too many times.")


def os_release_id(path=OS_RELEASE):
    try:
        lines = path.read_text().splitlines()
    except OSError:
        return None
    values = dict(line.split("=", 1) for line in lines if "=" in line)
    return values.get("ID", "").strip().strip('"') or None


def setup_hint(release=OS_RELEASE):
    installed = bool(shutil.which("gliff-server"))
    command = None
    if shutil.which("omarchy") and os_release_id(release) == "omarchy":
        package_manager, command = "omarchy", "omarchy pkg add gliff"
    elif shutil.which("pacman"):
        package_manager = "pacman"
        for helper in ("yay", "paru"):
            if shutil.which(helper):
                command = f"{helper} -S gliff"
                break
    elif shutil.which("apt-get"):
        package_manager = "debian"
    elif shutil.which("dnf"):
        package_manager = "fedora"
    elif shutil.which("zypper"):
        package_manager = "suse"
    else:
        package_manager = "unknown"
    return {"packageManager": package_manager, "command": command,
            "docs": GLIFF_DOCS, "gliffInstalled": installed}


def desktop_status():
    if not shutil.which("gliff-server"):
        return "needsGliff"
    runtime = Path(os.environ.get("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}"))
    for endpoint in (runtime / "hypr").glob("*/.socket.sock"):
        with socket.socket(socket.AF_UNIX) as compositor:
            compositor.settimeout(0.2)
            try:
                compositor.connect(str(endpoint))
                return "ready"
            except OSError:
                continue
    return "needsHyprland"


def _layout_number(value):
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        raise RequestError("Hyprland monitor layout is unavailable.")
    return value


def logical_monitor_frame(monitor):
    """Logical pixels. hyprctl width and height are physical; x and y are already logical."""
    if not isinstance(monitor, dict):
        raise RequestError("Hyprland monitor layout is unavailable.")
    if monitor.get("disabled") or monitor.get("mirrorOf") not in (None, "", "none"):
        return None
    try:
        width = _layout_number(monitor["width"])
        height = _layout_number(monitor["height"])
        x = _layout_number(monitor["x"])
        y = _layout_number(monitor["y"])
    except KeyError as error:
        raise RequestError("Hyprland monitor layout is unavailable.") from error
    transform = monitor.get("transform", 0)
    if type(transform) is not int or transform not in range(8):
        raise RequestError("Hyprland monitor layout is unavailable.")
    if transform % 2:
        width, height = height, width
    scale = _layout_number(monitor.get("scale", 1))
    if scale <= 0:
        scale = 1
    try:
        w, h = round(width / scale), round(height / scale)
        if w <= 0 or h <= 0:
            raise RequestError("Hyprland monitor layout is unavailable.")
        return round(x), round(y), w, h
    except (OverflowError, ValueError) as error:
        raise RequestError("Hyprland monitor layout is unavailable.") from error


def vertical_span(ranges, origin, length):
    """One link per side. Use the longest continuous run, rounded inward."""
    if not ranges or length <= 0:
        raise RequestError("Hyprland monitor layout is unavailable.")
    runs = []
    for top, bottom in sorted(ranges):
        if runs and top <= runs[-1][1]:
            runs[-1] = (runs[-1][0], max(bottom, runs[-1][1]))
        else:
            runs.append((top, bottom))
    top, bottom = max(runs, key=lambda run: run[1] - run[0])
    start = ((top - origin) * 100 + length - 1) // length
    end = (bottom - origin) * 100 // length
    if end <= start:
        raise RequestError("Hyprland monitor layout is unavailable.")
    return start, end


def geometry_from_monitors(monitors):
    if not isinstance(monitors, list) or not monitors:
        raise RequestError("Hyprland monitor layout is unavailable.")
    frames = [frame for monitor in monitors if (frame := logical_monitor_frame(monitor)) is not None]
    if not frames:
        raise RequestError("Hyprland monitor layout is unavailable.")
    min_x = min(frame[0] for frame in frames)
    min_y = min(frame[1] for frame in frames)
    max_x = max(frame[0] + frame[2] for frame in frames)
    max_y = max(frame[1] + frame[3] for frame in frames)
    box_height = max_y - min_y
    left = [(frame[1], frame[1] + frame[3]) for frame in frames if frame[0] == min_x]
    right = [(frame[1], frame[1] + frame[3]) for frame in frames if frame[0] + frame[2] == max_x]
    left_start, left_end = vertical_span(left, min_y, box_height)
    right_start, right_end = vertical_span(right, min_y, box_height)
    return {
        "width": max_x - min_x,
        "height": box_height,
        "leftStart": left_start,
        "leftEnd": left_end,
        "rightStart": right_start,
        "rightEnd": right_end,
    }


UNIT_PATTERN = re.compile(r"[A-Za-z0-9_.@:{}.-]+\.service")


def valid_input_unit(name):
    """Reject globs, paths, and whitespace before a name reaches systemctl."""
    return bool(UNIT_PATTERN.fullmatch(name))


def user_command(arguments, timeout):
    """Treat a failed environment lookup or missing session tool as an empty answer."""
    try:
        env = graphical_environment()
        if not env.get("XDG_RUNTIME_DIR"):
            env["XDG_RUNTIME_DIR"] = f"/run/user/{os.getuid()}"
        return subprocess.run(
            arguments, capture_output=True, text=True, timeout=timeout,
            env=env, check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None


def input_unit():
    """Pick the machine's input unit, so a differently named package still works.

    The override wins, then the exact unit this project ships, then any other
    running user service with "waynergy" in its name. The fallback keeps the
    old constant for machines where systemd cannot answer.
    """
    override = os.environ.get("HANDOFF_FOX_INPUT_UNIT", "").strip()
    if override and valid_input_unit(override):
        return override
    listed = user_command(
        ("systemctl", "--user", "list-units", "--type=service", "--state=running",
         "--no-legend", "--plain"),
        timeout=4,
    )
    running = []
    if listed is not None and listed.returncode == 0:
        for line in listed.stdout.splitlines():
            fields = line.split()
            if fields:
                running.append(fields[0])
    if DEFAULT_INPUT_UNIT in running:
        return DEFAULT_INPUT_UNIT
    for unit in running:
        if "waynergy" in unit.lower():
            return unit
    return DEFAULT_INPUT_UNIT


def input_socket(pid):
    """Whether an established 24800 connection belongs to waynergy or the unit."""
    sockets = user_command(
        ("ss", "-Htnp", "state", "established", "dport = :24800"), timeout=3,
    )
    if sockets is None or sockets.returncode != 0:
        return False
    for line in sockets.stdout.splitlines():
        if "waynergy" in line:
            return True
        if pid is not None and f"pid={pid}," in line:
            return True
    return False


def waynergy_running():
    """Whether a waynergy process exists, by exact name first and then by command line."""
    exact = user_command(("pgrep", "-x", "waynergy"), timeout=3)
    if exact is not None and exact.returncode == 0 and exact.stdout.strip():
        return True
    fuzzy = user_command(("pgrep", "-af", "waynergy"), timeout=3)
    return fuzzy is not None and fuzzy.returncode == 0 and bool(fuzzy.stdout.strip())


def input_health():
    """Report the input service without secrets or file paths.

    When systemctl is missing or cannot answer this still returns ok:true with
    active false, so a caller can tell "not running" from a broken receiver.
    """
    unit = input_unit()
    shown = user_command(
        ("systemctl", "--user", "show", "-p", "ActiveState", "-p", "MainPID", "--", unit),
        timeout=4,
    )
    active, pid = False, None
    if shown is not None and shown.returncode == 0:
        fields = dict(line.split("=", 1) for line in shown.stdout.splitlines() if "=" in line)
        active = fields.get("ActiveState") == "active"
        value = fields.get("MainPID", "")
        if value.isdecimal() and int(value) > 0:
            pid = int(value)
    return {"unit": unit, "active": active, "mainPID": pid,
            "socket": input_socket(pid), "waynergy": waynergy_running()}


def managed_typing_option(path):
    """The dedicated option file opts a patched client in to remote changes."""
    try:
        info = path.lstat()
        if not S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_size > 16:
            return None
        # Waynergy gives INI values precedence over the individual option file.
        configs = [path.parent / "config.ini", *(path.parent / "config.ini.d").glob("*.ini")]
        for config in configs:
            if config.exists() and (not config.is_file() or config.stat().st_size > 262144 or
                                    re.search(rb"(?im)^\s*tap_letters\s*=", config.read_bytes())):
                return None
        data = path.read_bytes()
        return data if data.strip() in (b"true", b"false") else None
    except OSError:
        return None


def input_typing(payload):
    writing = "enabled" in payload
    if writing and type(payload["enabled"]) is not bool:
        raise RequestError("Choose whether to protect typing.")
    folder = CONFIG.parent.parent / "waynergy"
    if folder.is_dir() and not folder.is_symlink():
        # Lock the stable directory, as the option itself is replaced atomically.
        fd = os.open(folder, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX if writing else fcntl.LOCK_SH)
            path = folder / "tap_letters"
            original = managed_typing_option(path)
            if original is not None:
                enabled = original.strip() == b"true"
                if writing and enabled != payload["enabled"]:
                    unit = input_unit()
                    if not valid_input_unit(unit):
                        raise RequestError("Check the Linux input service name.")
                    enabled = payload["enabled"]
                    atomic_private_file(path, b"true\n" if enabled else b"false\n")
                    result = user_command(("systemctl", "--user", "try-restart", "--", unit), timeout=15)
                    if result is None or result.returncode:
                        atomic_private_file(path, original)
                        raise RequestError("Could not apply the typing setting. Check keyboard sharing.")
                return {"supported": True, "enabled": enabled}
        finally:
            os.close(fd)
    if writing:
        raise RequestError("Set up protected typing with the patched Waynergy client on Linux.")
    return {"supported": False, "enabled": False}


def reconnect_input():
    """Restart the Linux input client after a half-open TLS session."""
    if sys.platform != "linux":
        raise RequestError("Mouse and keyboard sharing is only available on Linux.")
    completed = user_command(
        ("systemctl", "--user", "restart", "--", input_unit()), timeout=15,
    )
    if completed is None or completed.returncode:
        raise RequestError("Could not reconnect mouse and keyboard sharing.")
    return {}


def input_geometry():
    env = graphical_environment(hyprland=True)
    hyprctl = shutil.which("hyprctl", path=env.get("PATH"))
    if not hyprctl:
        raise RequestError("Hyprland monitor layout is unavailable.")
    try:
        completed = subprocess.run(
            [hyprctl, "monitors", "-j"],
            capture_output=True, text=True, timeout=4, check=True, env=env,
        )
        monitors = json.loads(completed.stdout)
    except (OSError, subprocess.SubprocessError, json.JSONDecodeError, UnicodeError) as error:
        raise RequestError("Hyprland monitor layout is unavailable.") from error
    return geometry_from_monitors(monitors)


AGENT_COMMANDS = {
    "claude": "Claude", "codex": "Codex", "cursor-agent": "Cursor",
    "aider": "Aider", "goose": "Goose", "opencode": "OpenCode", "copilot": "Copilot",
}
MAX_AGENTS = 20


def agent_sessions():
    # Read-only: which panes are running a known coding agent. Names only, no
    # command lines and no file paths, because this answer crosses the wire.
    if not shutil.which("tmux"):
        return []
    listing = subprocess.run(
        ["tmux", "list-panes", "-a", "-F",
         "#{session_name}\t#{window_index}.#{pane_index}\t#{pane_current_command}\t#{pane_title}"],
        capture_output=True, text=True, timeout=3, check=False)
    if listing.returncode:
        return []
    found = []
    for line in listing.stdout.splitlines():
        fields = line.split("\t")
        if len(fields) != 4:
            continue
        session, pane, command, title = fields
        haystack = f"{command} {title}".lower()
        agent = next((name for key, name in AGENT_COMMANDS.items() if key in haystack), None)
        if agent is None:
            continue
        found.append({"agent": agent, "session": session, "pane": pane})
        if len(found) >= MAX_AGENTS:
            break
    return found


def request(payload):
    if payload.get("version") != VERSION:
        raise RequestError("Update the Mac and Linux components to the same protocol version.")
    action = payload.get("action")
    if action == "pair":
        clipboard_mode = None
        try:
            clipboard_mode = clipboard_tools().mode
        except (OSError, RequestError, subprocess.SubprocessError):
            pass
        capabilities = {"clipboardAvailable": clipboard_mode is not None,
                        "clipboardImageAvailable": clipboard_mode in {"wayland", "headless"}}
        if clipboard_mode is not None:
            capabilities["clipboardMode"] = clipboard_mode
        return {"name": socket.gethostname(), "system": "Linux",
                "projects": [display(item) for item in projects()], "volumes": storage(),
                "desktopStatus": desktop_status(), **capabilities,
                "jobProtocol": 1, "transferProtocol": 1}
    if action in {"job-start", "job-list", "job-status", "job-cancel", "job-artifact"}:
        return job_request(action, payload)
    if action == "desktop":
        status = desktop_status()
        if status == "needsHyprland":
            raise RequestError("Sign in to Hyprland on Linux, then try Open Desktop again.")
        server = shutil.which("gliff-server")
        if not server:
            raise RequestError("Set up Linux desktop sharing before using Open Desktop. Choose All controls on your Mac for setup instructions.")
        version = subprocess.run([server, "--version"], capture_output=True, text=True, timeout=3, check=True)
        reply = {"title": version.stdout.strip()}
        if probe := shutil.which("gliff-probe"):
            displays = subprocess.run([probe, "outputs"], capture_output=True, text=True, timeout=5)
            if displays.returncode == 0:
                outputs = re.findall(r"^\s*wl_output ([A-Za-z0-9_.-]+) ", displays.stdout, re.MULTILINE)
                reply["desktopOutput"] = next((name for name in outputs if not name.startswith("gliff-")), None)
        return reply
    if action == "input-geometry":
        return input_geometry()
    if action == "input-typing":
        return input_typing(payload)
    if action == "input-health":
        return input_health()
    if action == "input-reconnect":
        return reconnect_input()
    if action == "open-link":
        open_desktop(browser_url(payload.get("url")))
        return {}
    if action == "deliver-link":
        return deliver_link(payload.get("url"), payload.get("project"))
    if action == "reveal-upload":
        return reveal_upload(payload.get("project"))
    if action == "upload-status":
        return upload_status(payload.get("project"), payload.get("text"))
    if action == "pending":
        deadline_at = time.monotonic() + 18
        while True:
            queued = mailbox()
            if queued or time.monotonic() >= deadline_at:
                return {"handoffs": queued}
            time.sleep(0.5)
    if action == "ack":
        return acknowledge_handoff(ticket_id(payload.get("project")))
    if action == "reject":
        return reject_handoff(ticket_id(payload.get("project")))
    if action == "agents":
        return {"agents": agent_sessions()}
    if action == "mac-file-status":
        return {"transferStatus": mac_file_status(ticket_id(payload.get("project")))}
    if action == "save":
        return save_project(payload.get("name"), payload.get("path"))
    if action == "save-preset":
        return save_preset(payload)
    if action == "setup-hint":
        return setup_hint()
    if action in {"clipboard-put", "clipboard-get"}:
        return clipboard(action, payload.get("text"))
    if action == "scrape":
        return scrape(payload.get("url"))
    if action in {"open", "open-terminal", "build"}:
        project = next((entry for entry in projects() if entry["id"] == payload.get("project")), None)
        if not project:
            raise RequestError("This project is no longer saved on Linux.")
        directory = Path(project["path"]).resolve(strict=True)
        if not directory.is_dir():
            raise RequestError("The project folder is unavailable.")
        if action == "build":
            with project_build_lock(project["id"]).open("a") as lock:
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError as error:
                    raise RequestError("This project already has a build running.") from error
                return build_project(project, directory)
        if action == "open-terminal":
            open_terminal(directory)
        else:
            open_desktop(directory)
        return {"title": project["name"]}
    raise RequestError("Unknown Handoff Fox action.")


def end_clipboard_stream(_signum, _frame):
    raise EOFError


def main():
    os.umask(0o077)
    if len(sys.argv) == 5 and sys.argv[1] == "--run-job":
        run_job(sys.argv[2], int(sys.argv[3]), int(sys.argv[4]))
        return
    if len(sys.argv) == 6 and sys.argv[1] == "--watch-job":
        watch_job(sys.argv[2], int(sys.argv[3]), int(sys.argv[4]), int(sys.argv[5]))
        return
    if len(sys.argv) == 3 and sys.argv[1] == "--clipboard-event":
        try:
            clipboard_event(Path(sys.argv[2]))
        except (OSError, ValueError, RequestError, subprocess.SubprocessError):
            pass
        return
    if sys.argv[1:] == ["--watch-clipboard"]:
        signal.signal(signal.SIGHUP, end_clipboard_stream)
        signal.signal(signal.SIGTERM, end_clipboard_stream)
        try:
            clipboard_stream()
        except (EOFError, OSError, ValueError, AttributeError, RequestError, subprocess.SubprocessError):
            pass
        return
    if sys.argv[1:2] in (["--copy"], ["--paste"]):
        run_headless_clipboard(sys.argv[1] == "--copy", sys.argv[2:])
        return
    if len(sys.argv) == 3 and sys.argv[1] == "--download":
        try:
            token = ticket_id(sys.argv[2])
            if not (OUTBOX / f"{token}.json").is_file():
                raise RequestError("This file is no longer queued.")
            with (OUTBOX / f"{token}.bin").open("rb") as source:
                shutil.copyfileobj(source, sys.stdout.buffer, 262_144)
        except (OSError, RequestError):
            raise SystemExit(1)
        return
    try:
        args = sys.argv[1:]
        if args in (["--upload"], ["--upload-ticket"]):
            result = upload_file(durable=args == ["--upload-ticket"])
            if args == ["--upload-ticket"] and result.get("path"):
                stage_landed_file_clipboard(result["path"])
        elif len(args) in {2, 3} and args[0] == "--queue":
            result = {"handoffs": [queue_for_mac(args[1], args[2] if len(args) == 3 else None)]}
        else:
            body = sys.stdin.buffer.read(MAX_REQUEST + 1)
            if len(body) > MAX_REQUEST:
                raise RequestError("The request is too large.")
            payload = json.loads(body)
            if not isinstance(payload, dict):
                raise RequestError("The request must be a JSON object.")
            result = request(payload)
        answer = {"version": VERSION, "ok": True} | result
    except RequestError as error:
        answer = {"version": VERSION, "ok": False, "error": str(error)}
    except (OSError, ValueError, KeyError, TypeError, LookupError, subprocess.SubprocessError,
            http.client.HTTPException):
        answer = {"version": VERSION, "ok": False,
                  "error": "Linux could not complete the request. Check the receiver, project, or website."}
    print(json.dumps(answer))


if __name__ == "__main__":
    main()
