# SPDX-License-Identifier: Apache-2.0
"""Runs only in the Linux guest under python3 -I. FD 0 stays open as a cancellation signal."""

import base64
import gzip
import io
import json
import os
from pathlib import Path
import pwd
import select
import selectors
import signal
import subprocess
import sys
import tarfile
import tempfile
import threading
import time

LIMIT = 128 << 20
WORK = Path("/work")
HOME = pwd.getpwuid(os.getuid()).pw_dir
CLEAN = dict(
    HOME=HOME,
    USER="agent",
    LOGNAME="agent",
    LANG="C.UTF-8",
    PATH=f"{HOME}/.local/bin:/usr/local/bin:/usr/bin:/bin",
)
GIT_ENV = dict(
    CLEAN,
    GIT_CONFIG_NOSYSTEM="1",
    GIT_CONFIG_GLOBAL="/dev/null",
    GIT_NO_REPLACE_OBJECTS="1",
    GIT_TERMINAL_PROMPT="0",
)


def emit(**message):
    data = json.dumps(message, separators=(",", ":"), ensure_ascii=False).encode() + b"\n"
    sys.stdout.buffer.write(data)
    sys.stdout.buffer.flush()


def decoded(value):
    data = base64.b64decode(value, validate=True)
    if len(data) > LIMIT:
        raise ValueError
    return data


