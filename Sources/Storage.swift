// SPDX-License-Identifier: Apache-2.0
import CryptoKit
import Darwin
import Foundation

struct Failure: LocalizedError, CustomStringConvertible {
  var errorDescription: String? { description }
  let description: String
  init(_ message: String) { description = message }
}

func check(_ ok: Bool, _ message: String) throws {
  if !ok { throw Failure(message) }
}

#if !SWIFT_PACKAGE || DEBUG
  let root = URL(fileURLWithPath: "/private/tmp/SuperagentOS-Stage1-\(getuid())")
  let rawDigest = "ea21e524400741ee2590b1a90e3f7fe31d66ae275df3c52c4e76c02bf9e3cea2"
  let base = root.appending(path: "Images/base.raw")

#endif
let gib: UInt64 = 1 << 30

protocol GuestDisk {
  var dir: URL { get }
  var online: Bool { get }
}

extension GuestDisk {
  func path(_ name: String) -> URL { dir.appending(path: name) }
  var disk: URL { path("disk.raw") }
}

func metadata(_ url: URL, directory: Bool = false) throws -> stat {
  var s = stat()
  try check(
    lstat(url.path, &s) == 0 && s.st_uid == getuid()
      && (s.st_mode & S_IFMT) == (directory ? S_IFDIR : S_IFREG) && (s.st_mode & 0o077) == 0
      && (directory || s.st_nlink == 1),
    "Missing or unsafe project path \(url.lastPathComponent)")
  return s
}

func sha256(_ url: URL, progress: (UInt64) throws -> Void = { _ in }) throws -> String {
  let file = try FileHandle(forReadingFrom: url)
  defer { try? file.close() }
  var count: UInt64 = 0
  var hash = SHA256()
  while let chunk = try file.read(upToCount: 4 << 20), !chunk.isEmpty {
    hash.update(data: chunk)
    count += UInt64(chunk.count)
    try progress(count)
  }
  return hash.finalize().map { String(format: "%02x", $0) }.joined()
}

