// SPDX-License-Identifier: Apache-2.0
import ControlWire
import Darwin
import Foundation

struct ControlRequest {
  let received = DispatchTime.now()
  let op: String
  let params: Object
  var machine: String { params["machine"] as? String ?? "" }
  var space: String { params["space"] as? String ?? "" }

  static func number(_ value: Any?) -> Double? {
    guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite
    else { return nil }
    return n.doubleValue
  }

  init(_ object: Object) throws {
    guard object["protocol"] as? String == Wire.version else {
      throw ControlFailure("invalid_protocol", "Expected saos-control/v1.")
    }
    guard let id = object["id"] as? String, UUID(uuidString: id) != nil, id.utf8.count == 36 else {
      throw ControlFailure("invalid_id", "Expected a UUID request ID.")
    }
    guard object.count == 4, let op = object["op"] as? String, let p = object["params"] as? Object
    else { throw ControlFailure() }
    self.op = op
    params = p
    func fields(_ required: Set<String>, _ optional: Set<String> = []) throws {
      guard required.isSubset(of: p.keys), Set(p.keys).isSubset(of: required.union(optional))
      else { throw ControlFailure() }
    }
    func validString(_ value: Any?) -> Bool {
      guard let s = value as? String else { return false }
      return !s.utf8.contains(0)
    }
    for key in ["machine", "space"] where p[key] != nil {
      guard let name = p[key] as? String, name.utf8.count <= 63,
        name.range(of: #"\A[A-Za-z0-9][A-Za-z0-9_.-]{0,62}\z"#, options: .regularExpression) != nil
      else { throw ControlFailure() }
    }
    for key in ["cwd", "name", "base_ref", "stdin_b64", "bundle_b64"] where p[key] != nil {
      guard validString(p[key]) else { throw ControlFailure() }
    }
    switch op {
    case "list", "ping": try fields([])
    case "start", "stop", "status", "ephemeral_destroy": try fields(["machine"])
    case "ephemeral_create":
      try fields(["network"], ["name", "cpus", "memory_gib"])
      guard let network = p["network"] as? String, ["offline", "nat"].contains(network) else {
        throw ControlFailure()
      }
      if let name = p["name"] as? String {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          name.count <= 64, !name.contains(where: \.isNewline)
        else { throw ControlFailure() }
      }
      for key in ["cpus", "memory_gib"] where p[key] != nil {
        guard let n = Self.number(p[key]), n.rounded() == n, (1...128).contains(n) else {
          throw ControlFailure()
        }
      }
    case "exec":
      try fields(
        ["machine", "argv"], ["cwd", "space", "env", "stdin_b64", "timeout_sec", "stream"])
      guard let argv = p["argv"] as? [String], let first = argv.first, !first.isEmpty,
        argv.allSatisfy({ validString($0) })
      else { throw ControlFailure() }
      if let val = p["stream"] {
        guard CFGetTypeID(val as CFTypeRef) == CFBooleanGetTypeID() else { throw ControlFailure() }
      }
      if let val = p["timeout_sec"] {
        guard let n = Self.number(val), n > 0, n <= 86400 else { throw ControlFailure() }
      }
      if let val = p["env"] {
        guard let env = val as? [String: String],
          Set(env.keys).isSubset(of: ["LANG", "LC_ALL", "TERM", "NO_COLOR"]),
          env.values.allSatisfy({ validString($0) })
        else { throw ControlFailure() }
      }
    case "push_bundle": try fields(["machine", "space", "bundle_b64"], ["base_ref"])
    case "pull_diff": try fields(["machine", "space"], ["base_ref"])
    default: throw ControlFailure("unknown_operation", "Unsupported control operation.")
    }
  }
}

struct ControlReply {
  let result: Object
  let discarded: (@MainActor () async -> Void)?
  init(_ result: Object = [:], discarded: (@MainActor () async -> Void)? = nil) {
    self.result = result
    self.discarded = discarded
  }
}

// Only the request worker writes to the socket. All identifiers are assigned by the host.
final class ControlWriter: @unchecked Sendable {
  let fd: Int32
  var id = ""
  private var sent = 0
  init(_ fd: Int32) { self.fd = fd }

