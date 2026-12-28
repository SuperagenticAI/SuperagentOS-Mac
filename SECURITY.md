# Security

Use a private channel to report vulnerabilities to Superagentic AI. Include the app revision, macOS version, guest version, network mode, affected boundary and a minimal reproduction with synthetic data. Keep private details out of public issues. Never send machine disks, keys, tokens, clipboard contents or raw terminal or serial transcripts.

## Before running a guest

- In v0.2.0, **Local control** is on by default. Any process running under your Mac account can issue guest commands, read project data and request disposable machines with NAT. Turn it off in the sidebar if you do not want this access. The socket checks the user ID, not the identity of the calling app.
- The public download checks both SHA-256 values against the release digests embedded in the app. Local imports rely on the manifest you select. Obtain both files directly from a trusted OS release.
- Use **Offline** for untrusted work. The guest has no NIC in this mode. The host still initiates management over VSOCK. **Online** adds Apple NAT, which can permit access to Mac services and the LAN.
- Assume the guest can obtain root and control its entire console and terminal output. Virtualization and terminal emulation have a residual attack surface. The app configures no directory shares, host TCP listeners, SSH agent forwarding, automatic clipboard transfer or credential broker.
- Machine keys are unencrypted files in owner-only directories. Protect the Mac login, local storage, Trash and all backups. A process running as the same Mac user could alter these files.
- The v0.2.0 distribution DMG uses Developer ID signing and Apple notarization. The app has Hardened Runtime and the virtualization entitlement. Local builds from `scripts/app.sh` use ad-hoc signing.

## When enrollment or authentication fails

Do not replace a pin to clear an identity error. Stop the machine and preserve its directory for investigation. Check the source, hashes and provenance of the image. If first boot ended before a trusted pin was saved, create a separate machine from a verified base. The app does not retry enrollment on a consumed disk.

See [architecture](docs/ARCHITECTURE.md) for the current implementation and [Stage 1 security evidence](docs/SECURITY.md) for the measured properties and limits of the earlier prototype.
