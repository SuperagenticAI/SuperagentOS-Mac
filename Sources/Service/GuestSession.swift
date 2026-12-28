// SPDX-License-Identifier: Apache-2.0
import ControlWire
import Darwin
import Foundation

// Each request gets a fresh pinned SSH channel. SSH stdin carries one complete request
// and then stays open until the guest has finished or the client cancels.
final class GuestSession: @unchecked Sendable {
  private let input = Pipe()
  private let output = Pipe()
  private let ssh = Process()
  private let lock = NSLock()
  private var cancelled = false
  private let failed = ControlFailure(
    "guest_failed", "Guest operation failed. Check the machine, project and arguments.")

  private func cancel() {
    lock.lock()
    defer { lock.unlock() }
    guard !cancelled else { return }
    cancelled = true
    try? input.fileHandleForWriting.close()
    // Give the guest supervisor time to reap the entire group before closing the transport.
    DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
      if ssh.isRunning { ssh.terminate() }
    }
  }

  func run(_ req: ControlRequest, machine: Machine, socket: Int32, writer: ControlWriter)
    async throws -> ControlReply
  {
    try await withTaskCancellationHandler {
      try Task.checkCancellation()
      return try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { [self] in
          continuation.resume(with: Result { try perform(req, machine, socket, writer) })
        }
      }
    } onCancel: {
      self.cancel()
    }
  }

  private func perform(
    _ req: ControlRequest, _ machine: Machine, _ socket: Int32,
    _ writer: ControlWriter
  ) throws -> ControlReply {
    var p = req.params
    // Linux space names are case sensitive even when the Mac's APFS volume is not.
    let baseline = machine.path(
      "baseline-" + req.space.utf8.map { String(format: "%02x", $0) }.joined())
    if req.op == "pull_diff" {
      p["baseline"] = try Library.load(String.self, at: baseline)
    }
    let body = try Wire.encode(["op": req.op, "params": p])
    // Packaged builds must use the helper sealed into the signed app.
    let resource =
      Bundle.main.bundleURL.pathExtension == "app"
      ? Bundle.main.url(forResource: "control_guest", withExtension: "py")
      : Bundle.module.url(forResource: "control_guest", withExtension: "py")
    guard let resource else { throw failed }
    // The inline source is fixed at build time. No request data enters the command line.
    let script = try String(contentsOf: resource, encoding: .utf8)
      .replacingOccurrences(of: "'", with: "'\\''")
    let command = "exec /usr/bin/env -i /usr/bin/python3 -I -u -c '" + script + "'"
    let relay = try LocalRelay()
    ssh.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
    ssh.environment = [
      "HOME": machine.dir.path, "PATH": "/usr/bin:/bin", "LC_ALL": "C", "SHELL": "/bin/sh",
    ]
    ssh.currentDirectoryURL = machine.dir
    ssh.arguments = sshArguments(relay.path, interactive: false) + [command]
    ssh.standardInput = input
    ssh.standardOutput = output
    ssh.standardError = FileHandle.nullDevice
    try ssh.run()
    let group = DispatchGroup()
    DispatchQueue.global().async(group: group) { relay.bridge(to: socket) }
    DispatchQueue.global().async(group: group) { [self] in
      do { try input.fileHandleForWriting.write(contentsOf: body) } catch { cancel() }
    }
    let watchdog = DispatchWorkItem { [weak self] in self?.cancel() }
    let limit = ControlRequest.number(p["timeout_sec"]) ?? 300
    // SuperQode applies timeout_sec to the entire exchange. Budget time to reap the
    // process group and send its receipt before the client closes its socket.
    let grace = min(0.075, limit * 0.15)
    DispatchQueue.global().asyncAfter(deadline: req.received + (limit - grace), execute: watchdog)
    defer {
      watchdog.cancel()
      cancel()
      if ssh.isRunning { ssh.waitUntilExit() }
      shutdown(socket, SHUT_RDWR)
      group.wait()
    }
    var frames = Lines(limit: Wire.responseLimit)
    var result: Object?
    var bytes = [UInt8](repeating: 0, count: 65536)
    while true {
      let count = read(output.fileHandleForReading.fileDescriptor, &bytes, bytes.count)
      if count < 0 && errno == EINTR { continue }
      guard count >= 0 else { throw failed }
      if count == 0 { break }
      try frames.feed(Data(bytes.prefix(count))) { line in
        let frame = try Wire.decode(line)
        guard result == nil else { throw failed }
        if let event = frame["event"] as? String, req.op == "exec" {
          if event == "progress" {
            try writer.send(["event": "progress", "data": ["phase": "started"]])
          } else {
            guard ["stdout", "stderr"].contains(event), let text = frame["data"] as? String,
              Data(base64Encoded: text) != nil
            else { throw failed }
            try writer.send(["event": event, "data": text])
          }
        } else if let answer = frame["result"] as? Object {
          result = answer
        } else {
          throw failed
        }
      }
    }
    ssh.waitUntilExit()
    guard !frames.incomplete, ssh.terminationStatus == 0, let result else { throw failed }
    switch req.op {
    case "exec":
      guard result["exit_code"] is Int, result["duration_ms"] is Int,
        result["timed_out"] is Bool
      else { throw failed }
    case "push_bundle":
      guard let sha = result["baseline"] as? String, sha.utf8.count == 40,
        sha.allSatisfy(\.isHexDigit)
      else { throw failed }
      try Library.save(sha, at: baseline)
      return ControlReply()
    default:
      guard result["files_changed"] is [String], result["checkpoints"] is [String],
        result["trace_jsonl"] is String, result["diff"] is String
      else { throw failed }
    }
    return ControlReply(result)
  }
}
