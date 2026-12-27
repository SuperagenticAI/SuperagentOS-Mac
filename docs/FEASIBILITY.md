# SuperagentOS for Mac · Stage 1 decision

**27 December 2026 · Proceed to OS compatibility review. Hold Stage 2 for approval.**

The M4 Max booted the real SuperagentOS v0.6.0 ARM64 guest via Apple EFI. Independent modified clones authenticated over VSOCK without an IP adapter, grew their root filesystem, executed `saos`, persisted a project across two full restarts and shut down cleanly. One separately approved NAT trial also passed. The frozen image **fails unattended enrollment** on this host. A Mac-specific console setting and a narrowly scoped seed policy were necessary. The built executable is a headless feasibility harness that exits after testing. No SwiftUI app, installer or distribution package was built.

## Environment and design

* Mac16,6, Apple M4 Max, 16 cores, 128 GiB unified memory, APFS, macOS 27.0 (26A428). Xcode 27.1 (27A9275), Swift 6.4, macOS SDK 27.0. Compiled for arm64 macOS 14.0. Runtime coverage is limited to this Mac on 27.0.
* Four virtual CPUs, 4 GiB RAM, 40 GiB sparse RAW instance, EFI with a per-machine variable store and platform ID, Virtio block with serial `SAOS-INSTANCE`, entropy, Virtio serial output, an image-backed USB seed at creation and Virtio sockets. No adapter by default. Native Apple NAT requires an explicit flag.
* macOS SDK headers place EFI and static USB mass storage at 13.0, the block identifier at 12.3, and the basic serial, socket and NAT APIs at 11.0. The implementation avoids the 15.0 USB hot-plug API. It omits the seed on the next start. The [disk attachment](https://developer.apple.com/documentation/virtualization/vzdiskimagestoragedeviceattachment) uses RAW for the target deployment range.
* The base came from [v0.6.0](https://github.com/SuperagenticAI/SuperagentOS/releases/tag/v0.6.0), tag commit `9164faddeae1da4b20d9055f873d030cc5bb17d7`. The installed kernel identified itself as `6.12.122+deb13-arm64`. The Debian 13 systemd generator provided SSH on VSOCK 22 without any additional guest bridge.
* The build uses local ad-hoc signing. The restricted command sandbox reported VZ support unavailable. The same signed binary ran with normal host virtualization access, passed `VZVirtualMachine.isSupported` and validated the configuration. No host security setting changed.

## Acceptance matrix

Stock means the original disk contents on an enlarged writable clone. The Modified column describes the successful compatibility experiment unless the row explicitly refers to another trial. A blocked stock cell means enrollment prevented that test. See the [guest diff](OS-CHANGES.md), [measurements](BENCHMARKS.md) and [security boundaries](SECURITY.md).

| Criterion | Stock | Modified | Evidence |
| --- | --- | --- | --- |
| Real SuperagentOS ARM64 kernel boots | PASS | PASS | Stock ext4 mount, expansion and marker consumption. Guest `uname` and version checked on modified disk. |
| EFI boot | PASS | PASS | Only VZ EFI was configured. Authenticated guest confirmed /sys/firmware/efi. |
| One-time public-key enrollment | FAIL | PASS | Console-only trial isolated RM=0 refusal. Digest-bound read-only seed succeeded and marker was absent afterward. |
| Root disk expansion | PASS | PASS | Stopped ext4 grew from 8,453,619,712 to 42,814,386,176 bytes. Authenticated /work total 39.14 GiB. |
| SSH authentication | BLOCKED | PASS | Dedicated Ed25519 key, guest sudo and writable /work verified. |
| Guest identity pinned | BLOCKED | PASS | Console key saved exclusively and matched on restarts. |
| Changed host identity rejected | BLOCKED | PASS | OpenSSH rejected a deliberately incorrect alternate known-hosts entry. Local test also rejected a changed console key. |
| saos commands | BLOCKED | PASS | `saos info` and `saos space create macproof` succeeded. |
| Agent Space created | BLOCKED | PASS | New /work/macproof on each independent disk. |
| Test project survives two restarts | BLOCKED | PASS | The saved machine-specific file and Python result 5050 persisted with three unique boot IDs. |
| Clean shutdown | PASS | PASS | VZ guest-stop callback and clean ext4 state. |
| Two independent machines | BLOCKED | PASS | Different disks, platform IDs, EFI stores, seeds, operator and host public keys, and guest machine IDs. |
| Online networking | UNTESTED | PASS | One fresh NAT clone verified route, DNS and HTTPS. |
| Offline management | BLOCKED | PASS | SSH via VSOCK 22, no NIC and no DHCP lookup. |
| Offline network isolation | BLOCKED | PASS | Guest root saw only loopback and failed IPv4 and IPv6 probes. Scope limited to the tested paths. |
| Failed provisioning recovery | BLOCKED | PASS | Wrong digest consumed the opportunity without installing a key. New clone succeeded. No marker reopened. |
| No personal Mac files or credentials shared | PASS | PASS | Device configuration, public-only seed, dedicated credentials, restricted SSH environment, no host mounts. |

Stock produced 638 console bytes without a usable host key before the controlled shutdown. The console-only clone proved that Linux rejected the seed. The successful clone combined `console=hvc0` with a host-pinned digest of the complete read-only seed. No existing guest identity was replaced.

## Reproduction on this development Mac

Run from the Mac repository in an ordinary local terminal with Xcode available. The verification-only invocation takes either the extracted directory with original timestamps or the original ZIP. Its parent must contain SHA256SUMS. No downloads are needed on this Mac.

```sh
scripts/build.sh
scripts/test.sh
.build/saos-mac check
/usr/bin/python3 scripts/prepare.py "$HOME/oss/as/superagentos-0"
```

The approved conversion has already run here. Only on a new development store, with the reviewed converter available and authorized, add `--convert` to that verification command. It refuses to overwrite an import. The program verifies the RAW digest again before cloning. State is in `/private/tmp/SuperagentOS-Stage1-$(id -u)/`. This temporary location is for disposable work only.

Each command below creates a separate fresh clone. The first three controls should return exit 2 after a guest shutdown. Check the reported reason and the stopped disk, since exit 2 alone cannot establish the reason for failure.

```sh
.build/saos-mac stock
.build/saos-mac hvc
.build/saos-mac badseed
.build/saos-mac compat
```

Record the UUID printed by each run. With `FIRST` set to the successful offline UUID, repeat the checks without seed media. Set `SECOND` to the next fresh successful UUID and `BAD` to the rejected seed trial.

```sh
.build/saos-mac resume "$FIRST"
.build/saos-mac resume "$FIRST"
.build/saos-mac compat
/usr/bin/python3 Tests/compare.py "$FIRST" "$SECOND"
/usr/bin/python3 Tests/inspect_disk.py "$FIRST" enrolled
/usr/bin/python3 Tests/inspect_disk.py "$BAD" rejected
```

For the retained session the final offline machine was `FC25A965-C230-4969-804A-6E206FC6ADE1`, the comparison machine was `544C06CC-410D-4FE9-9E7B-EA4EE2BAE887`, and the negative control was `DAA77ACA-CA5C-44AB-9B9F-C0B9A55F849C`. Inspection uses a read-only, version-specific ext4 directory layout. Inspect only stopped disks. The successful probe records a hash of the guest machine ID, boot IDs, kernel and capacity in the private machine directory.

The single NAT run used `.build/saos-mac compat --online`. That allowance is consumed. The offline sequence does not invoke it. Control-C requests a graceful shutdown. A guest that ignores shutdown requires investigation. Disks are never automatically discarded.

## Provenance

The supplied expanded files reproduced the exact release ZIP SHA-256 in memory using the original member order, UTC timestamps, attributes and data descriptors. All six internal entries passed. The checksum list matched GitHub's asset digest. The QCOW2 digest also appeared in the matching ARM64 job log. After testing, both the release members and the read-only base digest were rechecked.

| Object | SHA-256 |
| --- | --- |
| SHA256SUMS | `db73806dfd1e95d26fb79527dc24d1a7dde744424695e75bd4e4729e8d24ec79` |
| superagentos-0.6.0-arm64.zip | `b82f66cd6e168bd4cc26c81533f7cc27af7a1b69dc0b8b02de5b73ed18f8175d` |
| QCOW2 | `dfc354a36a128262b052504399e160e1a2bae41c8a20e49a3c57703b35c63bea` |
| Converted 8 GiB RAW | `ea21e524400741ee2590b1a90e3f7fe31d66ae275df3c52c4e76c02bf9e3cea2` |
| Docker Inc. qemu-img executable | `60230f62fed226227fb76896d11da8130a50101713a4a8f8fd332b0202190b86` |

## Decision

Native execution is feasible. Review the proposed Apple image contract with the OS team before any release build. Ship a verified RAW artifact and retire the prototype's fixed offsets and converter. Revalidate the actual artifact and deployment range. Stage 2 needs separate approval. No remote build, push, workflow change or publication was made.
