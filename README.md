<img src="Assets/SuperagentOS.svg" alt="SuperagentOS" width="82">

# SuperagentOS

*The Agent Operating System for Recursive Intelligence.*

Bring your own intelligence. Give it a better Agent Experience.

Run persistent ARM64 [SuperagentOS](https://github.com/SuperagenticAI/SuperagentOS) machines on Apple Silicon. The native SwiftUI manager uses Apple Virtualization.framework and an integrated SwiftTerm terminal. Each guest gets a private disk, EFI state and SSH identity.

**v0.1.0 development preview.** The offline integration test runs on a disposable, modified clone of the verified v0.6.0 image. The official v0.6.1 Apple image still needs a hardware test. The app is ad-hoc signed for local development.

[Follow the illustrated macOS guide](docs/mac.md) to check image availability, create an offline machine and verify that a Python project survives a restart.

## Build and open

Use an Apple Silicon Mac with Xcode and Swift 6.2 or newer. The deployment target is macOS 14. The first build needs access to the pinned Swift packages.

```sh
scripts/app.sh
open dist/SuperagentOS.app
```

The script renders the icon from the official recursive A, builds the bundle, signs it locally and verifies the virtualization entitlement. Running the bare SwiftPM executable skips those steps. For an optimized local build without the compatibility experiment, run `scripts/app.sh release`. The bundle is in `dist/release/`.

## Create a machine

1. Choose **Create Machine** (⌘N). Give it a name, set CPUs, RAM and disk capacity, and select a network mode. The defaults are 4 CPUs, 4 GiB RAM and a 40 GiB sparse disk when the Mac supports them.
2. Keep **Offline** for a guest with no network adapter. The built-in terminal works over VSOCK. Optional packages and cloud providers generally require internet access. **Online** uses Apple NAT and may reach services on your Mac and LAN. Choose the network mode at creation.
3. Choose **Create & Start**. Progress covers image preparation, first boot, enrollment and SSH authentication. Choose **Connect** when the machine is running. Try `saos space list` and `cd /work` in the guest.
4. Close the terminal to disconnect. The guest keeps running while the app is active. Use **Stop** or **Restart** for a graceful shutdown. Quitting with running machines asks for confirmation and waits for shutdown. After 45 seconds the manager offers **Force Stop…** and cancels a pending quit. Confirming cuts power immediately and cancels any restart. This can lose unsaved work or damage the disk.
5. Use the machine’s **…** menu to rename it. To delete a stopped machine, confirm **Move to Trash**. Its keys and disk remain in Trash until removed there.

For truecolor in the v0.6.0 preview, start the guest multiplexer with `tmux -T RGB`. The default tmux session may reduce colors to its indexed palette.

### Choose an image

The app uses the most recently verified base for new machines. Changing it leaves existing machines alone. Without a cached base the app can request the v0.6.1 files from the official GitHub release when publicly available. The host download is separate from the guest network mode.

For a private validation build, place the following trusted OS team files together, open **Import Image…** (⇧⌘I) and choose the gzip file. The app reads the accompanying checksum file or prompts for it.

- `superagentos-0.6.1-arm64-apple.raw.gz`
- `superagentos-0.6.1-arm64-apple.sha256` with entries for both the archive and the expanded RAW disk

The debug build also offers **Local v0.6.0 preview** on the development Mac when the [Stage 1 base](docs/FEASIBILITY.md) is present. This option checks the exact frozen digest and applies compatibility edits only to a fresh private v0.6.0 clone. The v0.6.1 path leaves the supplied EFI executable intact.

## Local verification

```sh
swift test --disable-automatic-resolution
scripts/build.sh
scripts/test.sh
dist/SuperagentOS.app/Contents/MacOS/SuperagentOS --self-test
```

Run `dist/SuperagentOS.app/Contents/MacOS/SuperagentOS --self-test --test-import` for a separate, nonbooting test. It generates an 8 GiB logical fixture, verifies both digests, checks hole preservation and compares the full original disk prefix after the clone grows to 40 GiB.

The live `--self-test` requires the debug bundle and verified Stage 1 base. It creates an isolated offline VM in a new private temporary directory. It tests enrollment, SSH, terminal resize, clipboard denial, the guide’s persistent Python example, rename, restart, stop and guarded removal. To run the same test against an official Apple template instead, append `--apple-image /path/to/superagentos-0.6.1-arm64-apple.raw.gz` with the matching checksum file beside it. The test never attaches a NIC.

Append `--test-stall` to the live test to exercise shutdown recovery. It simulates an unanswered power request, waits 45 seconds, and calls the actual forced stop API on the disposable VM only. The interactive confirmation dialog requires a manual check.

### Refresh the guide screenshots

Run the following command with the verified Stage 1 base. It renders light and dark SwiftUI views and captures the initial `saos setup` screen from the disposable guest. Only the pinned preview supports the terminal capture.

```sh
dist/SuperagentOS.app/Contents/MacOS/SuperagentOS --self-test --render-layouts --render-setup
```

Review the output in `.build/screenshots/` before copying the welcome, create and manager pairs and `setup.png` into [docs/screenshots](docs/screenshots/). Keep `docs/mac.md` and its `screenshots/` directory together when sharing the guide. The image fragments select the matching theme on GitHub and in Material for MkDocs.

## Storage and project notes

Machine data lives under `~/Library/Application Support/SuperagentOS/`. Replacing or removing the application leaves it intact. Stop machines before backing up their complete directories. Protect backups as sensitive material.

- [Architecture and image contract](docs/ARCHITECTURE.md) · [Security and reporting](SECURITY.md)
- [Feasibility](docs/FEASIBILITY.md) · [Benchmarks](docs/BENCHMARKS.md) · [Stage 1 security evidence](docs/SECURITY.md) · [Historical OS proposal](docs/OS-CHANGES.md)
- [Changelog](CHANGELOG.md) · [Development policy](CONTRIBUTING.md)

Original code is licensed under [Apache 2.0](LICENSE). [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) is pinned to 1.99.6 under the [MIT license](Assets/SwiftTerm-LICENSE.txt). The OS and its packages carry their own notices.
