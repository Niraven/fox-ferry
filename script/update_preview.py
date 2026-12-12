#!/usr/bin/env python3
"""Check or update a clean Fox Ferry source preview from the checkout root."""

import argparse
from datetime import datetime, timezone
import fcntl
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

HOME = Path.home()
STATE = Path(os.environ.get("XDG_STATE_HOME", HOME / ".local/state")) / "fox-ferry"
LAST = STATE / "preview-last"
ENABLED = STATE / "preview-enabled"
PAUSE = STATE / "sync-pause"
APPLIED = STATE / "preview-applied"
STAGED = STATE / "preview-staged"
ZIP = STATE / "Fox Ferry.zip"
IDENTIFIER = "io.github.niraven.handofffox"
ORIGIN = "https://github.com/Niraven/fox-ferry.git"
REF = "refs/fox-ferry/preview"
MAC = platform.system() == "Darwin"


class Deferred(Exception):
    pass


def run(*args, timeout=60, **kwargs):
    return subprocess.run(args, check=True, timeout=timeout, capture_output=True,
                          text=True, **kwargs).stdout.strip()


def git(*args, **kwargs):
    return run("git", *args, **kwargs)


def read(path):
    return path.read_text().strip() if path.exists() else ""


def write(path, data, mode=0o600):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=path.parent) as scratch:
        new = Path(scratch) / path.name
        new.write_bytes(data)
        new.chmod(mode)
        new.replace(path)


def checkout():
    if Path(git("rev-parse", "--show-toplevel")).resolve() != Path.cwd():
        raise RuntimeError("Run from the checkout root")
    if (git("config", "--get-all", "remote.origin.url") != ORIGIN or
            git("remote", "get-url", "--all", "origin") != ORIGIN):
        raise RuntimeError("Expected the official Fox Ferry HTTPS origin")
    if git("branch", "--show-current") != "main":
        raise Deferred("not on main")
    gitdir = Path(git("rev-parse", "--absolute-git-dir"))
    if any((gitdir / name).exists() for name in
           ("index.lock", "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-apply",
            "rebase-merge", "sequencer", "BISECT_START")):
        raise Deferred("Git operation in progress")
    if git("status", "--porcelain", "--untracked-files=normal", "--ignore-submodules=none"):
        raise Deferred("dirty checkout")
    return git("rev-parse", "HEAD")


def idle(apply=False):
    if PAUSE.exists():
        raise Deferred("paused")
    commands = run("ps", "-ww", "-U", str(os.getuid()), "-o", "command=")
    if not commands:
        raise Deferred("cannot check for active sessions")
    for command in commands.splitlines():
        # A paired Mac normally has a pending JSON poll, clipboard watcher,
        # and reverse Deskflow tunnel open for the whole login session.
        transfer = re.search(r"(?:^|[/ ])(?:desktop-link-peer|desktop_link_peer\.py) "
                             r"--(?:upload(?:-ticket)?|download|queue)(?: |$)", command)
        command = re.sub(r" -R ?(?:127\.0\.0\.1:)?24800:(?:localhost|127\.0\.0\.1):24800(?= |$)", "", command)
        desktop = re.search(r"(?:^|[/ ])(?:mac-gliff|gliff-server)(?: |$)|Fox Ferry Desktop\.app/", command)
        port = re.search(r"(?:^|[/ ])ssh (?:.* )?-[LR] ?\S+", command)
        app = apply and re.search(r"(?:^|[/ ])DesktopLink(?: |$)", command)
        if desktop or port or app or transfer:
            raise Deferred("busy with a handoff, desktop, port or running app")


def linux_files(source):
    # The tray installer also configures autostart and the watchdog. Refresh only
    # an existing tray and its icons, leaving all session settings alone.
    binary = HOME / ".local/bin"
    yield source / "peer/desktop_link_peer.py", binary / "desktop-link-peer", 0o755
    if (binary / "desktop-link").exists() or (binary / "desktop-link").is_symlink():
        data = Path(os.environ.get("XDG_DATA_HOME", HOME / ".local/share"))
        for name in ("TrayFox.png", "FoxRest.png", "FoxAlert.png"):
            yield source / "assets" / name, data / "desktop-link" / name, 0o644
        icon = data / "icons/hicolor/512x512/apps/io.github.niraven.handofffox.png"
        yield source / "assets/DesktopLink.png", icon, 0o644
        yield source / "omarchy/desktop_link.py", binary / "desktop-link", 0o755


def test_linux(source):
    home = source.parent / "test-home"
    home.mkdir()
    # No real desktop bus, clipboard helpers, SSH, or service manager.
    (home / "cat").symlink_to("/bin/cat")
    env = {"HOME": str(home), "PATH": str(home)}
    reply = json.loads(run(sys.executable, "-B", "peer/desktop_link_peer.py", cwd=source,
                           input='{"version":1,"action":"pair"}', env=env))
    if (not isinstance(reply, dict) or reply.get("ok") is not True
            or any(reply.get(key) != 1 for key in ("version", "jobProtocol", "transferProtocol"))):
        raise RuntimeError("Incompatible receiver protocol")
    run(sys.executable, "-B", "-m", "unittest", "script.test_transfer_receipts",
        "script.test_linux_drop", cwd=source, env=env, timeout=180)


