// SPDX-License-Identifier: Apache-2.0
import ControlWire
import Darwin
import Foundation
import Testing

@testable import SuperagentOS

private let id = "14371150-1da1-44ba-9b74-164af58a1b05"
private func message(_ op: String = "ping", _ params: Object = [:]) -> Object {
  ["id": id, "op": op, "protocol": Wire.version, "params": params]
}

private func folder() throws -> URL {
  let url = URL(fileURLWithPath: "/private/tmp/saos-unit-" + UUID().uuidString)
  try #require(mkdir(url.path, 0o700) == 0)
  return url
}

@Test func fragmentedAndCoalescedNDJSON() throws {
  let first = try Wire.encode(["s": "line\n☃"])
  let second = try Wire.encode(message())
  var lines = Lines(limit: 2048)
  var objects = [Object]()
  for b in first.dropLast(4) {
    try lines.feed(Data([b])) { objects.append(try Wire.decode($0)) }
  }
  #expect(objects.isEmpty)
  try lines.feed(first.suffix(4) + second + second.prefix(5)) {
    objects.append(try Wire.decode($0))
  }
  #expect(objects.count == 2)
  #expect(objects.first?["s"] as? String == "line\n☃")
  #expect(lines.incomplete)
  try lines.feed(second.dropFirst(5)) { objects.append(try Wire.decode($0)) }
  #expect(!lines.incomplete && objects.count == 3)
  #expect(Wire.requestLimit > ((128 << 20) + 2) / 3 * 4)
  #expect(throws: ControlFailure.self) { try lines.feed(Data(count: 2049)) { _ in } }
  #expect(throws: ControlFailure.self) { try Wire.decode(Data([0xff, 10])) }
}

@Test func rejectsInvalidEnvelopesAndParams() throws {
  for (key, value) in [("protocol", "v0"), ("op", "shell"), ("id", "bad"), ("unexpected", "x")] {
    var object = message()
    object[key] = value
    #expect(throws: ControlFailure.self) { try ControlRequest(object) }
  }
  let valid: Object = [
    "machine": "test", "argv": ["printf", "a\nb"], "timeout_sec": 0.5, "stream": true,
  ]
  _ = try ControlRequest(message("exec", valid))
  for (key, value) in [
    ("machine", "a/b" as Any), ("machine", "../"), ("space", ".git"), ("space", "bad\n"),
    ("timeout_sec", true), ("stream", 1), ("argv", ["bad\0"]), ("argv", []),
    ("env", ["PATH": "foo"]), ("env", ["LANG": "a\0"]),
  ] {
    var params = valid
    params[key] = value
    #expect(throws: ControlFailure.self) { try ControlRequest(message("exec", params)) }
  }
  #expect(throws: ControlFailure.self) {
    try ControlRequest(message("ephemeral_create", ["network": "lan"]))
  }
}

@Test func socketOwnerModesStaleAndSymlinks() throws {
  let dir = try folder()
  defer { try? FileManager.default.removeItem(at: dir) }
  let path = dir.appending(path: "control.sock").path
  let endpoint = try Endpoint(path)
  let (fd, _) = try endpoint.bindListener()
  var st = stat()
  #expect(lstat(dir.path, &st) == 0 && st.st_mode & 0o777 == 0o700)
  #expect(lstat(path, &st) == 0 && st.st_mode & 0o777 == 0o600 && st.st_uid == getuid())
  let client = try endpoint.connect()
  let peer = accept(fd, nil, nil)
  try #require(peer >= 0)
  try Endpoint.checkPeer(peer)
  #expect(throws: ControlFailure.self) { try Endpoint.checkPeer(peer, expected: getuid() &+ 1) }
  close(peer)
  close(client)
  #expect(throws: ControlFailure.self) { try endpoint.bindListener() }
  close(fd)
  let (fresh, identity) = try endpoint.bindListener()
  close(fresh)
  try #require(chmod(path, 0o660) == 0)
  #expect(throws: ControlFailure.self) { try endpoint.bindListener() }
  try #require(chmod(path, 0o600) == 0)
  try endpoint.remove(identity)
  try #require(symlink("/dev/null", path) == 0)
  #expect(throws: ControlFailure.self) { try endpoint.bindListener() }
  unlink(path)
  try #require(chmod(dir.path, 0o755) == 0)
  #expect(throws: ControlFailure.self) { try endpoint.bindListener() }
  try #require(chmod(dir.path, 0o700) == 0)
  let real = dir.appending(path: "real").path
  try #require(mkdir(real, 0o700) == 0)
  try #require(symlink(real, path) == 0)
  #expect(throws: ControlFailure.self) { try Endpoint(path + "/file").bindListener() }
}

@Test func userMachineCannotBeDiscarded() throws {
  let m = Machine(
    id: UUID(), name: "persistent", online: false, cpus: 2, memoryGiB: 2,
    diskGiB: 40, version: Images.version, created: Date())
  #expect(throws: Failure.self) { try Library.discard(m) }
}

@MainActor
@Test func serverEchoBridgeAndDisconnect() async throws {
  let dir = try folder()
  defer { try? FileManager.default.removeItem(at: dir) }
  let path = dir.appending(path: "control.sock").path
  let server = ControlServer()
  var cancelled = false
  try server.start(path) { request, writer in
    if request.op == "list" {
      try writer.send(["event": "progress", "data": "waiting"])
      do { try await Task.sleep(for: .seconds(15)) } catch {
        await MainActor.run { cancelled = true }
        throw error
      }
    }
    return ControlReply(["protocol": Wire.version])
  }
  defer { server.stop() }
  try await Task.detached {
    let cli = Process()
    cli.executableURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
      .appending(path: ".build/debug/saos-mac")
    cli.arguments = ["control"]
    cli.environment = ["SAOS_MAC_CONTROL_SOCK": path]
    let input = Pipe()
    let output = Pipe()
    cli.standardInput = input
    cli.standardOutput = output
    try cli.run()
    let request = try Wire.encode(message())
    try input.fileHandleForWriting.write(contentsOf: request.prefix(8))
    try input.fileHandleForWriting.write(contentsOf: request.dropFirst(8))
    try input.fileHandleForWriting.close()
    let response = try #require(try output.fileHandleForReading.readToEnd())
    cli.waitUntilExit()
    #expect(cli.terminationStatus == 0)
    #expect(response.last == 10 && response.filter({ $0 == 10 }).count == 1)
    let result = try Wire.decode(response)
    #expect(result["id"] as? String == id && result["ok"] as? Bool == true)
    for op in ["unsupported", "list"] {
      let fd = try Endpoint(path).connect()
      defer { close(fd) }
      try Wire.writeAll(fd, Wire.encode(message(op)))
      let line = try Wire.decode(Lines.readRequest(fd))
      #expect(line["id"] as? String == id)
      if op == "list" {
        #expect(line["event"] as? String == "progress")
      } else {
        #expect(line["ok"] as? Bool == false)
      }
    }
  }.value
  for _ in 0..<100 where !cancelled { try await Task.sleep(for: .milliseconds(20)) }
  #expect(cancelled)
  server.stop()
  #expect(!FileManager.default.fileExists(atPath: path))
}
