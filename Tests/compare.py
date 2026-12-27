#!/usr/bin/python3
# SPDX-License-Identifier: Apache-2.0
"""Compare two offline VM runs without displaying any keys or guest identifiers."""
import json
import os
import sys
from pathlib import Path
from uuid import UUID

def check(value, message):
    if not value:
        raise SystemExit(message)

def read(folder):
    data = json.loads((folder / "proof.json").read_text())
    check(not json.loads((folder / "machine.json").read_text())["online"], "Expected offline VM")
    check(len(set(data["boots"])) == len(data["boots"]), "Repeated boot ID")
    check(data["capacity"] > 38 * 2**30, "Disk growth missing")
    return data

check(len(sys.argv) == 3, "Usage: compare.py FIRST_UUID SECOND_UUID")
root = Path("/private/tmp/SuperagentOS-Stage1-%d/Machines" % os.getuid())
a, b = (root / str(UUID(arg)).upper() for arg in sys.argv[1:])
first, second = read(a), read(b)
check(len(first["boots"]) >= 3 and len(second["boots"]) >= 1, "Need two restarts and a second machine")
check(first["machine"] != second["machine"], "Guest machine IDs match")
check(not set(first["boots"]).intersection(second["boots"]), "Boot IDs overlap")
for name in ["disk.raw", "efi", "platform", "id.pub", "known", "seed.img"]:
    check(not (a/name).samefile(b/name), "Shared file " + name)
    if name != "disk.raw":
        check((a/name).read_bytes() != (b/name).read_bytes(), "Duplicated " + name)
print("PASS independent disks, EFI, platform, seeds, operator keys, host pins and guest identities")