def install_linux(source):
    files = list(linux_files(source))
    if any(target.is_symlink() for _, target, _ in files):
        raise RuntimeError("Refusing to replace a linked installation")
    previous = {}
    try:
        for src, target, mode in files:
            data = src.read_bytes()
            if target.exists():
                old = target.read_bytes()
                if old == data and target.stat().st_mode & 0o777 == mode:
                    continue
                previous[target] = old, target.stat().st_mode & 0o777
                write(target.with_name(target.name + ".preview.bak"), *previous[target])
            else:
                previous[target] = None
            write(target, data, mode)
    except Exception:
        for target, backup in previous.items():
            if backup:
                write(target, *backup)
            elif target.exists():
                target.rename(target.with_name(target.name + ".failed"))
        raise


def digest(path):
    sha = hashlib.sha256()
    with path.open("rb") as source:
        for block in iter(lambda: source.read(1024 * 1024), b""):
            sha.update(block)
    return sha.hexdigest()


def build_mac(source):
    try:
        run("bash", "script/check_mac.sh", cwd=source, timeout=900)
        # --install and --verify can terminate a running copy.
        run("bash", "script/build_and_run.sh", "--package", cwd=source, timeout=2700)
    except subprocess.SubprocessError as error:
        raise RuntimeError("Mac checks or packaging failed") from error


def stage_mac(source, revision):
    package = source / "dist/Fox Ferry.zip"
    with tempfile.TemporaryDirectory(dir=STATE) as scratch:
        copy = Path(scratch) / package.name
        shutil.copyfile(package, copy)
        receipt = f"{revision} {digest(copy)}"
        copy.replace(ZIP)
        write(STAGED, receipt.encode())
    return f"staged {revision} (quit Fox Ferry and run apply)"


def apply_mac(revision):
    if not MAC or not ZIP.is_file() or read(STAGED) != f"{revision} {digest(ZIP)}":
        raise RuntimeError("No verified Mac package for this checkout. Run the updater again")
    installed = HOME / "Applications/Fox Ferry.app"
    with tempfile.TemporaryDirectory(dir=installed.parent) as scratch:
        candidate = Path(scratch) / installed.name
        run("ditto", "-x", "-k", ZIP, scratch)
        for app in (candidate, installed):
            if app.is_symlink():
                raise RuntimeError("Refusing to replace a linked app")
            info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
            if info.get("CFBundleIdentifier") != IDENTIFIER:
                raise RuntimeError("Unexpected Mac app identifier")
        run("codesign", "--verify", "--deep", "--strict", candidate)
        if checkout() != revision:
            raise Deferred("checkout changed during verification")
        idle(apply=True)
        backup = Path(tempfile.mkdtemp(prefix=".fox-ferry-", dir=installed.parent)) / "previous.app.bak"
        installed.rename(backup)
        try:
            candidate.rename(installed)
        except OSError:
            backup.rename(installed)
            raise
        write(APPLIED, revision.encode())
        write(STAGED, b"")
        return f"installed {revision} (previous app at {backup})"


def update(action):
    idle(apply=action == "apply")
    old = checkout()
    if action == "apply":
        return apply_mac(old)
    env = dict(os.environ, GIT_TERMINAL_PROMPT="0", GIT_ALLOW_PROTOCOL="https", GIT_ASKPASS="/usr/bin/false")
    env.pop("GIT_SSL_NO_VERIFY", None)
    try:
        git("-c", f"http.{ORIGIN}.sslVerify=true", "-c", f"http.{ORIGIN}.followRedirects=false",
            "-c", "credential.helper=", "fetch", "--no-tags", "--no-recurse-submodules",
            "--no-write-fetch-head", ORIGIN, f"refs/heads/main:{REF}", env=env)
    except subprocess.SubprocessError as error:
        raise RuntimeError("fetch failed, check connectivity and origin") from error
    revision = git("rev-parse", REF)
    try:
        git("merge-base", "--is-ancestor", old, revision)
    except subprocess.CalledProcessError as error:
        raise RuntimeError("main cannot fast-forward to the upstream revision") from error
    if action == "check":
        return f"checkout current {revision}" if old == revision else f"available {revision}"
    if old == revision == read(APPLIED):
        return f"current {revision}"

    if MAC and old == revision and ZIP.is_file() and read(STAGED) == f"{revision} {digest(ZIP)}":
        return f"staged {revision} (quit Fox Ferry and run apply)"

    # Never run tests or builds in the user's working tree. Keep the original
    # checkout and installation intact if the candidate fails verification.
    with tempfile.TemporaryDirectory(prefix="fox-ferry-") as scratch:
        source = Path(scratch) / "source"
        git("clone", "--shared", "--no-checkout", "--", str(Path.cwd()), str(source))
        git("checkout", "--detach", revision, cwd=source)
        if MAC:
            build_mac(source)
        else:
            try:
                test_linux(source)
            except subprocess.SubprocessError as error:
                raise RuntimeError("Linux receiver or tray tests failed") from error
        idle()
        if checkout() != old:
            raise Deferred("checkout changed during verification")
        git("merge", "--ff-only", "--no-overwrite-ignore", "--no-autostash", revision)
        if checkout() != revision:
            raise Deferred("checkout changed during update")
        idle()
        if MAC:
            return stage_mac(source, revision)
        install_linux(source)
        write(APPLIED, revision.encode())
        return f"installed {revision}"


