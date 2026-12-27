# Mac hardware validation

## SuperagentOS v0.6.1 on Apple silicon

The test machine was an M4 Max running macOS 27.0. The disposable guest had four vCPUs, 4 GiB of RAM, a 40 GiB sparse disk and no network adapter. A temporary probe recorded monotonic timestamps around the app's VM start and authenticated VSOCK SSH readiness check on the unmodified Apple image. These are individual observations. They exclude downloading, verifying and cloning the template.

| Start event | End event | Elapsed |
| --- | --- | ---: |
| First VM start, enrollment media attached | Authenticated SSH with writable `/work` | 3.943089 s |
| VM start after shutdown, no enrollment media | Authenticated SSH with writable `/work` | 3.022795 s |
| Restart request, including graceful shutdown | Authenticated SSH with writable `/work` | 3.976012 s |

On both boots, `saos info` identified SuperagentOS 0.6.1. The guest had only the loopback interface. The VSOCK SSH socket was active, no systemd units had failed, and neither boot journal contained an ordering cycle. The 40 GiB disk provided 39.14 GiB of ext4 capacity for `/work`. The Agent Space example returned `5050` on both boots.

The separate `--self-test --official` run downloaded the public v0.6.1 archive and manifest into an empty library. Both release digests matched. The 8,589,934,592-byte base occupied 884,129,792 bytes on APFS. After a restart and clean shutdown, the complete EFI system partition matched the verified base byte for byte. See the [test commands](../README.md#local-verification).

## Historical Stage 1 measurements for v0.6.0

Measured locally on 27 December 2026 on a Mac16,6, M4 Max, 16 cores, 128 GiB RAM, macOS 27.0 (26A428), APFS. Each machine used four vCPUs, 4 GiB RAM and a 40 GiB sparse disk. Swift 6.4 built a development binary without optimization. This is a small feasibility sample, with no control for filesystem caching or other host work.

### Release and storage

| Operation or artifact | Measured result |
| --- | ---: |
| Official ARM64 ZIP, GitHub asset 949184793 | 745,765,914 bytes |
| Download time | Unmeasured, user supplied extracted files |
| Verify SHA256SUMS, reproduce ZIP hash and verify six internal members | 0.525 s |
| Compressed QCOW2 | 341,245,952 bytes |
| QCOW2 to sparse RAW conversion | 0.356 s |
| Read-only base logical / allocated | 8,589,934,592 / 745,390,080 bytes |
| Full Swift RAW digest before creating final offline machine | 3.155 s |
| APFS clone call, two earlier offline machines and final offline machine | 0.127 / 0.127 / 0.139 ms |
| Enlarged clone logical / initially allocated | 42,949,672,960 / 745,390,080 bytes |
| Final offline disk allocated after three boots | 754,520,064 bytes |
| ext4 superblock size after growth | 42,814,386,176 bytes |
| Total filesystem capacity at /work | 42,026,078,208 bytes (39.14 GiB) |

Verification and conversion used monotonic time in [prepare.py](../scripts/prepare.py). Conversion measures the converter process only, excluding source copying, signature verification, metadata inspection and hashing. Clone timing covers `clonefile` only. Allocation is `st_blocks × 512` per file. APFS may share those blocks across clones. Summing those numbers overstates exclusive use. The filesystem total comes from `shutil.disk_usage('/work').total`, distinct from free space. A separate fallback test preserved a sparse hole and verified file contents in a 64 MiB plus one-byte fixture. APFS allocated the full initial 8 MiB fixture after closing it.

### Native guest timings in seconds

| Trial | First console bytes | Linux init | Console pin | SSH ready | Clean stop | Guest CPU | Guest RAM in bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Final offline clone, fresh | 0.749 | 0.777 | 2.957 | 3.059 | 0.934 | 0.10% | 294,047,744 |
| Same machine, restart 1 | 0.548 | 0.578 | 2.089 | 2.182 | 0.991 | 0.15% | 251,949,056 |
| Same machine, restart 2 | 0.564 | 0.594 | 2.114 | 2.234 | 0.956 | 0.20% | 248,336,384 |
| Independent offline clone, fresh | 0.736 | 0.767 | 2.934 | 3.034 | 0.933 | 0.20% | 272,834,560 |
| Single approved NAT clone, fresh | 0.742 | 0.767 | 2.982 | 3.050 | 1.094 | 0.00% | 300,388,352 |

Every row used a modified clone. The independent and NAT trials predate restoration of the ordinary removable-media branch in the review patch. All five used the same Apple media constraints and pinned VSOCK SSH. A previous offline machine returned 3.057, 2.199 and 2.171 s to SSH across its three boots.

* The monotonic clock starts immediately before `VZVirtualMachine.start`. The startup callback for the final clone fired at 0.073 s. Linux init means the observed `Run /init as init process` line. The SuperagentOS 0.6.0 banner arrived at 1.029 s, operator enrollment at 2.934 s. Boot-to-ready includes the first successful pinned SSH command verifying EFI, aarch64, writable /work and guest sudo. It excludes import, RAW hashing, cloning, key creation and configuration. This is **not** application launch-to-ready time.
* Restart is a full start of the same powered-off VM without the seed. Stop timing runs from the VZ stop request to the guest-stop callback. The final fresh trial requested shutdown at 10.391 s after negative authentication, filesystem, network and Agent Space checks and idle sampling.
* Guest CPU uses two /proc/stat aggregate samples five seconds apart after a two-second settle. Idle plus I/O wait are excluded from busy ticks. Values are percentages of all four vCPUs rounded to 0.01%. A zero sample does not imply zero overhead. Guest RAM is MemTotal minus MemAvailable at the second sample. This is a short post-boot observation with a live SSH session.
* A single macOS `ps` sample during the earlier first restart reported the VZ worker at 660,496 KiB RSS and the launcher at 20,752 KiB, both at 0.0% CPU. RSS does not measure total VM footprint. No sustained host idle or memory-pressure benchmark was run.

### Controls

Stock stopped cleanly in 0.942 s after an observation window of 24.651 s. The console-only trial explicitly refused the seed at 2.926 s. The final wrong-digest trial rejected it at 2.913 s and stopped cleanly in 0.915 s. None reached authenticated SSH.
