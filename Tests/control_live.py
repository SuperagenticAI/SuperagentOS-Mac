# SPDX-License-Identifier: Apache-2.0
"""Run with SuperQode's Python after scripts/app.sh debug. Uses only the cached base."""

from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
import io
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
from uuid import uuid4

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(sys.executable).absolute().parents[2] / "src"))
from superqode.sandbox.superagentos import (  # noqa: E402
    Cancelled,
    SuperagentOSBackend,
    SuperagentOSError,
    project_bundle,
)

BIN = Path(__file__).resolve().parents[1] / "dist/SuperagentOS.app/Contents/MacOS"
CACHE = Path.home() / "Library/Application Support/SuperagentOS/Images"
SHA = "c3fc61ae2588dc4c781fbf8acf7c6e5c792ac5f359a0ae185720197a3b9343e7"


def until(condition, seconds=20):
    end = time.monotonic() + seconds
    while not condition():
        if time.monotonic() > end:
            raise TimeoutError("Control test did not reach expected state")
        time.sleep(0.05)


@contextmanager
def fixture():
    with tempfile.TemporaryDirectory(prefix="saos-control-", dir="/private/tmp") as tmp:
        home = Path(tmp)
        library = home / "Library/Application Support/SuperagentOS"
        images = library / "Images"
        images.mkdir(parents=True, mode=0o700)
        library.chmod(0o700)
        for name in ("current.json", SHA + ".raw"):
            subprocess.run(["/bin/cp", "-c", CACHE / name, images / name], check=True)
        # Simulate both a previously published verifier and a crash mid-clone.
        stale = str(uuid4()).upper()
        disposable = library / "Ephemeral"
        disposable.mkdir(mode=0o700)
        for name in (stale, ".partial-" + str(uuid4())):
            entry = disposable / name
            entry.mkdir(mode=0o700)
            record = entry / "machine.json"
            record.write_text(
                json.dumps(
                    dict(
                        id=stale,
                        name="Previous verifier",
                        cpus=2,
                        memoryGiB=2,
                        diskGiB=40,
                        version="0.6.1",
                        created=0,
                        online=False,
                        provisioning="prepared",
                        ephemeral=True,
                    )
                )
            )
            record.chmod(0o600)
        sentinel = disposable / str(uuid4()).upper()
        sentinel.mkdir(mode=0o700)
        sock = library / "control.sock"
        os.environ.update(
            HOME=tmp, PATH=str(BIN) + ":/usr/bin:/bin", SAOS_MAC_CONTROL_SOCK=str(sock)
        )
        env = dict(HOME=tmp, PATH="/usr/bin:/bin", SAOS_TEST_HOME=tmp)
        app = subprocess.Popen(
            [BIN / "SuperagentOS", "--control-test"], env=env, stdin=subprocess.PIPE
        )
        try:
            until(lambda: sock.is_socket() or app.poll() is not None)
            assert app.poll() is None
            assert list(disposable.iterdir()) == [sentinel]
            sentinel.rmdir()
            print("PASS startup recovery of flagged machines only")
            assert library.stat().st_mode & 0o777 == 0o700
            assert sock.stat().st_mode & 0o777 == 0o600
            yield SuperagentOSBackend(socket_path=sock, transport="socket"), library
        finally:
            if app.poll() is None:
                app.stdin.close()
                try:
                    app.wait(timeout=70)
                except subprocess.TimeoutExpired:
                    app.terminate()
                    app.wait(timeout=10)
                    raise
            assert app.returncode == 0
            assert not sock.exists()
            assert not list((library / "Ephemeral").iterdir())


def reject(f):
    try:
        f()
    except SuperagentOSError:
        return
    raise AssertionError("Expected server rejection")