def schedule_mac(enable, command, env):
    label = IDENTIFIER + ".preview"
    domain = f"gui/{os.getuid()}"
    agent = HOME / f"Library/LaunchAgents/{label}.plist"
    try:
        run("launchctl", "print", f"{domain}/{label}")
    except subprocess.CalledProcessError:
        pass
    else:
        run("launchctl", "bootout", f"{domain}/{label}")
    if not enable:
        if agent.exists():
            agent.rename(agent.with_suffix(".plist.disabled"))
        return
    env["PATH"] = f"{HOME}/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    write(agent, plistlib.dumps(dict(Label=label, ProgramArguments=command,
                                    WorkingDirectory=str(Path.cwd()), EnvironmentVariables=env,
                                    StartInterval=3600, ProcessType="Background")))
    run("launchctl", "bootstrap", domain, agent)


def schedule_linux(enable, command, env):
    units = Path(os.environ.get("XDG_CONFIG_HOME", HOME / ".config")) / "systemd/user"
    timer = units / "fox-ferry-preview.timer"
    if not enable:
        run("systemctl", "--user", "disable", "--now", timer.name)
        return

    def escape(value):
        if any(c in value for c in '\r\n"\\$'):
            raise RuntimeError("Unsupported character in scheduler path")
        return value.replace("%", "%%")

    args = " ".join(f'"{escape(arg)}"' for arg in command)
    settings = "".join(f'Environment="{key}={escape(value)}"\n' for key, value in env.items())
    write(timer.with_suffix(".service"), f"""[Unit]
Description=Update the Fox Ferry source preview
[Service]
Type=oneshot
TimeoutStartSec=10min
WorkingDirectory={escape(str(Path.cwd()))}
{settings}ExecStart={args}
""".encode())
    write(timer, b"""[Unit]
Description=Check Fox Ferry hourly
[Timer]
OnCalendar=hourly
Persistent=true
[Install]
WantedBy=timers.target
""")
    run("systemctl", "--user", "daemon-reload")
    run("systemctl", "--user", "enable", "--now", timer.name)


def schedule(enable):
    # Run a trusted copy outside the checkout. An edited script or a branch
    # switch must not become code execution at the next timer tick.
    runner = STATE / "update_preview.py"
    if enable:
        checkout()
        write(runner, Path(__file__).read_bytes())
    if ENABLED.exists():
        ENABLED.replace(STATE / "preview-enabled.bak")
    command = [sys.executable, "-I", str(runner), "scheduled"]
    env = {key: os.environ[key] for key in ("XDG_STATE_HOME", "XDG_DATA_HOME") if key in os.environ}
    if MAC:
        schedule_mac(enable, command, env)
    else:
        schedule_linux(enable, command, env)
    if enable:
        write(ENABLED, os.fsencode(Path.cwd()))
    return "enabled" if enable else "disabled"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("run", "check", "apply", "pause", "resume", "status",
                                            "enable", "disable", "scheduled"))
    args = parser.parse_args()
    os.environ["GIT_NO_REPLACE_OBJECTS"] = "1"
    STATE.mkdir(parents=True, exist_ok=True, mode=0o700)
    if args.action == "pause":
        PAUSE.touch()
        return print("paused")
    if args.action == "resume":
        if PAUSE.exists():
            PAUSE.replace(STATE / "sync-pause.bak")
        return print("resumed")
    if args.action == "status":
        print("enabled" if ENABLED.exists() else "disabled", "paused" if PAUSE.exists() else "ready")
        print("installed", read(APPLIED) or "unknown", "staged", read(STAGED).partition(" ")[0] or "none")
        return print("last attempt", read(LAST) or "none")
    with (STATE / "sync.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Deferred("another update is busy")
        if args.action in ("enable", "disable"):
            return print(schedule(args.action == "enable"))
        if args.action == "scheduled" and read(ENABLED) != str(Path.cwd()):
            raise Deferred("disabled for this checkout")
        try:
            result = update(args.action)
        except Deferred as error:
            result = f"Deferred: {error}"
        except FAILURES as error:
            record(failure(error))
            raise
        record(result)
        print(result)


FAILURES = (OSError, ValueError, RuntimeError, subprocess.SubprocessError, plistlib.InvalidFileException)


def failure(error):
    # Raw command diagnostics can include account URLs or process arguments.
    message = str(error) if isinstance(error, RuntimeError) else type(error).__name__
    return "Update failed: " + message


def record(result):
    timestamp = datetime.now(timezone.utc).isoformat(timespec="seconds")
    write(LAST, f"{timestamp} {result}".encode())


if __name__ == "__main__":
    try:
        main()
    except Deferred as error:
        print("Deferred:", error)
    except FAILURES as error:
        sys.exit(failure(error))
