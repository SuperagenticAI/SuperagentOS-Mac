// SPDX-License-Identifier: Apache-2.0
import ControlWire
import Foundation
import Virtualization

extension Workspace {
  var controlDrained: Bool {
    server.drained && disposable.isEmpty && removals.isEmpty
  }

  func launchControl() {
    controlEnabled = !UserDefaults.standard.bool(forKey: "DisableLocalControl")
    if !controlEnabled {
      // Recover a previous interrupted shutdown without opening a socket.
      try? Library.claimDisposables().close()
    }
    resumeControl()
  }

  func resumeControl() {
    guard controlEnabled && !controlActive && !quitting else { return }
    do {
      if disposableLease == nil { disposableLease = try Library.claimDisposables() }
      let path =
        ProcessInfo.processInfo.environment["SAOS_MAC_CONTROL_SOCK"]
        ?? Library.home.appending(path: "control.sock").path
      try server.start(path) { [weak self] request, writer in
        guard let self else { throw Wire.disconnected }
        return try await self.handle(request, writer)
      }
      controlActive = true
    } catch {
      server.stop()
      self.error = "Local control unavailable. " + error.localizedDescription
    }
  }

  func setControl(_ enabled: Bool) {
    UserDefaults.standard.set(!enabled, forKey: "DisableLocalControl")
    controlEnabled = enabled
    if enabled { resumeControl() } else { stopControl() }
  }

  func stopControl() {
    controlActive = false
    server.stop()
    for item in disposable.values {
      Task { try? await self.destroy(item) }
    }
  }

  private func row(_ runtime: Runtime) -> Object {
    let m = runtime.machine
    return [
      "id": m.id.uuidString, "name": m.name, "network": m.online ? "nat" : "offline",
      "power": runtime.power == .running ? "running" : "stopped", "os_version": m.version,
      "cpus": m.cpus, "memory_gib": m.memoryGiB, "disk_gib": m.diskGiB,
    ]
  }

  private func transition(_ item: Runtime, start: Bool) async throws {
    guard removals[item.id] == nil, changing.insert(item.id).inserted else {
      throw ControlFailure("machine_busy", "Machine is changing state.")
    }
    defer { changing.remove(item.id) }
    if start {
      guard item.power != .stopping else {
        throw ControlFailure("machine_busy", "Shutdown in progress.")
      }
      if item.power == .stopped { item.start() }
    } else {
      item.cancelRestart()
      item.stop()
    }
    let deadline = ContinuousClock.now + .seconds(start ? 125 : 55)
    while item.power != (start ? .running : .stopped) {
      guard ContinuousClock.now < deadline, !item.canForceStop,
        !(start && item.power == .stopped)
      else {
        throw ControlFailure("transition_failed", "Check machine status in SuperagentOS.")
      }
      try await Task.sleep(for: .milliseconds(50))
    }
  }

  private func destroy(_ item: Runtime) async throws {
    guard item.machine.ephemeral == true, disposable[item.id] === item else {
      throw ControlFailure("not_ephemeral", "Only disposable machines can be destroyed.")
    }
    if let removal = removals[item.id] { return try await removal.value }
    // Once disposal begins, a disappearing client must not interrupt shutdown or deletion.
    let task = Task {
      item.cancelRestart()
      if item.power == .running { item.stop() }
      let abortAt = ContinuousClock.now + .seconds(item.power == .starting ? 0 : 5)
      let deadline = ContinuousClock.now + .seconds(55)
      while item.power != .stopped {
        if ContinuousClock.now >= abortAt { item.abortDisposable() }
        guard ContinuousClock.now < deadline else {
          throw ControlFailure("stop_failed", "Disposable shutdown stalled.")
        }
        try await Task.sleep(for: .milliseconds(50))
      }
      try Library.discard(item.machine)
      disposable[item.id] = nil
    }
    removals[item.id] = task
    defer { removals[item.id] = nil }
    try await task.value
  }

