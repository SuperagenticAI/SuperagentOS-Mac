// SPDX-License-Identifier: Apache-2.0
import Darwin
import Foundation

package typealias Object = [String: Any]

package struct ControlFailure: LocalizedError {
  package let code: String
  package let message: String
  package var errorDescription: String? { message }
  package init(
    _ code: String = "invalid_arguments", _ message: String = "Invalid control parameters."
  ) {
    self.code = code
    self.message = message
  }
}

package enum Wire {
  package static let version = "saos-control/v1"
  package static let requestLimit = 180 << 20
  package static let responseLimit = 128 << 20
  package static let disconnected = ControlFailure("disconnected", "Control connection closed.")
  package static var defaultPath: String {
    let env = ProcessInfo.processInfo.environment
    let home = env["HOME"] ?? NSHomeDirectory()
    return env["SAOS_MAC_CONTROL_SOCK"] ?? home
      + "/Library/Application Support/SuperagentOS/control.sock"
  }

  package static func encode(_ value: Object) throws -> Data {
    var data = try JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes])
    data.append(10)
    return data
  }

  package static func decode(_ data: Data) throws -> Object {
    guard String(data: data, encoding: .utf8) != nil, !data.contains(0),
      let object = try? JSONSerialization.jsonObject(with: data) as? Object
    else { throw ControlFailure("invalid_json", "Expected a UTF-8 JSON object.") }
    return object
  }

  package static func writeAll(_ fd: Int32, _ data: Data) throws {
    try data.withUnsafeBytes { bytes in
      var offset = 0
      while offset < bytes.count {
        let n = write(fd, bytes.baseAddress! + offset, bytes.count - offset)
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else { throw disconnected }
        offset += n
      }
    }
  }
}

// Keep a partial line across reads. Scan each byte once, even for large base64 requests.
package struct Lines {
  private var pending = Data()
  private let limit: Int
  package init(limit: Int) { self.limit = limit }
  package var incomplete: Bool { !pending.isEmpty }

  package mutating func feed(_ bytes: Data, _ receive: (Data) throws -> Void) throws {
    var part = bytes
    while !part.isEmpty {
      let end = part.firstIndex(of: 10) ?? part.endIndex
      guard pending.count + end - part.startIndex <= limit else {
        throw ControlFailure("too_large", "Control frame exceeds the size limit.")
      }
      pending.append(part[..<end])
      if end == part.endIndex { break }
      try receive(pending)
      pending = Data()
      part = part[(end + 1)...]
    }
  }

  package static func readRequest(_ fd: Int32) throws -> Data {
    var lines = Lines(limit: Wire.requestLimit)
    var bytes = [UInt8](repeating: 0, count: 65536)
    var request: Data?
    while request == nil {
      let count = read(fd, &bytes, bytes.count)
      if count < 0 && errno == EINTR { continue }
      guard count > 0 else { throw Wire.disconnected }
      try lines.feed(Data(bytes.prefix(count))) { data in
        guard request == nil else {
          throw ControlFailure("invalid_request", "Expected one request.")
        }
        request = data
      }
    }
    guard !lines.incomplete, let request else {
      throw ControlFailure("invalid_request", "Expected one request.")
    }
    return request
  }
}

package struct Endpoint {
  package let path: String
  private let directory: String
  private let unsafe = ControlFailure(
    "unsafe_socket", "Use a private 0700 directory and a 0600 control socket owned by your account."
  )

  package init(_ location: String = Wire.defaultPath) throws {
    let expanded = (location as NSString).expandingTildeInPath
    // macOS supplies these system aliases in temporary directory paths.
    path =
      expanded.hasPrefix("/tmp/") || expanded.hasPrefix("/var/") ? "/private" + expanded : expanded
    directory = (path as NSString).deletingLastPathComponent
    guard path.hasPrefix("/"), !path.utf8.contains(0), !path.hasSuffix("/"),
      !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
      path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path)
    else { throw ControlFailure("invalid_path", "Use a short absolute control socket path.") }
  }

  private func parent(create: Bool) throws -> Int32 {
    var current = ""
    for name in directory.split(separator: "/") {
      current += "/" + name
      var st = stat()
      if lstat(current, &st) != 0 {
        guard create && current == directory && errno == ENOENT && mkdir(current, 0o700) == 0
        else { throw unsafe }
      } else if st.st_mode & S_IFMT != S_IFDIR {
        throw unsafe
      }
    }
    let fd = open(directory, O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw unsafe }
    var st = stat()
    guard fstat(fd, &st) == 0, st.st_uid == getuid(), st.st_mode & 0o7777 == 0o700
    else {
      close(fd)
      throw unsafe
    }
    return fd
  }

  private func inspect() throws -> stat? {
    var st = stat()
    if lstat(path, &st) != 0 {
      if errno == ENOENT { return nil }
      throw unsafe
    }
    guard st.st_mode & S_IFMT == S_IFSOCK, st.st_uid == getuid(),
      st.st_mode & 0o7777 == 0o600, st.st_nlink == 1
    else { throw unsafe }
    return st
  }

  package static func checkPeer(_ fd: Int32, expected: uid_t = getuid()) throws {
    var user = uid_t.max
    var group = gid_t.max
    guard getpeereid(fd, &user, &group) == 0, user == expected else {
      throw ControlFailure("peer_denied", "Control peer does not belong to this account.")
    }
  }

  private func makeSocket() throws -> Int32 {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw Wire.disconnected }
    var on: Int32 = 1
    guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
      setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout.size(ofValue: on))) == 0
    else {
      close(fd)
      throw Wire.disconnected
    }
    return fd
  }

  private func attach(_ fd: Int32, binding: Bool) -> Int32 {
    var addr = sockaddr_un()
    let length = socklen_t(MemoryLayout<sockaddr_un>.size)
    addr.sun_len = UInt8(length)
    addr.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: Array(path.utf8) + [0]) }
    return withUnsafePointer(to: &addr) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        binding ? bind(fd, $0, length) : Darwin.connect(fd, $0, length)
      }
    }
  }

  package func connect() throws -> Int32 {
    let parentFD = try parent(create: false)
    defer { close(parentFD) }
    guard try inspect() != nil else { throw Wire.disconnected }
    let fd = try makeSocket()
    do {
      guard attach(fd, binding: false) == 0 else { throw Wire.disconnected }
      try Self.checkPeer(fd)
      return fd
    } catch {
      close(fd)
      throw error
    }
  }

  package func bindListener() throws -> (Int32, stat) {
    let parentFD = try parent(create: true)
    defer { close(parentFD) }
    guard flock(parentFD, LOCK_EX | LOCK_NB) == 0 else { throw unsafe }
    if let stale = try inspect() {
      let probe = try makeSocket()
      defer { close(probe) }
      _ = fcntl(probe, F_SETFL, O_NONBLOCK)
      guard attach(probe, binding: false) != 0, errno == ECONNREFUSED else {
        throw ControlFailure("already_running", "Another app is using this control socket.")
      }
      try remove(stale)
    }
    let fd = try makeSocket()
    do {
      guard attach(fd, binding: true) == 0 else { throw unsafe }
      guard chmod(path, 0o600) == 0, let identity = try inspect() else { throw unsafe }
      guard listen(fd, 64) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
        try remove(identity)
        throw unsafe
      }
      return (fd, identity)
    } catch {
      close(fd)
      throw error
    }
  }

  package func remove(_ identity: stat) throws {
    guard let current = try inspect(), current.st_dev == identity.st_dev,
      current.st_ino == identity.st_ino, unlink(path) == 0
    else { throw unsafe }
  }
}
