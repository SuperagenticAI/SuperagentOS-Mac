---
title: macOS on Apple silicon
description: Install SuperagentOS v0.2.0 on Apple silicon, create an offline v0.6.1 Linux machine and run commands from Mac Terminal with saos-mac.
---

# Run SuperagentOS on Apple silicon

The [native macOS app](https://github.com/SuperagenticAI/SuperagentOS-Mac)
runs an ARM64 Linux guest on your Mac using Apple’s Virtualization framework.
Each machine has its own disk and SSH identity. You can use the integrated
terminal to run code offline and keep projects in `/work` across restarts.

**[Mac app v0.2.0](https://github.com/SuperagenticAI/SuperagentOS-Mac/releases/tag/v0.2.0) · Build 2 · Alpha · Guest OS v0.6.1**

Choose **Create Machine** and **Create & Start**. On a new installation the
Mac downloads the [official v0.6.1 Apple image](https://github.com/SuperagenticAI/SuperagentOS/releases/tag/v0.6.1)
and its checksum file automatically. You need an internet connection on
the Mac for this step. No GitHub account is required. Leave **Offline**
selected to keep the guest disconnected throughout.

![A running ARM64 machine with Connect, Restart and Stop controls and no network adapter](screenshots/manager-light.png#gh-light-mode-only)
![A running ARM64 machine with Connect, Restart and Stop controls and no network adapter](screenshots/manager-dark.png#gh-dark-mode-only)

On an M4 Max with four virtual CPUs, 4 GiB of RAM and a 40 GiB disk,
authenticated SSH over VSOCK was ready in **3.94 s on first boot** and
**3.02 s on restart**. Both timings start when the Mac starts the VM and
exclude downloading, verifying and preparing the disk. The full restart
including shutdown took **3.98 s**. See the
[hardware test](https://github.com/SuperagenticAI/SuperagentOS-Mac/blob/main/docs/BENCHMARKS.md).

## Install the app

Use an Apple silicon Mac running macOS 14 or later. If you are upgrading,
stop your machines, back up important machine directories and quit the app
before replacing it.

Download the [Apple-notarized DMG](https://github.com/SuperagenticAI/SuperagentOS-Mac/releases/download/v0.2.0/SuperagentOS-0.2.0-arm64.dmg)
and its [SHA-256 checksum](https://github.com/SuperagenticAI/SuperagentOS-Mac/releases/download/v0.2.0/SuperagentOS-0.2.0-arm64.dmg.sha256)
into the same folder. Open Terminal in that folder and run the following command.

```sh
shasum -a 256 -c SuperagentOS-0.2.0-arm64.dmg.sha256
```

After the check prints `OK`, open the DMG, drag **SuperagentOS** into
**Applications**, eject the DMG and open the app. The Mac app includes
the [`saos-mac` CLI](#run-commands-from-mac-terminal). The Linux disk is
a separate download.

### Build from source

To build locally, use Xcode with Swift 6.2 or later. The first build
downloads pinned Swift packages. Run these commands in Terminal on the Mac.

```sh
git clone https://github.com/SuperagenticAI/SuperagentOS-Mac.git
cd SuperagentOS-Mac
scripts/app.sh
open dist/SuperagentOS.app
```

The build script creates the app bundle, signs it locally and verifies the
`com.apple.security.virtualization` entitlement. You should see **Create
Machine** and **Import Image…** on first launch.

![The first launch screen with Create Machine and Import Image](screenshots/welcome-light.png#gh-light-mode-only)
![The first launch screen with Create Machine and Import Image](screenshots/welcome-dark.png#gh-dark-mode-only)

## Automatic download and local import

The first **Create & Start** fetches the two files below. To download them
in advance, choose **Import Image…** (⇧⌘I) and **Download**. The app checks
the published manifest against both SHA-256 values embedded in the app.
Once the base is cached, new machines can start without a download.

| File | Purpose |
| --- | --- |
| `superagentos-0.6.1-arm64-apple.raw.gz` | Compressed ARM64 disk with the Apple-compatible EFI bootloader |
| `superagentos-0.6.1-arm64-apple.sha256` | SHA-256 values for both the compressed file and the expanded `.raw` |

To prepare a Mac without internet access, transfer both files from the
[v0.6.1 release](https://github.com/SuperagenticAI/SuperagentOS/releases/tag/v0.6.1)
in the same folder. The Linux QCOW2 disk and installer ISO are incompatible
with the Mac importer.

1. Choose **Import Image…** (⇧⌘I), or select **OS Image** in the sidebar.
2. Click **Choose Image…** and select the `.raw.gz` file. If the app cannot find the matching manifest, use **Choose Checksums…**.
3. Select **Verify & Import**. Watch the archive check, expansion and disk verification finish before creating a machine.

The app verifies the archive before expanding it, skips zero-filled blocks
and checks the 8 GiB disk size, GPT header and expanded SHA-256 digest.
It caches the verified base read-only and leaves the supplied EFI executable
intact. Changing the selected image affects future machines only.

Local imports use the checksum file you select. Obtain both files from a
trusted source. Someone who replaces both can supply matching checksums.

## Create a machine

Choose **Create Machine** (⌘N) and give the machine a unique name.
Start with **4 virtual CPUs**, **4 GiB of memory** and **40 GiB of disk**
if your Mac supports them. Disk capacity limits the size visible to Linux.
The host allocates storage as the guest writes data.

![Create Machine with four CPUs, 4 GiB of memory, a 40 GiB disk and Offline selected](screenshots/create-light.png#gh-light-mode-only)
![Create Machine with four CPUs, 4 GiB of memory, a 40 GiB disk and Offline selected](screenshots/create-dark.png#gh-dark-mode-only)

Choose the network mode at creation. The setting applies to the guest.
An image download by the Mac uses the Mac’s connection.

| Mode | Guest access | Typical use |
| --- | --- | --- |
| **Offline** (default) | No virtual network adapter. The integrated terminal still works. | Local scripts, tests and existing tools |
| **Online · NAT** | Apple NAT allows outbound traffic. The guest may reach services on your Mac and LAN. | Package downloads and remote model providers |

Select **Create & Start**. The app clones the disk, creates a dedicated
Ed25519 key pair and starts EFI. On first boot Linux expands the filesystem
and enrolls the public key. When the machine shows **Running**, select
**Connect**.

## Verify that your work survives a restart

Run these commands in the **guest terminal** on a fresh machine. They
create an Agent Space and a small Python program. No package installation
or model account is required.

```sh
saos space create demo && printf 'print(sum(range(101)))\n' > /work/demo/total.py
python3 /work/demo/total.py
```

Expect `5050`. Choose **Restart** in the manager, wait for **Running** and
select **Connect** again. Run only the following command.

```sh
python3 /work/demo/total.py
```

A second `5050` confirms that the file survived the restart. Use
`saos space list` to find your projects.

## Run commands from Mac Terminal

Keep **SuperagentOS** open with **Local control** enabled in the sidebar.
Run these commands in **Terminal on your Mac**. The first line adds the
bundled CLI to the current shell session.

```sh
export PATH="/Applications/SuperagentOS.app/Contents/MacOS:$PATH"
saos-mac ping
saos-mac list
```

`ping` reports the app version, OS version and `saos-control/v1` protocol.
Copy the `id` from `list` for the machine you used above. Substitute it for
`REPLACE_WITH_MACHINE_ID` in the next example.

```sh
machine="REPLACE_WITH_MACHINE_ID"
saos-mac status "$machine"
saos-mac start "$machine"
saos-mac exec "$machine" -- saos info
saos-mac exec "$machine" --space demo --timeout 30 -- python3 total.py
```

The last command runs in `/work/demo` and prints `5050` on your Mac.
The app uses SSH over VSOCK, so the guest can stay offline. To shut it
down when you finish, run `saos-mac stop "$machine"`.

### Local control and SuperQode

**Local control is on by default.** Processes running under your Mac
account can run guest commands, read project data and request disposable
machines with NAT. Turn it off in the sidebar to close the socket, cancel
active requests and clean up disposable machines. Your persistent machines
remain available in the app.

SuperQode can use the private socket at
`~/Library/Application Support/SuperagentOS/control.sock`. To use the CLI
instead, launch SuperQode with `SAOS_TRANSPORT=saos-mac` and `saos-mac` on
its `PATH`. The [control protocol](https://github.com/SuperagenticAI/SuperagentOS-Mac/blob/main/docs/ARCHITECTURE.md#private-local-control)
can transfer project snapshots and return Git diffs without sharing a Mac folder.

## Work in the terminal

Run `saos setup` to review optional tools. At the first prompt, type `skip`
to leave without changes. Downloading packages requires network access.
See [Set up Agent Space](https://superagenticai.github.io/SuperagentOS/onboarding/)
for the installation and sign-in steps.

![The integrated SwiftTerm terminal showing saos setup with all optional clients unchecked](screenshots/setup.png)

Closing the terminal disconnects SSH and leaves the VM running. To keep a
shell session across disconnects, start `tmux -T RGB new -s demo`. Detach
with **Ctrl+B**, then **D**. After reconnecting, run
`tmux -T RGB attach -t demo`. Restarting Linux ends the session but keeps
the files. The `-T RGB` option enables 24-bit color in tmux.

## How the connection works

The app attaches an 8 MiB read-only FAT16 disk labeled `SAOS_SEED` on first
boot. It contains only the machine’s public key. The guest reports its SSH
host key over the private Virtio console. The app saves that identity and
verifies it on subsequent connections.

SSH travels over a virtual socket (VSOCK) to guest port 22. The app opens
no listening TCP port on the Mac. It disables SSH agent forwarding, host
directory sharing and guest clipboard requests, including OSC 52. The
`agent` account can become root inside Linux. Keep Mac credentials and
private signing keys outside the guest.

## Manage disks and recover from errors

The app stores data under `~/Library/Application Support/SuperagentOS/`.
`Images/` holds verified bases. Each `Machines/<uuid>/` directory contains
the writable disk, EFI state, platform identity, SSH keys and machine record.
**Stop** the machine before backing up its entire directory. Protect the
backup as carefully as a private key.

Use the **…** menu to rename a machine. To remove one, stop it, choose
**Delete Machine…** and confirm **Move to Trash**. Removing the Mac app
leaves machine data in place.

| Symptom | What to do |
| --- | --- |
| Terminal cannot find `saos-mac` | Confirm v0.2.0 is in Applications and repeat the [PATH command](#run-commands-from-mac-terminal) in the current shell. |
| `saos-mac ping` cannot connect | Open SuperagentOS under the same Mac account and check **Local control** in the sidebar. |
| The download fails | Check internet access on the Mac. Retry **Download** or import the official pair locally. The guest can remain offline. |
| SHA-256 verification fails | Discard the suspect download. If the published values differ from those pinned by the app, stop and check for a release advisory. |
| First boot ends without a trusted host key | Keep the failed disk for inspection. Create a new machine from a verified template. Enrollment is one-time. |
| A saved host key changes | Stop the machine and investigate the disk and identity. Preserve the original pin. |
| Shutdown stalls | After 45 seconds, keep waiting or confirm **Force Stop…**. Cutting power can lose unsaved work or damage the disk. |

For implementation details, see the [Mac architecture](https://github.com/SuperagenticAI/SuperagentOS-Mac/blob/main/docs/ARCHITECTURE.md)
and [security notes](https://github.com/SuperagenticAI/SuperagentOS-Mac/blob/main/SECURITY.md).