def enter(p):
    """Walk relative to the space using openat. Never follow a project symlink."""
    if "space" not in p:
        os.chdir(p.get("cwd", HOME))
        return
    base = WORK / p["space"]
    cwd = Path(p.get("cwd", str(base)))
    parts = cwd.relative_to(base).parts if cwd.is_absolute() else cwd.parts
    if ".." in parts:
        raise ValueError
    for part in (base, *parts):
        fd = os.open(part, os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            os.fchdir(fd)
        finally:
            os.close(fd)


def stop_tree(pid):
    # saos exec may create its own session. Freeze the parent before walking its children.
    try:
        os.kill(pid, signal.SIGSTOP)
        for task in Path(f"/proc/{pid}/task").iterdir():
            for child in (task / "children").read_text().split():
                stop_tree(int(child))
        os.kill(pid, signal.SIGKILL)
    except (ProcessLookupError, FileNotFoundError, PermissionError):
        pass


def execute(p):
    enter(p)
    env = {**CLEAN, **p.get("env", {})}
    start = time.monotonic()
    deadline = start + p.get("timeout_sec", 300)
    timed_out = False
    with tempfile.TemporaryFile() as stdin, selectors.DefaultSelector() as poll:
        stdin.write(decoded(p.get("stdin_b64", "")))
        stdin.seek(0)
        if select.select([0], [], [], 0)[0]:
            return dict(exit_code=124, duration_ms=0, timed_out=True)
        try:
            proc = subprocess.Popen(
                p["argv"],
                stdin=stdin,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                env=env,
                start_new_session=True,
            )
        except (FileNotFoundError, PermissionError) as exc:
            return dict(
                exit_code=127 if isinstance(exc, FileNotFoundError) else 126,
                duration_ms=round(1000 * (time.monotonic() - start)),
                timed_out=False,
            )
        try:
            poll.register(0, selectors.EVENT_READ, "cancel")
            poll.register(proc.stdout, selectors.EVENT_READ, "stdout")
            poll.register(proc.stderr, selectors.EVENT_READ, "stderr")
            emit(event="progress", data={"phase": "started"})
            while True:
                left = deadline - time.monotonic()
                if left <= 0:
                    timed_out = True
                    break
                for key, _ in poll.select(min(0.02, left)):
                    if key.fd == 0:
                        # Both a host deadline and client disconnect close SSH stdin.
                        timed_out = True
                        break
                    block = os.read(key.fd, 32768)
                    if not block:
                        poll.unregister(key.fd)
                    else:
                        emit(event=key.data, data=base64.b64encode(block).decode())
                if timed_out:
                    break
                if len(poll.get_map()) == 1 and os.waitid(
                    os.P_PID, proc.pid, os.WNOHANG | os.WEXITED | os.WNOWAIT
                ):
                    break
        finally:
            # Keep the leader unreaped until killpg, so its PID cannot be recycled.
            stop_tree(proc.pid)
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            code = proc.wait()
    return dict(
        exit_code=code, timed_out=timed_out, duration_ms=round(1000 * (time.monotonic() - start))
    )


def git(tree, *args):
    return subprocess.check_output(
        [
            "/usr/bin/git",
            "-c",
            "core.hooksPath=/dev/null",
            "-c",
            "core.fsmonitor=false",
            "-c",
            "user.name=SuperagentOS",
            "-c",
            "user.email=agent@localhost",
            *args,
        ],
        cwd=tree,
        env=GIT_ENV,
        stdin=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )


def saos(*args):
    return json.loads(
        subprocess.check_output(
            ["saos", *args],
            cwd=HOME,
            env=CLEAN,
            stdin=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    )


def extract(blob, tree):
    # Bound all uncompressed input, including PAX records and padding, before parsing tar.
    with gzip.GzipFile(fileobj=io.BytesIO(blob)) as compressed, tempfile.TemporaryFile() as raw:
        while data := compressed.read(1 << 20):
            if raw.tell() + len(data) > LIMIT + (64 << 20):
                raise ValueError
            raw.write(data)
        raw.seek(0)
        seen = set()
        total = 0
        with tarfile.open(fileobj=raw, mode="r:") as archive:
            for item in archive:
                parts = item.name.split("/")
                total += item.size
                if (
                    item.type not in (tarfile.REGTYPE, tarfile.AREGTYPE)
                    or item.linkname
                    or item.sparse is not None
                    or item.mode not in (0o644, 0o755)
                    or item.size < 0
                    or total > LIMIT
                    or len(seen) >= 100000
                    or "\\" in item.name
                    or "\0" in item.name
                    or item.name in seen
                    or any(part.casefold() in ("", ".", "..", ".git") for part in parts)
                ):
                    raise ValueError
                item.name.encode("utf-8")
                seen.add(item.name)
                path = tree.joinpath(*parts)
                path.parent.mkdir(parents=True, exist_ok=True)
                with archive.extractfile(item) as source, path.open("xb") as target:
                    while chunk := source.read(1 << 20):
                        target.write(chunk)
                    os.fchmod(target.fileno(), item.mode)
            raw.seek(archive.offset)
            while tail := raw.read(1 << 20):
                if any(tail):
                    raise ValueError


def push(p):
    space = p["space"]
    dest = WORK / space
    if dest.is_symlink() or (dest.exists() and any(dest.iterdir())):
        raise ValueError
    with tempfile.TemporaryDirectory(dir=WORK, prefix=".control-") as tmp:
        tree = Path(tmp) / "tree"
        tree.mkdir(mode=0o700)
        extract(decoded(p["bundle_b64"]), tree)
        git(tree, "init", "-q")
        git(tree, "add", "-f", "-A", "--", ".")
        git(tree, "commit", "--allow-empty", "-qm", "Imported snapshot")
        git(tree, "tag", "quorum-base")
        pin = git(tree, "rev-parse", "HEAD").decode().strip()
        if not dest.exists():
            saos("space", "create", space)
        if dest.is_symlink() or not saos("space", "status", space)["available"]:
            raise ValueError
        # rename refuses a nonempty destination even if a writer raced validation.
        os.replace(tree, dest)
        return {"baseline": pin}


def pull(p):
    space = p["space"]
    tree = WORK / space
    if tree.is_symlink() or (tree / ".git").is_symlink() or not (tree / ".git").is_dir():
        raise ValueError
    if git(tree, "rev-parse", "refs/tags/quorum-base").decode().strip() != p["baseline"]:
        raise ValueError
    git(tree, "add", "-A", "--", ".")
    flags = ["diff", "--cached", "--no-renames", "--no-ext-diff", "--no-textconv"]
    diff = git(tree, *flags, "--binary", p["baseline"], "--").decode()
    names = git(tree, *flags, "--name-only", "-z", p["baseline"], "--").decode()
    state = saos("space", "status", space)
    trace = []
    for command in reversed(state["commands"]):
        if command["trace"]:
            data = subprocess.check_output(
                ["saos", "trace", "export", command["run"]],
                stdin=subprocess.DEVNULL,
                env=CLEAN,
                cwd=HOME,
            )
            trace.extend(data.decode().splitlines(keepends=True))
    return dict(
        diff=diff,
        files_changed=names.rstrip("\0").split("\0") if names else [],
        checkpoints=state["checkpoints"],
        trace_jsonl="".join(trace),
    )


def watch_disconnect():
    # For imports and Git operations, interrupt the main thread so subprocess.run
    # kills its child and TemporaryDirectory unwinds before the relay is retired.
    os.read(0, 1)
    os.kill(os.getpid(), signal.SIGINT)


def main():
    # Only the fixed program travels in the SSH command. All dynamic values use stdin.
    request = json.loads(sys.stdin.buffer.readline())
    op = request["op"]
    if op != "exec":
        threading.Thread(target=watch_disconnect, daemon=True).start()
    result = {"exec": execute, "push_bundle": push, "pull_diff": pull}[op](request["params"])
    emit(result=result)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        # Never serialize command lines, data, traces or guest exceptions into diagnostics.
        emit(error=True)