  func send(_ fields: Object) throws {
    var response = fields
    response["id"] = id
    let bytes = try Wire.encode(response)
    let reserve = fields["error"] == nil ? 512 : 0
    guard bytes.count + sent + reserve <= Wire.responseLimit else {
      throw ControlFailure("response_limit", "Control response exceeds 128 MiB.")
    }
    try Wire.writeAll(fd, bytes)
    sent += bytes.count
  }
}

@MainActor
final class ControlServer {
  typealias Handler = (ControlRequest, ControlWriter) async throws -> ControlReply
  private var listener: DispatchSourceRead?
  private var clients: [Int32: Task<Void, Never>] = [:]
  private var unlinkSocket: (() -> Void)?
  var drained: Bool { clients.isEmpty }

  func start(_ path: String, handler: @escaping Handler) throws {
    let endpoint = try Endpoint(path)
    let (fd, identity) = try endpoint.bindListener()
    unlinkSocket = { try? endpoint.remove(identity) }
    let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
    source.setCancelHandler { close(fd) }
    source.setEventHandler { [weak self] in
      guard let self, self.listener != nil else { return }
      for _ in 0..<32 {
        let client = accept(fd, nil, nil)
        guard client >= 0 else { break }
        guard self.clients.count < 64, (try? Endpoint.checkPeer(client)) != nil,
          fcntl(client, F_SETFD, FD_CLOEXEC) == 0, fcntl(client, F_SETFL, 0) == 0
        else {
          close(client)
          continue
        }
        var noPipe: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noPipe, 4)
        var timeout = timeval(tv_sec: 60, tv_usec: 0)
        for opt in [SO_RCVTIMEO, SO_SNDTIMEO] {
          setsockopt(client, SOL_SOCKET, opt, &timeout, socklen_t(MemoryLayout<timeval>.size))
        }
        self.clients[client] = Task { [self] in
          let work = Task.detached { await Self.serve(client, handler) }
          await withTaskCancellationHandler {
            await work.value
          } onCancel: {
            work.cancel()
          }
          close(client)
          self.clients[client] = nil
        }
      }
    }
    listener = source
    source.resume()
  }

  func stop() {
    listener?.cancel()
    listener = nil
    unlinkSocket?()
    unlinkSocket = nil
    for (fd, task) in clients {
      shutdown(fd, SHUT_RDWR)
      task.cancel()
    }
  }

  nonisolated private static func serve(_ fd: Int32, _ handler: @escaping Handler) async {
    let writer = ControlWriter(fd)
    do {
      // A slowly fragmented request must not park the Swift cooperative executor.
      let object: Object = try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
          continuation.resume(with: Result { try Wire.decode(Lines.readRequest(fd)) })
        }
      }
      if let id = object["id"] as? String, id.utf8.count <= 128 { writer.id = id }
      let req = try ControlRequest(object)
      try Task.checkCancellation()
      // After one request, either EOF or another byte invalidates the connection.
      let watchFD = fcntl(fd, F_DUPFD_CLOEXEC, 0)
      guard watchFD >= 0 else { throw Wire.disconnected }
      let watch = DispatchSource.makeReadSource(fileDescriptor: watchFD, queue: .global())
      let operation = Task {
        try Task.checkCancellation()
        return try await handler(req, writer)
      }
      watch.setEventHandler {
        operation.cancel()
        shutdown(watchFD, SHUT_RDWR)
      }
      watch.setCancelHandler { close(watchFD) }
      watch.resume()
      defer { watch.cancel() }
      let answer = try await withTaskCancellationHandler {
        try await operation.value
      } onCancel: {
        operation.cancel()
      }
      do {
        try Task.checkCancellation()
        var state = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard !operation.isCancelled, poll(&state, 1, 0) == 0 else { throw Wire.disconnected }
        try writer.send(["ok": true, "result": answer.result])
      } catch {
        await answer.discarded?()
        throw error
      }
    } catch {
      let failure =
        error as? ControlFailure
        ?? ControlFailure("operation_failed", "Could not complete the operation.")
      try? writer.send(["ok": false, "error": ["code": failure.code, "message": failure.message]])
    }
  }
}
