// SPDX-License-Identifier: Apache-2.0
import ControlWire
import Darwin
import Foundation

let usage = """
  Usage: saos-mac ping | list | control
         saos-mac status|start|stop MACHINE
         saos-mac exec MACHINE [--space SPACE] [--cwd DIR] [--timeout SEC] -- COMMAND [ARG ...]
  """
let invalid = ControlFailure("usage", usage)

func parameters(_ op: String, _ args: [String]) throws -> Object {
  switch op {
  case "ping", "list":
    guard args.isEmpty else { throw invalid }
    return [:]
  case "status", "start", "stop":
    guard args.count == 1 else { throw invalid }
    return ["machine": args[0]]
  case "exec":
    guard let machine = args.first else { throw invalid }
    var params: Object = ["machine": machine, "stream": true]
    var remaining = args.dropFirst()
    while remaining.first != "--" {
      guard let flag = remaining.popFirst(), let value = remaining.popFirst() else { throw invalid }
      switch flag {
      case "--space": params["space"] = value
      case "--cwd": params["cwd"] = value
      case "--timeout":
        guard let sec = Double(value), sec.isFinite, sec > 0 else { throw invalid }
        params["timeout_sec"] = sec
      default: throw invalid
      }
    }
    guard remaining.count > 1 else { throw invalid }
    params["argv"] = Array(remaining.dropFirst())
    if isatty(STDIN_FILENO) == 0 {
      var input = Data()
      while let block = try FileHandle.standardInput.read(upToCount: 65536), !block.isEmpty {
        input.append(block)
        guard input.count <= Wire.responseLimit else {
          throw ControlFailure("too_large", "stdin exceeds 128 MiB.")
        }
      }
      params["stdin_b64"] = input.base64EncodedString()
    }
    return params
  default: throw invalid
  }
}

func run(_ args: [String]) throws -> Int32 {
  guard let op = args.first else { throw invalid }
  let bridge = op == "control"
  let id = UUID().uuidString
  var request: Data
  if bridge {
    guard args.count == 1 else { throw invalid }
    request = try Lines.readRequest(STDIN_FILENO)
    request.append(10)
  } else {
    request = try Wire.encode([
      "protocol": Wire.version, "id": id, "op": op,
      "params": try parameters(op, Array(args.dropFirst())),
    ])
  }
  let fd = try Endpoint().connect()
  defer { close(fd) }
  try Wire.writeAll(fd, request)
  var reader = Lines(limit: Wire.responseLimit)
  var exitCode: Int32?
  var bytes = [UInt8](repeating: 0, count: 65536)
  while exitCode == nil {
    let n = read(fd, &bytes, bytes.count)
    if n < 0 && errno == EINTR { continue }
    guard n > 0 else { throw Wire.disconnected }
    try reader.feed(Data(bytes.prefix(n))) { line in
      if bridge {
        let frame = try Wire.decode(line)
        try Wire.writeAll(STDOUT_FILENO, line + Data([10]))
        if frame["ok"] != nil { exitCode = 0 }
        return
      }
      let frame = try Wire.decode(line)
      guard frame["id"] as? String == id else { throw Wire.disconnected }
      if let event = frame["event"] as? String {
        if event == "progress" { return }
        guard ["stdout", "stderr"].contains(event), let encoded = frame["data"] as? String,
          let data = Data(base64Encoded: encoded)
        else { throw Wire.disconnected }
        try Wire.writeAll(event == "stdout" ? STDOUT_FILENO : STDERR_FILENO, data)
      } else if frame["ok"] as? Bool == true, let result = frame["result"] as? Object {
        if op == "exec" {
          guard let code = result["exit_code"] as? Int32 else { throw Wire.disconnected }
          exitCode = result["timed_out"] as? Bool == true ? 124 : (code < 0 ? 128 - code : code)
        } else {
          try Wire.writeAll(STDOUT_FILENO, Wire.encode(result))
          exitCode = 0
        }
      } else {
        let error = frame["error"] as? Object
        throw ControlFailure(
          "request_failed", error?["message"] as? String ?? "Control request failed.")
      }
    }

  }
  return exitCode ?? 1
}

signal(SIGPIPE, SIG_IGN)
do {
  let args = Array(CommandLine.arguments.dropFirst())
  if args == ["--help"] {
    print(usage)
    exit(0)
  }
  exit(try run(args))
} catch {
  FileHandle.standardError.write(Data("saos-mac: \(error.localizedDescription)\n".utf8))
  exit(1)
}