def check(client, library):
    assert client.ping() == dict(
        protocol="saos-control/v1", app_version="0.2.0", os_version="0.6.1"
    )
    (row,) = client.list_machines()
    machine = row["id"]
    assert row == client.status(machine)
    assert row["network"] == "offline" and row["power"] == "stopped"
    assert json.loads(subprocess.check_output(["saos-mac", "list"])) == {"machines": [row]}
    assert json.loads(subprocess.check_output(["saos-mac", "status", machine])) == row
    reject(lambda: client.ephemeral_destroy(machine))
    reject(lambda: client.exec(machine, ["true"]))
    cli = SuperagentOSBackend(transport="saos-mac")
    assert cli.ping() == client.ping()
    print("PASS ping, list, status, protected persistent machine, saos-mac control")
    start = time.monotonic()
    assert client.start(machine) == {}
    assert client.status(machine)["power"] == "running"
    print(f"PASS start to authenticated VSOCK {time.monotonic() - start:.2f}s")

    def execute(*argv, **options):
        result = client.exec(machine, list(argv), **options)
        assert result["exit_code"] == 0, (argv[:3], result)
        return result["stdout"]

    info = json.loads(execute("saos", "info"))
    assert "0.6.1" in info["os"] and info["arch"] == "aarch64", info["os"]
    assert execute("ls", "/sys/class/net").strip() == "lo"
    assert cli.exec(machine, ["printf", "bridge"])["stdout"] == "bridge"
    print("PASS real v0.6.1, no NIC, Python CLI bridge")

    direct = subprocess.run(
        [
            "saos-mac",
            "exec",
            machine,
            "--timeout",
            "8",
            "--",
            "sh",
            "-c",
            "cat; echo err >&2; exit 7",
        ],
        input=b"\x00abc\n",
        capture_output=True,
    )
    assert (direct.returncode, direct.stdout, direct.stderr) == (7, b"\x00abc\n", b"err\n"), direct
    text = "line\n'\"$;\\ \u2603"
    assert execute("printf", "%s", text) == text
    result = execute("env", env={"TERM": "xterm", "NO_COLOR": "1"})
    assert "TERM=xterm\n" in result and "NO_COLOR=1" in result and "SAOS_" not in result
    assert (
        execute(
            "python3",
            "-I",
            "-c",
            "import sys; print(sys.stdin.buffer.read().hex())",
            stdin=b"ab\0c\xff\n",
        )
        == "61620063ff0a\n"
    )
    events = []
    start = time.monotonic()
    reply = client.exec(
        machine,
        ["sh", "-c", "printf first; sleep .6; printf second >&2; exit 13"],
        on_event=lambda kind, data: events.append((kind, time.monotonic(), data)),
    )
    assert reply["exit_code"] == 13 and reply["stdout"] == "first" and reply["stderr"] == "second"
    assert events[-1][1] - next(t[1] for t in events if t[0] == "stdout") > 0.35, events
    assert events[0][0] == "progress" and not reply["timed_out"]
    print("PASS live output, argv, clean environment, binary stdin, direct CLI, nonzero exit")
    result = client.exec(
        machine, ["sh", "-c", "(sleep 1; touch /tmp/late) & wait"], timeout_sec=0.8
    )
    assert result["timed_out"] and result["exit_code"] != 0 and result["duration_ms"] < 900, result
    cancel = threading.Event()
    cancelling = SuperagentOSBackend(socket_path=client.socket_path, cancel_event=cancel)
    try:
        cancelling.exec(
            machine,
            ["sh", "-c", "(sleep 1; touch /tmp/leak) & echo ready; wait"],
            on_event=lambda k, d: cancel.set() if k == "stdout" else None,
        )
    except Cancelled:
        pass
    else:
        raise AssertionError("Expected cancellation")
    time.sleep(1.2)
    execute("sh", "-c", "test ! -e /tmp/leak && test ! -e /tmp/late")
    print("PASS timeout and disconnect killed both process groups")

    ready = client.exec(machine, ["saos", "ready", "--agent", "codex", "--json"])
    assert type(json.loads(ready["stdout"])["ready"]) is bool
    print("PASS saos ready probe, provisioned =", json.loads(ready["stdout"])["ready"])
    space = "demo"
    root = library / "sample"
    root.mkdir()
    (root / "hello.py").write_text("print(42)\n")
    (root / "old").write_text("old\n")
    (root / "tool").write_text("#!/bin/sh\necho ok\n")
    (root / "tool").chmod(0o755)
    bundle = project_bundle(root)
    assert client.push_bundle(machine, space, bundle, "host-reference") == {}
    reject(lambda: client.push_bundle(machine, space, bundle))
    assert execute("pwd", space=space).strip() == "/work/demo"
    assert execute("./tool", space=space) == "ok\n"
    assert execute("git", "status", "--porcelain", space=space) == ""
    reject(lambda: client.exec(machine, ["pwd"], space=space, cwd="/work/demo/../"))
    execute("ln", "-s", "/tmp", "outside", space=space)
    reject(lambda: client.exec(machine, ["pwd"], space=space, cwd="/work/demo/outside"))
    execute("rm", "outside", space=space)
    print("PASS project_bundle, push_bundle, clean Git baseline, modes, cwd confinement")

    def tracked(target, command):
        result = json.loads(
            execute(
                "saos",
                "exec",
                "--space",
                target,
                "--track",
                "--timeout",
                "15",
                "--inline",
                "65536",
                "--",
                "sh",
                "-c",
                command,
            )
        )
        assert result["exit_code"] == 0, result
        return result

    record = tracked(
        space, "python3 hello.py; echo '# edit' >> hello.py; rm old; echo file > new; chmod -x tool"
    )
    run = record["run"]
    assert (
        json.loads(
            execute(
                "saos", "output", run, "--stream", "stdout", "--offset", "0", "--limit", "65536"
            )
        )["data"]
        == "42\n"
    )
    trace = execute("saos", "trace", "export", run)
    assert all(isinstance(json.loads(row), dict) for row in trace.splitlines()) and trace
    execute("saos", "checkpoint", "save", space, "round1")
    execute("saos", "checkpoint", "fork", space, "round1", "review", "--overlay")
    assert tracked("review", "python3 hello.py")["stdout"] == "42\n"
    execute("saos", "space", "unmount", "review")
    execute("saos", "space", "delete", "review", "--confirm")
    diff = client.pull_diff(machine, space, "host-reference")
    assert set(diff["files_changed"]) == {"new", "old", "hello.py", "tool"} and diff[
        "diff"
    ].endswith("\n"), diff
    assert "round1" in diff["checkpoints"] and trace in diff["trace_jsonl"]
    assert "old mode 100755" in diff["diff"] and "new file mode" in diff["diff"]
    execute(
        "git",
        "-c",
        "user.name=test",
        "-c",
        "user.email=test@localhost",
        "commit",
        "-qm",
        "test",
        space=space,
    )
    assert client.pull_diff(machine, space)["diff"] == diff["diff"]
    print(
        "PASS tracked saos exec, output, trace, checkpoint save/fork, overlay unmount/delete, cumulative pull_diff"
    )

    for kind, name in [
        (tarfile.SYMTYPE, "link"),
        (tarfile.LNKTYPE, "hard"),
        (tarfile.CHRTYPE, "dev"),
        (tarfile.REGTYPE, "/tmp/escape"),
        (tarfile.REGTYPE, "dir/../outside"),
        (tarfile.REGTYPE, "a/.git/hooks/pre-commit"),
        (tarfile.REGTYPE, "duplicate"),
    ]:
        stream = io.BytesIO()
        with tarfile.open(fileobj=stream, mode="w:gz") as archive:
            entry = tarfile.TarInfo(name)
            entry.type = kind
            archive.addfile(entry)
            if name == "duplicate":
                archive.addfile(entry)
        reject(lambda: client.push_bundle(machine, "bad", stream.getvalue()))
    execute("test", "!", "-e", "/work/bad")
    print("PASS archive rejection before publication")
    if os.environ.get("SAOS_TEST_LARGE") == "1":
        stream = io.BytesIO()
        with tarfile.open(fileobj=stream, mode="w:gz", compresslevel=0) as archive:
            entry = tarfile.TarInfo("large")
            entry.size = (128 << 20) - 65536
            with open("/dev/zero", "rb") as zeros:
                archive.addfile(entry, zeros)
        # gzip readers accept zero padding after the member.
        data = stream.getvalue().ljust(128 << 20, b"\0")
        assert len(data) == 128 << 20
        large = SuperagentOSBackend(socket_path=client.socket_path, timeout=120)
        assert large.push_bundle(machine, "large", data) == {}
        assert int(execute("stat", "-c", "%s", "/work/large/large")) == entry.size
        print("PASS full 128 MiB gzip archive over NDJSON")
        del data, stream

    with ThreadPoolExecutor(4) as pool:
        assert list(pool.map(lambda i: execute("printf", str(i)), range(4))) == ["0", "1", "2", "3"]
    disposables = library / "Ephemeral"
    disposable = client.ephemeral_create(network="offline", name="Verifier", cpus=2, memory_gib=2)[
        "machine"
    ]
    assert disposable != machine
    row = client.status(disposable)
    assert (
        row["power"] == "running"
        and row["network"] == "offline"
        and row["cpus"] == 2
        and row["memory_gib"] == 2
    )
    assert client.exec(disposable, ["test", "!", "-e", "/work/demo"])["exit_code"] == 0
    assert client.push_bundle(disposable, space, bundle) == {}
    probe = client.exec(
        disposable, ["saos", "ready", "--space", space, "--agent", "codex", "--json"]
    )
    assert type(json.loads(probe["stdout"])["ready"]) is bool
    assert client.ephemeral_destroy(disposable) == {}
    reject(lambda: client.status(disposable))
    assert not list(disposables.iterdir())
    print("PASS concurrent exec, disposable boot, isolation, destruction")
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.connect(str(client.socket_path))
        s.sendall(
            (
                json.dumps(
                    dict(
                        protocol="saos-control/v1",
                        id=str(uuid4()),
                        op="ephemeral_create",
                        params={"network": "offline"},
                    )
                )
                + "\n"
            ).encode()
        )
        until(lambda: any(d for d in disposables.iterdir() if not d.name.startswith(".")))
    until(lambda: not list(disposables.iterdir()))
    assert client.stop(machine) == {} and client.status(machine)["power"] == "stopped"
    print("PASS disconnected disposable cleanup and full stop")
    subprocess.run(["saos-mac", "start", machine], check=True, stdout=subprocess.DEVNULL)
    assert client.pull_diff(machine, space)["diff"] == diff["diff"]
    execute("git", "tag", "-f", "quorum-base", "HEAD", space=space)
    reject(lambda: client.pull_diff(machine, space))
    subprocess.run(["saos-mac", "stop", machine], check=True, stdout=subprocess.DEVNULL)
    assert client.status(machine)["power"] == "stopped"
    print("PASS restart and persistent baseline")
    client.ephemeral_create(network="offline")


if __name__ == "__main__":
    with fixture() as args:
        check(*args)
    print("PASS quit cleanup, no socket or disposable left")
