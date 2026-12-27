# Changelog

## 0.1.0 · Unreleased

- Added a SwiftUI manager for independent Apple Silicon machines with persistent EFI state, resource selection, an offline default and opt-in Apple NAT.
- Added local Apple RAW import, public release download support, checks for compressed and expanded SHA-256 digests, sparse expansion, cancellation and progress reporting.
- Added an integrated SwiftTerm terminal with dedicated VSOCK SSH sessions, PTY resizing, truecolor and clipboard escape restrictions.
- Verified the public v0.6.1 Apple image, offline VSOCK login, EFI integrity and persistence on an M4 Max. Removed the legacy v0.6.0 preview and disk patcher.
- Pinned both v0.6.1 SHA-256 digests for anonymous downloads. Packaged the ARM64 app with Developer ID signing, Hardened Runtime and Apple notarization.
