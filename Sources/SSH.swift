// SPDX-License-Identifier: Apache-2.0
import Darwin
import Foundation

struct SSHResult {
  let status: Int32
  let output: String
  var changed: Bool { status == 255 && output.contains("REMOTE HOST IDENTIFICATION HAS CHANGED") }
  var diagnostic: String {
    for reason in [
      "Connection closed", "Connection reset", "Permission denied", "Host key verification failed",
      "Connection timed out", "Bad configuration option", "No such file", "Invalid command",
      "kex_exchange_identification", "Operation not permitted",
    ] where output.contains(reason) {
      return reason
    }
    return "SSH exit \(status)"
  }
}

// The only listener is a single-use local UNIX socket inside our 0700 scratch
// directory, bound after connecting to this particular VM. No TCP or IP path.
private func listenOnce(_ url: URL) throws -> Int32 {
  var address = sockaddr_un()
  address.sun_family = sa_family_t(AF_UNIX)
  let length = socklen_t(MemoryLayout<sockaddr_un>.size)
  address.sun_len = UInt8(length)
  let path = Array(url.path.utf8) + [0]
  try check(path.count <= MemoryLayout.size(ofValue: address.sun_path), "Socket path too long")
  withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
  let fd = socket(AF_UNIX, SOCK_STREAM, 0)
  try check(fd >= 0, "Cannot create SSH relay")
  let result = withUnsafePointer(to: &address) { p in
    p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) }
  }
  if result != 0 || listen(fd, 1) != 0 {
    close(fd)
    throw Failure("Cannot bind SSH relay")
  }
  return fd
}

private func pump(_ input: Int32, _ output: Int32) {
  var buffer = [UInt8](repeating: 0, count: 32768)
  while true {
    let n = read(input, &buffer, buffer.count)
    if n < 0 && errno == EINTR { continue }
    if n <= 0 { break }
    var offset = 0
    while offset < n {
      let count = buffer.withUnsafeBytes { write(output, $0.baseAddress! + offset, n - offset) }
      if count < 0 && errno == EINTR { continue }
      if count <= 0 { return }
      offset += count
    }
  }
  shutdown(output, SHUT_WR)
}

func ssh(_ m: Machine, socket guest: Int32, command: String, negative: Bool = false) throws
  -> SSHResult
{
  let path = root.appending(path: UUID().uuidString)
  let server = try listenOnce(path)
  defer {
    close(server)
    unlink(path.path)
  }
  let process = Process()
  let capture = Pipe()
  process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
  process.environment = [
    "PATH": "/usr/bin:/bin", "HOME": m.dir.path, "LC_ALL": "C", "SHELL": "/bin/sh",
  ]
  process.currentDirectoryURL = m.dir
  process.standardInput = FileHandle.nullDevice
  process.standardOutput = capture
  process.standardError = capture
  let known = negative ? "wrong-pin" : "known"
  if negative {
    let other = try publicKey(String(contentsOf: m.path("id.pub"), encoding: .utf8))
    try Data("saos-instance \(other)\n".utf8).write(to: m.path(known), options: .withoutOverwriting)
  }
  defer { if negative { unlink(m.path(known).path) } }
  let options = [
    "ProxyCommand=/usr/bin/nc -U \(path.path)", "IdentityAgent=none", "IdentitiesOnly=yes",
    "BatchMode=yes", "ConnectTimeout=6", "StrictHostKeyChecking=yes", "HostKeyAlias=saos-instance",
    "HostKeyAlgorithms=ssh-ed25519", "GlobalKnownHostsFile=/dev/null",
    "UserKnownHostsFile=\(known)",
    "UpdateHostKeys=no", "ForwardAgent=no", "ClearAllForwardings=yes", "ForwardX11=no",
    "PasswordAuthentication=no", "KbdInteractiveAuthentication=no", "UseKeychain=no",
  ]
  process.arguments =
    ["-T", "-F", "/dev/null", "-i", "id"] + options.flatMap { ["-o", $0] }
    + ["agent@saos-instance", command]
  try process.run()
  defer { if process.isRunning { process.terminate() } }
  var wait = pollfd(fd: server, events: Int16(POLLIN), revents: 0)
  let ready = poll(&wait, 1, 6500)
  if ready > 0 {
    let local = accept(server, nil, nil)
    try check(local >= 0, "No SSH proxy connection")
    unlink(path.path)
    defer { close(local) }
    let workers = DispatchGroup()
    DispatchQueue.global().async(group: workers) { pump(local, guest) }
    DispatchQueue.global().async(group: workers) { pump(guest, local) }
    DispatchQueue.global().asyncAfter(deadline: .now() + 40) {
      if process.isRunning { process.terminate() }
    }
    // Consume both streams but cap retained text and never log raw guest output.
    var captured = Data()
    while let data = try capture.fileHandleForReading.read(upToCount: 4096), !data.isEmpty {
      captured.append(data.prefix(32768 - captured.count))
    }
    process.waitUntilExit()
    shutdown(local, SHUT_RDWR)
    shutdown(guest, SHUT_RDWR)
    workers.wait()
    return SSHResult(
      status: process.terminationStatus, output: String(decoding: captured, as: UTF8.self))
  }
  if process.isRunning { process.terminate() }
  process.waitUntilExit()
  let data = try capture.fileHandleForReading.read(upToCount: 4096) ?? Data()
  throw Failure(
    "SSH proxy startup failed: "
      + SSHResult(
        status: process.terminationStatus,
        output: String(decoding: data, as: UTF8.self)
      ).diagnostic)
}
