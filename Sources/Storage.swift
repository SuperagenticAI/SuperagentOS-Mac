// SPDX-License-Identifier: Apache-2.0
import CryptoKit
import Darwin
import Foundation

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

func check(_ ok: Bool, _ message: String) throws {
    if !ok { throw Failure(message) }
}

let root = URL(fileURLWithPath: "/private/tmp/SuperagentOS-Stage1-\(getuid())")
let gib: UInt64 = 1 << 30
let rawDigest = "ea21e524400741ee2590b1a90e3f7fe31d66ae275df3c52c4e76c02bf9e3cea2"
let base = root.appending(path: "Images/base.raw")

func metadata(_ url: URL, directory: Bool = false) throws -> stat {
    var s = stat()
    try check(lstat(url.path, &s) == 0 && s.st_uid == getuid() &&
              (s.st_mode & S_IFMT) == (directory ? S_IFDIR : S_IFREG) &&
              (s.st_mode & 0o077) == 0 && (directory || s.st_nlink == 1),
              "Missing or unsafe project path \(url.lastPathComponent)")
    return s
}

func sha256(_ url: URL) throws -> String {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    var hash = SHA256()
    while let chunk = try file.read(upToCount: 4 << 20), !chunk.isEmpty {
        hash.update(data: chunk)
    }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
}

func sparseCopy(_ src: URL, _ dst: URL) throws {
    let input = try FileHandle(forReadingFrom: src)
    defer { try? input.close() }
    let fd = open(dst.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
    try check(fd >= 0, "Could not create sparse disk")
    let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? output.close() }
    var length: UInt64 = 0
    while let data = try input.read(upToCount: 1 << 20), !data.isEmpty {
        length += UInt64(data.count)
        if data.contains(where: { $0 != 0 }) { try output.write(contentsOf: data) }
        else { try output.seek(toOffset: length) }
    }
    try output.truncate(atOffset: length)
}

// This patch is specific to the verified 0.6.0 ARM64 standalone GRUB EFI binary.
// Replace the command line in place without moving any section or partition.
func patchConsole(_ disk: FileHandle) throws {
    let offset: UInt64 = 5627346
    let original = Data("console=ttyAMA0,115200n8".utf8)
    try disk.seek(toOffset: offset)
    try check(try disk.read(upToCount: original.count) == original, "Unexpected embedded GRUB configuration")
    try disk.seek(toOffset: offset)
    try disk.write(contentsOf: Data("console=hvc0".padding(toLength: original.count,
                                                               withPad: " ", startingAt: 0).utf8))
}

struct Machine: Codable {
    let id: UUID
    let hvc: Bool
    let online: Bool
    var dir: URL { root.appending(path: "Machines/\(id.uuidString)") }
    func path(_ name: String) -> URL { dir.appending(path: name) }
    var disk: URL { path("disk.raw") }

    static func create(hvc: Bool, online: Bool) throws -> Machine {
        _ = try metadata(root.appending(path: "Images"), directory: true)
        let image = try metadata(base)
        try check(image.st_size == 8 * gib && image.st_mode & 0o222 == 0, "Base must be 8 GiB and read-only")
        print("Verifying immutable RAW base")
        try check(try sha256(base) == rawDigest, "RAW checksum mismatch")
        let m = Machine(id: UUID(), hvc: hvc, online: online)
        try check(mkdir(m.dir.path, 0o700) == 0, "Failed to create private VM storage")
        print("Machine \(m.id.uuidString) mode=\(online ? "NAT" : "offline") console=\(hvc ? "hvc0" : "stock")")
        let start = ProcessInfo.processInfo.systemUptime
        let cloned = clonefile(base.path, m.disk.path, 0) == 0
        if !cloned { try sparseCopy(base, m.disk) }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let copy = try metadata(m.disk)
        try check(copy.st_ino != image.st_ino && copy.st_size == image.st_size, "Invalid disk copy")
        try check(chmod(m.disk.path, 0o600) == 0, "Cannot make instance writable")
        let file = try FileHandle(forUpdating: m.disk)
        try file.truncate(atOffset: 40 * gib)
        if hvc { try patchConsole(file) }
        try file.close()
        print("\(cloned ? "APFS clone" : "sparse copy") seconds=\(elapsed) allocated=\(try metadata(m.disk).st_blocks * 512)")
        let key = Process()
        key.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        key.environment = ["PATH": "/usr/bin:/bin", "HOME": m.dir.path]
        key.arguments = ["-q", "-t", "ed25519", "-C", "", "-N", "", "-f", m.path("id").path]
        try key.run()
        key.waitUntilExit()
        try check(key.terminationStatus == 0, "Dedicated key generation failed")
        let pub = try String(contentsOf: m.path("id.pub"), encoding: .utf8)
        try fatSeed(pub).write(to: m.path("seed.img"), options: .withoutOverwriting)
        try JSONEncoder().encode(m).write(to: m.path("machine.json"), options: .withoutOverwriting)
        return m
    }
}
