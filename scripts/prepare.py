#!/usr/bin/python3
# SPDX-License-Identifier: Apache-2.0
"""Development-only import of the frozen ARM64 release. Never invoked by the VM."""
import argparse
import hashlib
import json
import os
import shutil
import stat
import struct
import subprocess
import tempfile
import time
import zipfile
from datetime import datetime
from pathlib import Path

NAME = "superagentos-0.6.0-arm64"
FILES = sorted([NAME + "." + ext for ext in ("axbench.json", "benchmarks.json",
               "iso", "packages.tsv", "qcow2", "sha256")] + ["saos-vm-linux.tar.gz"])
SUMS = "db73806dfd1e95d26fb79527dc24d1a7dde744424695e75bd4e4729e8d24ec79"
ZIP = "b82f66cd6e168bd4cc26c81533f7cc27af7a1b69dc0b8b02de5b73ed18f8175d"
QCOW = "dfc354a36a128262b052504399e160e1a2bae41c8a20e49a3c57703b35c63bea"
TOOL = Path("/Applications/Docker.app/Contents/MacOS/qemu-img")
ROOT = Path("/private/tmp") / ("SuperagentOS-Stage1-%d" % os.getuid())


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def digest(path):
    require(stat.S_ISREG(path.lstat().st_mode), "Expected a regular release file")
    h = hashlib.sha256()
    with path.open("rb") as src:
        for block in iter(lambda: src.read(2**20), b""):
            h.update(block)
    return h.hexdigest()


class Stream:
    """Non-seekable ZIP output reproduces GitHub's streaming data descriptors."""
    def __init__(self):
        self.h = hashlib.sha256()

    def write(self, data):
        self.h.update(data)
        return len(data)

    def flush(self):
        pass


def check_expanded(folder):
    # GitHub upload-artifact, level 0. Preserve original UTC DOS times.
    stream = Stream()
    with zipfile.ZipFile(stream, "w") as archive:
        for name in FILES:
            path = folder / name
            meta = path.lstat()
            require(stat.S_ISREG(meta.st_mode) and meta.st_size <= 745765914, "Invalid release member")
            date = datetime.utcfromtimestamp(meta.st_mtime).timetuple()[:6]
            info = zipfile.ZipInfo(name, date)
            info.create_system = 3
            info.create_version = 45
            info.external_attr = (0o100644 << 16) | 32
            with archive.open(info, "w") as out, path.open("rb") as src:
                shutil.copyfileobj(src, out, 2**20)
    require(stream.h.hexdigest() == ZIP, "Cannot reproduce official ZIP digest. Supply original ZIP.")


def verify(source, scratch):
    sums = source.parent / "SHA256SUMS"
    require(digest(sums) == SUMS and ZIP + "  " + NAME + ".zip" in sums.read_text().splitlines(),
            "Release checksum file mismatch")
    if source.is_dir():
        check_expanded(source)
        folder = source
    else:
        require(digest(source) == ZIP, "Release ZIP mismatch")
        with zipfile.ZipFile(source) as archive:
            require(sorted(archive.namelist()) == FILES, "Unexpected archive layout")
            for name in FILES:
                with archive.open(name) as src, (scratch / name).open("xb") as out:
                    shutil.copyfileobj(src, out)
        folder = scratch
    manifest = NAME + ".sha256"
    expected = sorted(digest(folder / f) + "  " + f for f in FILES if f != manifest)
    require(sorted((folder / manifest).read_text().splitlines()) == expected, "Internal manifest mismatch")
    require(QCOW + "  " + NAME + ".qcow2" in expected, "Unexpected template digest")
    return folder / (NAME + ".qcow2")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path, help="Original ZIP or its expanded directory alongside SHA256SUMS")
    parser.add_argument("--convert", action="store_true", help="Run approved Docker Inc. converter")
    args = parser.parse_args()
    os.umask(0o077)
    images = ROOT / "Images"
    for path in [ROOT, images]:
        path.mkdir(exist_ok=True)
        meta = path.lstat()
        require(stat.S_ISDIR(meta.st_mode) and meta.st_uid == os.getuid()
                and not meta.st_mode & 0o077, "Unsafe storage directory")
    with tempfile.TemporaryDirectory(dir=images) as tmp:
        work = Path(tmp)
        start = time.monotonic()
        template = verify(args.source, work)
        elapsed = time.monotonic() - start
        print("Verified release and all six internal entries in %.3fs" % elapsed, flush=True)
        if not args.convert:
            return
        base = images / "base.raw"
        record = images / "provenance.json"
        require(not base.exists() and not record.exists(), "Already imported. Refusing overwrite.")
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", "-R",
                        '=anchor apple generic and certificate leaf[subject.OU] = "9BNSXJN65R" and identifier "qemu-img"',
                        TOOL], check=True)
        copy = work / "source.qcow2"
        shutil.copyfile(template, copy)
        copy.chmod(0o400)
        require(digest(copy) == QCOW, "Template changed during import")
        with copy.open("rb") as handle:
            magic, version, backing, length = struct.unpack(">4sIQI", handle.read(20))
        require((magic, version, backing, length) == (b"QFI\xfb", 3, 0, 0), "Unexpected backing file")
        env = {"PATH": "/usr/bin:/bin", "HOME": tmp}
        info = json.loads(subprocess.check_output([TOOL, "info", "-f", "qcow2", "--output=json", copy], env=env))
        require(info["virtual-size"] == 8 * 2**30 and "backing-filename" not in info, "Invalid geometry")
        raw = work / "base.raw"
        start = time.monotonic()
        subprocess.run([TOOL, "convert", "-f", "qcow2", "-O", "raw", "-S", "4k", copy, raw],
                       env=env, check=True)
        seconds = time.monotonic() - start
        require(raw.stat().st_size == 8 * 2**30, "Wrong RAW size")
        raw.chmod(0o400)
        provenance = dict(tag="v0.6.0", archive=ZIP, qcow2=QCOW, raw=digest(raw),
                          tool=digest(TOOL), verify_seconds=elapsed, conversion_seconds=seconds,
                          allocated_bytes=raw.stat().st_blocks * 512)
        print(json.dumps(provenance, indent=2))
        os.link(raw, base)
        with record.open("x") as f:
            json.dump(provenance, f, indent=2)


if __name__ == "__main__":
    main()