  private func createDisposable(_ request: ControlRequest) async throws -> ControlReply {
    guard let image = try Library.current(), image.digest == Images.diskSHA256 else {
      throw ControlFailure("image_missing", "Download the official v0.6.1 Apple image first.")
    }
    let p = request.params
    let spec = NewMachine(
      name: p["name"] as? String ?? "Verifier",
      cpus: p["cpus"] as? Int ?? 4, memoryGiB: p["memory_gib"] as? Int ?? 4,
      online: p["network"] as? String == "nat")
    let clone = Task.detached {
      try Library.create(spec, image: image, ephemeral: true, report: { _ in })
    }
    let machine = try await withTaskCancellationHandler {
      try await clone.value
    } onCancel: {
      clone.cancel()
    }
    let item = Runtime(machine)
    disposable[machine.id] = item
    do {
      try Task.checkCancellation()
      guard controlActive && !quitting else { throw Wire.disconnected }
      try await transition(item, start: true)
      try Task.checkCancellation()
      return ControlReply(["machine": item.id.uuidString]) { [weak self] in
        try? await self?.destroy(item)
      }
    } catch {
      try await destroy(item)
      throw error
    }
  }

  func handle(_ req: ControlRequest, _ writer: ControlWriter) async throws -> ControlReply {
    try Task.checkCancellation()
    guard controlActive && !quitting else { throw Wire.disconnected }
    switch req.op {
    case "ping":
      let version =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
      return ControlReply([
        "protocol": Wire.version, "app_version": version ?? "0.2.0", "os_version": Images.version,
      ])
    case "list": return ControlReply(["machines": (items + Array(disposable.values)).map(row)])
    case "ephemeral_create": return try await createDisposable(req)
    default: break
    }
    guard let id = UUID(uuidString: req.machine),
      let item = disposable[id] ?? items.first(where: { $0.id == id })
    else {
      throw ControlFailure("unknown_machine", "Use a machine ID from list.")
    }
    switch req.op {
    case "status": return ControlReply(row(item))
    case "start", "stop":
      try await transition(item, start: req.op == "start")
      return ControlReply()
    case "ephemeral_destroy":
      try await destroy(item)
      return ControlReply()
    default:
      guard item.power == .running, removals[id] == nil else {
        throw ControlFailure("machine_stopped", "Start the selected machine.")
      }
      let key = id.uuidString + "/" + req.space
      let sync = req.op != "exec"
      if sync && !syncing.insert(key).inserted {
        throw ControlFailure("space_busy", "Space is already syncing.")
      }
      defer { if sync { syncing.remove(key) } }
      let channel = try await item.controlChannel()
      defer { channel.close() }
      return try await GuestSession().run(
        req, machine: item.machine, socket: channel.fileDescriptor, writer: writer)
    }
  }

  #if DEBUG
    // The integration driver supplies a unique library with only a read-only image clone.
    func runControlFixture() async {
      do {
        guard let image, image.digest == Images.diskSHA256, error == nil,
          Library.home.path.hasPrefix("/private/tmp/saos-control-")
        else {
          throw Failure("Missing isolated fixture image.")
        }
        if items.isEmpty {
          let m = try await Task.detached {
            try Library.create(NewMachine(name: "Integration"), image: image, report: { _ in })
          }.value
          items = [Runtime(m)]
        }
        controlEnabled = true
        resumeControl()
        guard controlActive else { throw Failure(error ?? "Test server failed.") }
        FileHandle.standardInput.readabilityHandler = { f in
          _ = f.availableData
          f.readabilityHandler = nil
          Task { @MainActor in
            for item in self.items { item.stop() }
            self.stopControl()
            while !self.controlDrained || self.items.contains(where: { $0.power != .stopped }) {
              try? await Task.sleep(for: .milliseconds(100))
            }
            NSApp.terminate(nil)
          }
        }
      } catch {
        FileHandle.standardError.write(Data("control test: \(error.localizedDescription)\n".utf8))
        exit(1)
      }
    }
  #endif
}
