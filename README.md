<p align="center">
  <img src="Assets/SuperagentOS.svg" width="76" alt="">
</p>

<h1 align="center">SuperagentOS</h1>

<p align="center">
  <strong>The Agent Operating System for Recursive Intelligence.</strong>
</p>

<p align="center">
  Run a headless Linux environment for coding agents on your Mac.<br>
  Work offline from the built-in terminal, Mac Terminal or SuperQode. Keep your projects across restarts.
</p>

<p align="center">
  <sub><a href="#state-of-the-app">Mac app v0.2.0 · Alpha</a> &nbsp;·&nbsp; SuperagentOS v0.6.1 &nbsp;·&nbsp; Apple silicon &nbsp;·&nbsp; macOS 14 or later</sub>
</p>

<p align="center">
  <a href="https://github.com/SuperagenticAI/SuperagentOS-Mac/releases/download/v0.2.0/SuperagentOS-0.2.0-arm64.dmg"><strong>Download for Mac</strong></a> &nbsp;·&nbsp;
  <a href="https://www.youtube.com/watch?v=ytpyPU6Zjn8"><strong>▶ Watch Launch Film (0:56)</strong></a> &nbsp;·&nbsp;
  <a href="docs/mac.md">macOS guide</a> &nbsp;·&nbsp;
  <a href="https://superagenticai.github.io/SuperagentOS/">OS documentation</a>
</p>

<p align="center">
  <a href="https://www.youtube.com/watch?v=ytpyPU6Zjn8"><img src="https://img.youtube.com/vi/ytpyPU6Zjn8/maxres1.jpg" width="820" alt="Play the SuperagentOS launch film on YouTube (56 seconds)"></a>
</p>

## Install on Apple silicon

