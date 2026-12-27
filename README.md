<img src="Assets/SuperagentOS.svg" alt="SuperagentOS" width="82">

# SuperagentOS

*The Agent Operating System for Recursive Intelligence.*

Bring your own intelligence. Give it a better Agent Experience.

*The Mac app is in [alpha](#state-of-the-app).*

Run persistent ARM64 [SuperagentOS](https://github.com/SuperagenticAI/SuperagentOS) machines on Apple Silicon. The native SwiftUI manager uses Apple Virtualization.framework and an integrated SwiftTerm terminal. Each guest gets a private disk, EFI state and SSH identity.

[Watch Launch Film (0:56)](https://www.youtube.com/watch?v=ytpyPU6Zjn8) · [Download for Mac](https://github.com/SuperagenticAI/SuperagentOS-Mac/releases/latest) · [macOS guide](docs/mac.md)

[![Watch the official SuperagentOS launch film on YouTube](https://img.youtube.com/vi/ytpyPU6Zjn8/maxresdefault.jpg)](https://www.youtube.com/watch?v=ytpyPU6Zjn8)

**Mac app v0.1.0 · SuperagentOS v0.6.1.** Choose **Create Machine** and **Create & Start**. The Mac automatically downloads the [official Apple ARM64 image](https://github.com/SuperagenticAI/SuperagentOS/releases/tag/v0.6.1) and checksums without a GitHub account. It verifies the archive and expanded disk, then boots the guest with networking off by default.

On an M4 Max, an offline guest reached authenticated VSOCK SSH in **3.94 s on first boot** and **3.02 s on restart** from VM start. A full restart including shutdown took **3.98 s**. These [measurements](docs/BENCHMARKS.md) exclude download and disk preparation.

[Follow the illustrated macOS guide](docs/mac.md) to create an offline machine and verify that a Python project survives a restart.

## Install on Apple silicon

Use macOS 14 or later. For a packaged build, get the DMG and matching checksum from [Mac releases](https://github.com/SuperagenticAI/SuperagentOS-Mac/releases). Run the following in the download folder, then drag **SuperagentOS** to **Applications** and eject the disk image.

```sh
shasum -a 256 -c SuperagentOS-0.1.0-arm64.dmg.sha256 && open SuperagentOS-0.1.0-arm64.dmg
```

## Build and open

Use an Apple Silicon Mac with Xcode and Swift 6.2 or newer. The deployment target is macOS 14. The first build needs access to the pinned Swift packages.

```sh
scripts/app.sh
open dist/SuperagentOS.app
```

The script renders the icon from the official recursive A, builds the bundle, signs it locally and verifies the virtualization entitlement. Running the bare SwiftPM executable skips those steps. For an optimized local build without the debug test harness, run `scripts/app.sh release`. The bundle is in `dist/release/`.

To package that build, run `scripts/package.sh`. It uses local ad-hoc signing unless you set `DEVELOPER_ID_APPLICATION` to a Developer ID Application certificate fingerprint. Packaging leaves notarization and publication to the release manager. After stapling a notarization ticket, regenerate the DMG checksum in `dist/release/` before distributing the files.

## Create a machine

1. Choose **Create Machine** (⌘N). Give it a name, set CPUs, RAM and disk capacity, and select a network mode. The defaults are 4 CPUs, 4 GiB RAM and a 40 GiB sparse disk when the Mac supports them.
2. Keep **Offline** for a guest with no network adapter. The built-in terminal works over VSOCK. Optional packages and cloud providers generally require internet access. **Online** uses Apple NAT and may reach services on your Mac and LAN. Choose the network mode at creation.
3. Choose **Create & Start**. Progress covers image preparation, first boot, enrollment and SSH authentication. Choose **Connect** when the machine is running. Try `saos space list` and `cd /work` in the guest.
4. Close the terminal to disconnect. The guest keeps running while the app is active. Use **Stop** or **Restart** for a graceful shutdown. Quitting with running machines asks for confirmation and waits for shutdown. After 45 seconds the manager offers **Force Stop…** and cancels a pending quit. Confirming cuts power immediately and cancels any restart. This can lose unsaved work or damage the disk.
5. Use the machine’s **…** menu to rename it. To delete a stopped machine, confirm **Move to Trash**. Its keys and disk remain in Trash until removed there.

For truecolor, start the guest multiplexer with `tmux -T RGB`. The default tmux session may reduce colors to its indexed palette.

### Choose an image

The app reuses the most recently verified compatible base. Changing it leaves existing machines alone. The first automatic download needs internet access on the Mac. The guest can stay offline. To fetch the image in advance, choose **Import Image…** (⇧⌘I) and **Download**.

For a local import, place these two files in the same directory, open **Import Image…** and choose the gzip file. The app reads the accompanying checksum file or prompts for it.

- `superagentos-0.6.1-arm64-apple.raw.gz`
- `superagentos-0.6.1-arm64-apple.sha256` with entries for both the archive and the expanded RAW disk

Automatic downloads must match the two SHA-256 values pinned in the app. The importer expands the 8 GiB RAW disk sparsely and leaves the supplied EFI executable intact. Local imports trust the selected manifest, so obtain both files from a trusted source.

## Local verification

```sh
swift test --disable-automatic-resolution
scripts/build.sh
scripts/test.sh
scripts/app.sh debug
dist/SuperagentOS.app/Contents/MacOS/SuperagentOS --self-test --official
```

Run `dist/SuperagentOS.app/Contents/MacOS/SuperagentOS --self-test --test-import` for a separate, nonbooting test. It generates an 8 GiB logical fixture, verifies both digests, checks hole preservation and compares the full original disk prefix after the clone grows to 40 GiB.

The live test requires the debug bundle. With `--official` it starts with an empty temporary library, downloads the public image and checks sparse allocation and EFI partition integrity. It tests enrollment, SSH, terminal resize, clipboard denial, the guide’s persistent Python example, rename, restart, stop and guarded removal. To use local files instead, replace `--official` with `--apple-image /path/to/superagentos-0.6.1-arm64-apple.raw.gz` and keep the matching checksum file beside it. The guest never has a NIC.

Append `--test-stall` to the live test to exercise shutdown recovery. It simulates an unanswered power request, waits 45 seconds, and calls the actual forced stop API on the disposable VM only. The interactive confirmation dialog requires a manual check.

### Refresh the guide screenshots

The following command renders light and dark SwiftUI views and captures the initial `saos setup` screen from the disposable guest. Terminal capture requires the pinned public image.

```sh
dist/SuperagentOS.app/Contents/MacOS/SuperagentOS --self-test --official --render-layouts --render-setup
```

Review the output in `.build/screenshots/` before copying the welcome, create and manager pairs and `setup.png` into [docs/screenshots](docs/screenshots/). Keep `docs/mac.md` and its `screenshots/` directory together when sharing the guide. The image fragments select the matching theme on GitHub and in Material for MkDocs.

## Storage and project notes

Machine data lives under `~/Library/Application Support/SuperagentOS/`. Replacing or removing the application leaves it intact. Stop machines before backing up their complete directories. Protect backups as sensitive material.

- [Architecture and image contract](docs/ARCHITECTURE.md) · [Security and reporting](SECURITY.md)
- [Feasibility](docs/FEASIBILITY.md) · [Benchmarks](docs/BENCHMARKS.md) · [Stage 1 security evidence](docs/SECURITY.md) · [Historical OS proposal](docs/OS-CHANGES.md)
- [Changelog](CHANGELOG.md) · [Development policy](CONTRIBUTING.md)

Original code is licensed under [Apache 2.0](LICENSE). [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) is pinned to 1.99.6 under the [MIT license](Assets/SwiftTerm-LICENSE.txt). The OS and its packages carry their own notices.

## State of the App

The Mac app is in alpha. You can create persistent machines, connect offline and resume work after a restart. For now, use it for development and testing. Before upgrading, stop your machines and [back up their data](#storage-and-project-notes).
