# SuperagentOS · macOS app architecture

The SwiftUI manager owns local machines and SSH terminals. SuperagentOS owns agent execution, spaces, memory, packages and guest administration. There is no privileged helper or always-running service.

## Components

| Source | Responsibility |
| --- | --- |
| [Workspace](../App/Workspace.swift) | Machine selection, cancellable jobs, errors and coordinated application quit |
| [Manager](../App/ManagerView.swift) and [sheets](../App/Sheets.swift) | Machine status, configuration, controls, image selection and progress |
| [Images](../App/Images.swift) | Download, checksum manifest, sparse gzip import and verified cache |
| [Library](../App/Library.swift) | Private files, machine manifests, cloning, per-machine keys and removal |
| [Runtime](../App/Runtime.swift) | One main-actor state machine per VM, console, VSOCK probe and graceful shutdown |
| [Devices](../Sources/Devices.swift) | Virtualization.framework EFI, disk, serial console, entropy, VSOCK and optional NAT |
| [Storage](../Sources/Storage.swift) and [seed](../Sources/Seed.swift) | Filesystem checks, disk locks, host identity and FAT16 enrollment |
| [SSH](../Sources/SSH.swift) and [terminal](../App/Terminal.swift) | One-shot local relay, dedicated Apple OpenSSH client, SwiftTerm and PTY sizing |

## Apple image contract

The OS source at `3644757` supersedes the [Stage 1 candidate patch](OS-CHANGES.md). Its `build/disk.sh` creates a separate 8 GiB ARM64 GPT disk with an Apple EFI loader using `console=hvc0`. Its `seed.sh` accepts an Apple virtual USB seed only on the fresh template path, at `/dev/sda`, with exactly one matching label and `RM=0 RO=1 TRAN=usb SIZE=8388608`. The guest gates the VSOCK socket on enrollment and firewall setup. This version does not take a seed digest on the kernel command line. The Mac checks the seed contents against the generated public key and attaches the disk read-only.

The expected pair is `superagentos-0.6.1-arm64-apple.raw.gz` and `superagentos-0.6.1-arm64-apple.sha256`. The manifest must include one unambiguous SHA-256 each for the archive and the expanded `.raw`. The private build can be imported locally. Automatic download assumes the files will be published directly under the OS repository's GitHub release tag `v0.6.1`. Publication and first boot on that artifact require independent verification.

1. Read the manifest. For downloads use an ephemeral URL session and show transferred bytes. Take a private snapshot of the archive and verify its SHA-256.
2. Inflate one gzip member with zlib. Require its end marker, CRC and complete input consumption. Stop at the 8 GiB bound. Skip zero blocks in 64 KiB slices, then truncate to the exact logical length to preserve trailing holes.
3. Check disk size, GPT signature and expanded SHA-256. Protect the base read-only and atomically update the selected image record. Checksum failures and canceled expansion leave the previous selection intact.
4. APFS-clone the selected base into a staging directory, with a sparse copy fallback. Recheck the entire clone digest, extend its logical capacity, generate a fresh Ed25519 key pair and create the seed. Publish the complete directory by rename. The Apple RAW path leaves the entire original disk prefix untouched. The guest grows its filesystem on first boot.

The frozen v0.6.0 workaround is confined to the Stage 1 command-line tool and a debug-only preview branch guarded by the exact base digest. It never runs for a gzip import. Remove the legacy preview and `Experiment.swift` offsets when the official Apple artifact is validated. The optimized app excludes them.

## Persistence

All paths below are relative to `~/Library/Application Support/SuperagentOS/`. Directories are owner-only. The app checks file ownership, permissions and type before reuse. Manifests use atomic JSON writes. File locks exclude concurrent disk use, and record comparisons catch stale manager state.

| Location | Contents |
| --- | --- |
| `Images/current.json` and `Images/<sha256>.raw` | Selected image metadata and immutable base cache |
| `Machines/<uuid>/machine.json` | Name, resources, mode, OS version, timestamps and provisioning state |
| `disk.raw`, `efi`, `platform` inside each machine | Writable disk, EFI variable store and persistent platform ID |
| `id`, `id.pub`, `known`, `seed.img`, `run.lock` | Dedicated client key pair, pinned host key, first-boot public media and advisory lock |

Allocated disk usage is the filesystem block count times 512. APFS clones can share blocks. The figure does not measure exclusive storage or guest free space. Partial imports are staged privately and cleaned up on ordinary failure and cancellation. After a crash, hidden partial directories may remain. Invalid records are preserved. Changing the default image or updating the app never rewrites a machine.

## Boot and connection

A prepared machine has one opportunity to enroll. Before starting EFI, the app persists `enrolling`. It reads the guest's Ed25519 host key from the attached Virtio console and writes the first pin exclusively. Only a terminal-ready probe over VSOCK port 22 advances the record from `pinned` to `ready`. Subsequent starts attach only the instance disk and require the original pin. An interrupted enrollment without the pin requires a new clone. A failed probe with a saved pin can be retried without a seed.

The host opens a VSOCK connection to that VM and bridges it to one SSH client through a fresh owner-only Unix socket directory. The app supplies a minimal environment and ignores SSH configuration, personal identities, agents, keychain, forwarding and password authentication. There is no IP management fallback. Closing a terminal ends that session while the VM remains active. Restart waits for the guest stop callback. The app requests clean shutdown on confirmed quit and cancels quit if shutdown stalls.

The terminal uses the plain SwiftTerm view and a separate PTY process. It passes `TERM=xterm-256color` and `COLORTERM=truecolor` to the guest shell. Grid changes update the PTY size. The app denies OSC 52 reads and writes and Kitty clipboard permissions, suppresses host link actions and ignores guest title, directory and iTerm callbacks. Copy on selection is off. Explicit manual copy and paste remain user actions.

## Validation scope

The [debug test](../App/SelfTest.swift) runs in an isolated temporary library. The [full-size import fixture](../App/ImportFixture.swift) exercises storage without a guest. Terminal coverage includes input, the color environment, remote PTY resize and split OSC 52 sequences. The actual v0.6.1 boot, public download, individual third-party terminal programs, end-to-end GUI actions and the full macOS deployment range still require testing. Stage 1 includes one measured NAT run. Stage 2 automated tests are offline.