func sparseCopy(_ src: URL, _ dst: URL) throws {
  let source = open(src.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
  try check(source >= 0, "Could not open source disk")
  let input = FileHandle(fileDescriptor: source, closeOnDealloc: true)
  defer { try? input.close() }
  let fd = open(dst.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
  try check(fd >= 0, "Could not create sparse disk")
  let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  defer { try? output.close() }
  let zeros = Data(count: 1 << 20)
  var length: UInt64 = 0
  while let data = try input.read(upToCount: 1 << 20), !data.isEmpty {
    try Task.checkCancellation()
    length += UInt64(data.count)
    if data != zeros {
      try output.write(contentsOf: data)
    } else {
      try output.seek(toOffset: length)
    }
  }
  try check(ftruncate(fd, off_t(length)) == 0, "Sparse resize failed")
}

#if !SWIFT_PACKAGE || DEBUG
  // This patch is specific to the verified 0.6.0 ARM64 standalone GRUB EFI binary.
  // Replace the command line in place without moving any section or partition.
  func patchConsole(_ disk: FileHandle) throws {
    let offset: UInt64 = 5_627_346
    let original = Data("console=ttyAMA0,115200n8".utf8)
    try disk.seek(toOffset: offset)
    try check(
      try disk.read(upToCount: original.count) == original, "Unexpected embedded GRUB configuration"
    )
    try disk.seek(toOffset: offset)
    try disk.write(
      contentsOf: Data(
        "console=hvc0".padding(
          toLength: original.count,
          withPad: " ", startingAt: 0
        ).utf8))
  }

#endif

#if !SWIFT_PACKAGE
  struct Machine: Codable, GuestDisk {
    let id: UUID
    let variant: String
    let online: Bool
    var dir: URL { root.appending(path: "Machines/\(id.uuidString)") }
    static func create(variant: String, online: Bool) throws -> Machine {
      _ = try metadata(root.appending(path: "Images"), directory: true)
      let image = try metadata(base)
      try check(
        image.st_size == 8 * gib && image.st_mode & 0o222 == 0, "Base must be 8 GiB and read-only")
      let verification = ProcessInfo.processInfo.systemUptime
      print("Verifying immutable RAW base (8 GiB)")
      try check(try sha256(base) == rawDigest, "RAW checksum mismatch")
      print("Base verified in \(ProcessInfo.processInfo.systemUptime - verification)s")
      let m = Machine(id: UUID(), variant: variant, online: online)
      try check(mkdir(m.dir.path, 0o700) == 0, "Failed to create private VM storage")
      print("Machine \(m.id.uuidString) mode=\(online ? "NAT" : "offline") console=\(variant)")
      let start = ProcessInfo.processInfo.systemUptime
      let cloned = clonefile(base.path, m.disk.path, 0) == 0
      if !cloned { try sparseCopy(base, m.disk) }
      let elapsed = ProcessInfo.processInfo.systemUptime - start
      let copy = try metadata(m.disk)
      try check(copy.st_ino != image.st_ino && copy.st_size == image.st_size, "Invalid disk copy")
      try check(chmod(m.disk.path, 0o600) == 0, "Cannot make instance writable")
      let file = try FileHandle(forUpdating: m.disk)
      try check(ftruncate(file.fileDescriptor, off_t(40 * gib)) == 0, "Disk growth failed")
      if variant != "stock" { try patchConsole(file) }
      try file.close()
      print(
        "\(cloned ? "APFS clone" : "sparse copy") seconds=\(elapsed) allocated=\(try metadata(m.disk).st_blocks * 512)"
      )
      let key = Process()
      key.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
      key.environment = ["PATH": "/usr/bin:/bin", "HOME": m.dir.path]
      key.arguments = ["-q", "-t", "ed25519", "-C", "", "-N", "", "-f", m.path("id").path]
      try key.run()
      key.waitUntilExit()
      try check(key.terminationStatus == 0, "Dedicated key generation failed")
      let pub = try String(contentsOf: m.path("id.pub"), encoding: .utf8)
      try fatSeed(pub).write(to: m.path("seed.img"), options: .withoutOverwriting)
      if ["compat", "badseed"].contains(variant) {
        let writable = try FileHandle(forUpdating: m.disk)
        defer { try? writable.close() }
        let hash = try sha256(m.path("seed.img"))
        try experiment(
          writable, seed: variant == "badseed" ? String(repeating: "0", count: 64) : hash)
      }
      try JSONEncoder().encode(m).write(to: m.path("machine.json"), options: .withoutOverwriting)
      return m
    }
  }

#endif

#if !SWIFT_PACKAGE
  extension Machine {
    static func existing(_ name: String, online: Bool) throws -> Machine {
      guard let id = UUID(uuidString: name) else { throw Failure("Invalid machine UUID") }
      let location = root.appending(path: "Machines/\(id.uuidString)")
      _ = try metadata(location, directory: true)
      let url = location.appending(path: "machine.json")
      _ = try metadata(url)
      let m = try JSONDecoder().decode(Machine.self, from: Data(contentsOf: url))
      try check(m.id == id && m.online == online && m.variant == "compat", "Configuration mismatch")
      for file in ["id", "id.pub", "efi", "platform", "known", "proof.json", "disk.raw"] {
        _ = try metadata(m.path(file))
      }
      try check(try metadata(m.disk).st_size == 40 * gib, "Unexpected disk geometry")
      print("Resuming \(id.uuidString) without enrollment media")
      return m
    }

  }
#endif

extension GuestDisk {
  func lock() throws -> FileHandle {
    let fd = open(path("run.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
    try check(fd >= 0, "Cannot open VM lock")
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try check(flock(fd, LOCK_EX | LOCK_NB) == 0, "Machine already in use")
    return handle
  }

  func pin(_ line: String, fresh: Bool) throws {
    let pin = try Data("saos-instance \(publicKey(line))\n".utf8)
    let known = path("known")
    if fresh {
      try pin.write(to: known, options: .withoutOverwriting)
    } else {
      _ = try metadata(known)
      try check(try Data(contentsOf: known) == pin, "Guest host key changed")
    }
  }
}
