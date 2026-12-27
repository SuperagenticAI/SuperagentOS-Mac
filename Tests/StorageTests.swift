// SPDX-License-Identifier: Apache-2.0
import CryptoKit
import Darwin
import Foundation

func reject(_ body: () throws -> Void) throws {
  do { try body() } catch { return }
  throw Failure("Unexpected acceptance")
}

func testKey() -> String {
  let pub = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation
  let encoded = Data("\0\0\0\u{b}ssh-ed25519\0\0\0 ".utf8) + pub
  return "ssh-ed25519 " + encoded.base64EncodedString()
}

@main
struct Tests {
  static func main() {
    do { try run() } catch {
      print("FAIL", error)
      exit(1)
    }
  }

  static func run() throws {
    umask(0o077)
    let manager = FileManager.default
    for path in [root, root.appending(path: "Machines")] {
      if mkdir(path.path, 0o700) != 0 { _ = try metadata(path, directory: true) }
    }
    let m = Machine(id: UUID(), variant: "compat", online: false)
    try check(mkdir(m.dir.path, 0o700) == 0, "Cannot create test fixture")
    defer { try? manager.removeItem(at: m.dir) }
    let first = testKey()
    let second = testKey()
    for invalid in [
      "", "ssh-ed25519 !!!!", "from=target " + first, first + "\n" + second,
      "ssh-rsa " + first, first + " comment", first.replacingOccurrences(of: " ", with: "\n"),
    ] {
      try reject { _ = try fatSeed(invalid) }
    }
    let seed = try fatSeed(first)
    let rootOffset = 129 * 512
    let start = 161 * 512
    try check(seed.count == 8 << 20 && seed[510] == 85 && seed[511] == 170, "FAT geometry")
    try check(seed[rootOffset...].starts(with: "SAOS_SEED  ".utf8), "Missing label")
    try check(
      seed[(rootOffset + 32)...].starts(with: "AGENT   PUB".utf8), "Missing public key file")
    try check(
      seed[rootOffset + 64] == 0 && seed[start...].starts(with: (first + "\n").utf8),
      "Invalid payload")
    try check(
      seed[(start + first.utf8.count + 1)...].allSatisfy { $0 == 0 }, "Unexpected seed bytes")
    let src = m.path("seed.img")
    try seed.write(to: src)
    // APFS may materialize holes on close for files up to 16 MiB.
    let file = try FileHandle(forUpdating: src)
    try file.seek(toOffset: 64 << 20)
    try file.write(contentsOf: Data([42]))
    try file.close()
    try sparseCopy(src, m.disk)
    try check(try sha256(src) == sha256(m.disk), "Sparse copy differs")
    try check(try metadata(m.disk).st_blocks * 512 < (64 << 20), "Sparse holes lost")
    try reject { try sparseCopy(src, m.disk) }
    try reject { try patchConsole(FileHandle(forUpdating: m.disk)) }
    try reject { try m.pin(first, fresh: false) }
    try m.pin(first, fresh: true)
    try m.pin(first, fresh: false)
    try reject { try m.pin(second, fresh: true) }
    try reject { try m.pin(second, fresh: false) }
    try m.pin(first, fresh: false)
    try reject { _ = try Machine.existing("../outside", online: false) }
    try JSONEncoder().encode(m).write(to: m.path("machine.json"))
    try reject { _ = try Machine.existing(m.id.uuidString, online: true) }
    try reject { _ = try Machine.existing(m.id.uuidString, online: false) }
    try manager.createSymbolicLink(at: m.path("link"), withDestinationURL: m.disk)
    try reject { _ = try metadata(m.path("link")) }
    try manager.linkItem(at: m.disk, to: m.path("other"))
    try reject { _ = try metadata(m.disk) }
    let handle = try m.lock()
    try withExtendedLifetime(handle) {
      try reject { _ = try m.lock() }
    }
    print(
      "PASS seed encoding, sparse copy, patch guards, pinning, resume restrictions, links and lock")
  }
}
