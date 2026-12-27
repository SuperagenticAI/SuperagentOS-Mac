#!/usr/bin/python3
# SPDX-License-Identifier: Apache-2.0
"""Read-only checks for a stopped clone of the exact v0.6.0 ARM64 image."""
from contextlib import nullcontext
import fcntl
import os
import stat
import struct
import sys
from pathlib import Path
from uuid import UUID

ROOT = Path("/private/tmp/SuperagentOS-Stage1-%d" % os.getuid())
# The verified template's /etc/superagentos directory occupies this ext4 block.
DIRECTORY = 251629568
SUPERBLOCK = 129 * 2**20 + 1024

def require(ok):
    if not ok:
        raise SystemExit("Unexpected template, guest state, or directory layout")

def inspect(path):
    require(stat.S_ISREG(path.lstat().st_mode))
    with path.open("rb") as f:
        f.seek(SUPERBLOCK)
        sb = f.read(1024)
        require(sb[56:58] == b"\x53\xef")
        require(int.from_bytes(sb[58:60], "little") == 1)
        size = int.from_bytes(sb[4:8], "little") * (1024 << int.from_bytes(sb[24:28], "little"))
        mounts = int.from_bytes(sb[52:54], "little")
        f.seek(DIRECTORY)
        data = f.read(4096)
    pos, names = 0, set()
    while pos < len(data):
        inode, length, count, _ = struct.unpack_from("<IHBB", data, pos)
        require(8 + count <= length <= 4096 - pos and length % 4 == 0)
        if inode:
            names.add(data[pos+8:pos+8+count])
        pos += length
    require(b"version" in names)
    return size, mounts, b"first-boot" in names, b"authorized_keys" in names

require(len(sys.argv) == 3 and sys.argv[2] in ("enrolled", "rejected"))
require(inspect(ROOT / "Images/base.raw") == (8453619712, 0, True, False))
directory = ROOT / "Machines" / str(UUID(sys.argv[1])).upper()
with (directory / "run.lock").open("rb") if (directory / "run.lock").exists() else nullcontext() as lock:
    if lock is not None:
        fcntl.flock(lock, fcntl.LOCK_SH | fcntl.LOCK_NB)
    size, count, marker, key = inspect(directory / "disk.raw")
    require(size == 42814386176 and count > 0 and not marker and key == (sys.argv[2] == "enrolled"))
    print("PASS clean ext4, mounts=%d bytes=%d first-boot=%s authorized_keys=%s" % (count, size, marker, key))