The [v0.2.0 installer](https://github.com/SuperagenticAI/SuperagentOS-Mac/releases/tag/v0.2.0) includes the Mac app and the `saos-mac` CLI. It is signed with Developer ID and notarized by Apple. The app downloads the [v0.6.1 Linux image](https://github.com/SuperagenticAI/SuperagentOS/releases/tag/v0.6.1) separately when you create your first machine.

### Homebrew (installs app + `saos-mac` on `PATH`)

```sh
brew install --cask superagenticai/tap/superagentos
```

### Direct DMG download

1. Download the [DMG](https://github.com/SuperagenticAI/SuperagentOS-Mac/releases/download/v0.2.0/SuperagentOS-0.2.0-arm64.dmg) and its [SHA-256 checksum](https://github.com/SuperagenticAI/SuperagentOS-Mac/releases/download/v0.2.0/SuperagentOS-0.2.0-arm64.dmg.sha256) into the same folder.
2. Open Terminal in that folder. This command opens the disk image if the checksum matches.

   ```sh
   shasum -a 256 -c SuperagentOS-0.2.0-arm64.dmg.sha256 && open SuperagentOS-0.2.0-arm64.dmg
   ```

3. Drag **SuperagentOS** into **Applications**, eject the disk image and open the app.

## Create a machine

1. Choose **Create Machine** (⌘N) and enter a name. Start with **4 virtual CPUs**, **4 GiB of memory** and a **40 GiB sparse disk** if your Mac supports them.
2. Leave **Offline** selected and choose **Create & Start**. Your Mac needs internet access for the first download. The guest stays offline throughout. No GitHub account is required.
3. When the machine shows **Running**, choose **Connect** to open the integrated terminal.

| Machine manager | Guest terminal |
| :---: | :---: |
| <picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/manager-dark.png"><img src="docs/screenshots/manager-light.png" alt="Running ARM64 machine with no network adapter and a Connect button"></picture> | ![The saos setup menu in the integrated terminal](docs/screenshots/setup.png) |

### Try a persistent Agent Space

Create a workspace in `/work` and run a small Python program in the guest terminal. This example works offline without a model account.

```sh
saos space create demo && printf 'print(sum(range(101)))\n' > /work/demo/total.py
python3 /work/demo/total.py
```

The program prints **5050**. Choose **Restart**, reconnect and run just the last command. A second **5050** confirms that the file survived the restart.

Run `saos space list` to find your projects or `saos setup` to explore optional coding agents. See the [illustrated walkthrough](docs/mac.md) for terminal sessions, image imports and troubleshooting.

## Local control in v0.2.0

Open **SuperagentOS** and leave **Local control** enabled in the sidebar. In **Mac Terminal**, add the bundled CLI to your current shell and list your machines.

```sh
export PATH="/Applications/SuperagentOS.app/Contents/MacOS:$PATH"
saos-mac ping
saos-mac list
```

Replace `REPLACE_WITH_MACHINE_ID` with the `id` of the machine where you created the `demo` space above.

```sh
machine="REPLACE_WITH_MACHINE_ID"
saos-mac status "$machine"
saos-mac start "$machine"
saos-mac exec "$machine" -- saos info
saos-mac exec "$machine" --space demo --timeout 30 -- python3 total.py
```

The last command prints `5050` in Mac Terminal. The CLI streams stdout and stderr and returns the guest exit status. Use **Connect** for an interactive terminal. When you are finished, run `saos-mac stop "$machine"` to shut down the guest.

Local control is on by default. **Other processes running under your Mac account can run guest commands** while it is active. Turning it off closes the socket, cancels in-flight work and removes disposable verifiers. Persistent machines remain available in the app.

SuperQode can connect directly to `~/Library/Application Support/SuperagentOS/control.sock` or use `SAOS_TRANSPORT=saos-mac` with the CLI on `PATH`. The [`saos-control/v1` protocol](docs/ARCHITECTURE.md#private-local-control) supports project snapshots, cumulative Git diffs and disposable machines without mounting Mac folders.

## How the Mac app works

The SwiftUI app uses Apple’s Virtualization framework to boot ARM64 Linux. Each machine has its own writable disk, EFI state and SSH identity. The integrated SwiftTerm terminal connects over a virtual socket (VSOCK), so SSH works without a network adapter or a listening TCP port on your Mac.

| Network mode | Guest connectivity | Choose it for |
| --- | --- | --- |
| **Offline** (default) | No network adapter. The terminal still works. | Local code, tests and installed tools |
| **Online · NAT** | Apple NAT allows outbound connections. The guest may reach services on your Mac and LAN. | Package downloads and hosted models |

Choose the network mode when creating a machine. The app disables host directory sharing, SSH agent forwarding and guest clipboard requests, including OSC 52. Read the [security notes](SECURITY.md) before running untrusted work.

### Boot performance

The [M4 Max test](docs/BENCHMARKS.md) used the offline configuration above. Each measurement ends when SSH authentication succeeds and the guest can write to `/work`.

| Operation | Time to ready |
| --- | ---: |
| First boot, including key enrollment | 3.94 s |
| Boot after shutdown | 3.02 s |
| Full restart, including graceful shutdown | 3.98 s |

These individual measurements exclude downloading, verifying and preparing the disk.

<details>
<summary><strong>Image verification and local imports</strong></summary>

For automatic downloads, the app checks the compressed archive and expanded 8 GiB disk against two pinned SHA-256 digests. It skips zero-filled blocks during expansion, preserves the original EFI executable and caches a read-only base for new machines. Changing the base leaves existing machines intact.

To download in advance, choose **Import Image…** (⇧⌘I) and **Download**. For a local import, place the following pair together and select the gzip file.

- `superagentos-0.6.1-arm64-apple.raw.gz`
- `superagentos-0.6.1-arm64-apple.sha256` with digests for the archive and expanded disk

Local imports trust the supplied checksum file. Obtain both files from a trusted source. See the [image contract](docs/ARCHITECTURE.md).

</details>

<details>
<summary><strong>Terminal sessions, shutdown and storage</strong></summary>

Closing the terminal disconnects SSH and leaves the machine running. Use `tmux -T RGB new -s demo` for a truecolor session and `tmux -T RGB attach -t demo` to reconnect. Restarting Linux ends the session and preserves files on disk.

Use **Stop** or **Restart** for a graceful shutdown. After 45 seconds, the app offers **Force Stop…**. Confirming cuts power and cancels any pending restart. Unsaved work may be lost and the disk can be damaged.

Machine data lives under `~/Library/Application Support/SuperagentOS/Machines/`. Stop a machine before backing up its entire directory. Protect backups because they include private keys.

Use the **…** menu to rename a machine. To delete one, stop it and confirm **Move to Trash**. Its keys and disk remain in Trash until removed. Uninstalling the app leaves your machines in place.

</details>

## Build from source

Use Xcode with Swift 6.2 or later on Apple silicon. The first build downloads the pinned Swift packages.

```sh
git clone https://github.com/SuperagenticAI/SuperagentOS-Mac.git
cd SuperagentOS-Mac
scripts/app.sh
open dist/SuperagentOS.app
```

The script builds the app bundle, renders its icon, signs locally and verifies the virtualization entitlement. Use `scripts/app.sh release` for an optimized bundle in `dist/release/` without the debug test harness.

<details>
<summary><strong>Package a DMG</strong></summary>

Run `scripts/package.sh`. The script uses ad hoc signing unless `DEVELOPER_ID_APPLICATION` contains a Developer ID Application certificate fingerprint. The release manager handles notarization and publication. After stapling the notarization ticket, regenerate the DMG checksum before distribution.

</details>

### Local verification

<details>
<summary><strong>Run the tests and refresh screenshots</strong></summary>

```sh
swift test --disable-automatic-resolution
scripts/build.sh
scripts/test.sh
scripts/app.sh debug
dist/SuperagentOS.app/Contents/MacOS/SuperagentOS --self-test --official
```

The debug self-test uses a temporary library and a disposable guest without a network adapter. It checks image verification, sparse storage, EFI integrity, enrollment, SSH, terminal resizing, clipboard denial, project persistence, rename, restart, stop and guarded deletion.

- Replace `--official` with `--apple-image /path/to/superagentos-0.6.1-arm64-apple.raw.gz` to use a local image and matching checksum file.
- Replace `--official` with `--test-import` to test sparse extraction and disk growth from 8 GiB to 40 GiB without booting.
- Append `--test-stall` to simulate a stalled shutdown and test forced recovery after 45 seconds. Check the confirmation dialog manually.
- Append `--render-layouts --render-setup` to capture the interface and setup terminal. Review `.build/screenshots/` before updating [the guide images](docs/screenshots/).

</details>

## Project resources

- **Design** · [Core OS](https://github.com/SuperagenticAI/SuperagentOS) · [Architecture](docs/ARCHITECTURE.md) · [Feasibility](docs/FEASIBILITY.md) · [Security evaluation](docs/SECURITY.md) · [Original OS proposal](docs/OS-CHANGES.md)
- **Releases** · [Mac downloads](https://github.com/SuperagenticAI/SuperagentOS-Mac/releases) · [Changelog](CHANGELOG.md) · [Development policy](CONTRIBUTING.md)
- **Licensing** · [Apache 2.0](LICENSE) for the Mac app · [MIT](Assets/SwiftTerm-LICENSE.txt) for [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) 1.99.6. The OS and its packages carry their own notices.

## What's next

Planned work includes direct `saos-mac push` and `pull` commands, a Mac credential broker and an MCPFS bridge for approved tools. The current CLI does not forward host credentials.

## State of the App

The Mac app is in **alpha**. Use it for development and testing. Back up important machine directories before upgrading and [report security issues privately](SECURITY.md).
