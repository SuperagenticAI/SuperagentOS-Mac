// SPDX-License-Identifier: Apache-2.0
import AppKit
@preconcurrency import Virtualization

enum Power: String {
  case stopped = "Stopped"
  case starting = "Starting"
  case running = "Running"
  case stopping = "Stopping"
}

@MainActor
final class Runtime: NSObject, ObservableObject, @preconcurrency VZVirtualMachineDelegate,
  Identifiable
{
  @Published private(set) var machine: Machine
  @Published private(set) var power: Power = .stopped
  @Published private(set) var canForceStop = false
  @Published private(set) var stage = ""
  @Published private(set) var since = Date()
  @Published var issue: String?
  @Published private(set) var terminal: ConsoleWindow?
  nonisolated let id: UUID
  var needsNewClone: Bool { power == .stopped && machine.provisioning == .enrolling }
  private var vm: VZVirtualMachine?
  private var console: Pipe?
  private var lock: FileHandle?
  private var lines = Data()
  private var authenticatedConsole = false
  private var restartRequested = false
  private var timeout: Task<Void, Never>?
  private var boot = UUID()
  private var cancelRequested = false

  init(_ record: Machine) {
    machine = record
    id = record.id
    super.init()
    if needsNewClone { issue = Self.provisioningMessage }
  }

  static let provisioningMessage =
    "Enrollment did not return a trusted identity. This disk has been kept. Create a fresh machine with a compatible image."

  func rename(_ name: String) throws {
    _ = try metadata(machine.dir, directory: true)
    let renameLock = try lock == nil ? machine.lock() : nil
    defer { try? renameLock?.close() }
    try machine.verifyRecord()
    var updated = machine
    updated.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    try check(!updated.name.isEmpty && updated.name.count <= 64, "Use a name with 1–64 characters.")
    try updated.save()
    machine = updated
    terminal?.window.title = updated.name
  }

  func start() {
    guard power == .stopped, !needsNewClone else { return }
    issue = nil
    power = .starting
    since = Date()
    stage = "Configuring virtual hardware"
    authenticatedConsole = false
    cancelRequested = false
    boot = UUID()
    let generation = boot
    do {
      try check(VZVirtualMachine.isSupported, "Apple virtualization is unavailable on this Mac.")
      _ = try metadata(machine.dir, directory: true)
      lock = try machine.lock()
      try machine.verifyRecord()
      try machine.checkFiles()
      let fresh = machine.provisioning == .prepared
      let pipe = Pipe()
      console = pipe
      let config = try configuration(
        machine, fresh: fresh, output: pipe.fileHandleForWriting,
        cpus: machine.cpus, memory: UInt64(machine.memoryGiB) * gib)
      let instance = VZVirtualMachine(configuration: config)
      vm = instance
      instance.delegate = self
      lines.removeAll()
      pipe.fileHandleForReading.readabilityHandler = { [weak self] file in
        let data = file.availableData
        guard !data.isEmpty else {
          file.readabilityHandler = nil
          return
        }
        DispatchQueue.main.sync {
          guard let self, self.boot == generation else { return }
          self.consume(data)
        }
      }
      // A crash after handoff must never reopen first boot.
      if fresh { machine.provisioning = .enrolling }
      machine.lastStarted = Date()
      try machine.save()
      stage = "Starting EFI"
      instance.start { [weak self] result in
        guard let self, self.boot == generation else { return }
        switch result {
        case .failure(let error): self.finished(error.localizedDescription)
        case .success:
          if self.cancelRequested {
            self.stop()
            return
          }
          if !self.authenticatedConsole { self.stage = "Booting the Linux kernel" }
        }
      }
      timeout = Task { [weak self] in
        try? await Task.sleep(for: .seconds(120))
        guard !Task.isCancelled, let self, self.boot == generation, self.power == .starting else {
          return
        }
        self.fail(
          "Startup timed out during \(self.stage.lowercased()). Check the Apple image and try again."
        )
      }
    } catch { finished(error.localizedDescription) }
  }

  private func consume(_ data: Data) {
    guard power == .starting || power == .running else { return }
    lines.append(data)
    while let index = lines.firstIndex(of: 10) {
      let line = String(decoding: lines[..<index], as: UTF8.self).trimmingCharacters(
        in: CharacterSet(charactersIn: "\r"))
      lines.removeSubrange(...index)
      if !authenticatedConsole {
        if line.contains("Run /init") || line.contains("SuperagentOS") {
          stage = "Starting SuperagentOS"
        }
        if line.contains("resize2fs") { stage = "Expanding the root filesystem" }
        if line.contains("SAOS_SEED") { stage = "Enrolling the machine key" }
        if line.contains("Operator key enrolled") { stage = "Verifying the SSH host key" }
        if line.contains("Refusing a non-removable seed")
          || line.contains("Refusing unsupported enrollment media")
          || line.contains("Missing or ambiguous SAOS_SEED")
          || line.contains("Seed digest rejected") || line.contains("Kernel panic")
        {
          fail("Guest boot or enrollment failed. The machine has been kept.")
          return
        }
      }
      let prefix = "SAOS_HOST_KEY "
      if line.hasPrefix(prefix) {
        do {
          let first = machine.provisioning == .enrolling
          try machine.pin(String(line.dropFirst(prefix.count)), fresh: first)
          if first {
            machine.provisioning = .pinned
            try machine.save()
          }
          if !authenticatedConsole {
            authenticatedConsole = true
            stage = "Authenticating over VSOCK"
            probe(boot)
          }
        } catch {
          fail("SSH identity rejected. The saved pin was not replaced.")
          return
        }
      }
    }
    if lines.count > 65536 { lines = Data([0]) }
  }

  private func probe(_ generation: UUID) {
    guard power == .starting, generation == boot,
      let device = vm?.socketDevices.first as? VZVirtioSocketDevice
    else { return }
    let record = machine
    device.connect(toPort: 22) { [weak self] result in
      guard let self, self.boot == generation, self.power == .starting else { return }
      guard case .success(let channel) = result else {
        self.retry(generation)
        return
      }
      let releaseChannel: @MainActor @Sendable () -> Void = { channel.close() }
      let fd = channel.fileDescriptor
      DispatchQueue.global(qos: .userInitiated).async {
        let result = try? ssh(
          record, socket: fd,
          command: "test -w /work && command -v saos >/dev/null && echo SAOS_READY")
        DispatchQueue.main.async {
          releaseChannel()
          guard self.boot == generation && self.power == .starting else { return }
          if result?.changed == true {
            self.fail("SSH host identity changed. Connection refused.")
            return
          }
          guard result?.status == 0, result?.output.contains("SAOS_READY") == true else {
            self.retry(generation)
            return
          }
          self.machine.provisioning = .ready
          do { try self.machine.save() } catch {
            self.fail("Could not save provisioning state.")
            return
          }
          self.timeout?.cancel()
          self.stage = ""
          self.power = .running
        }
      }
    }
  }

  private func retry(_ generation: UUID) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.probe(generation) }
  }

  func controlChannel() async throws -> VZVirtioSocketConnection {
    guard power == .running, let device = vm?.socketDevices.first as? VZVirtioSocketDevice else {
      throw Failure("Machine is not running.")
    }
    let generation = boot
    let channel: VZVirtioSocketConnection = try await withCheckedThrowingContinuation {
      continuation in
      device.connect(toPort: 22) { continuation.resume(with: $0) }
    }
    guard generation == boot, power == .running, !Task.isCancelled else {
      channel.close()
      throw Failure("Machine stopped.")
    }
    return channel
  }

  func connect() {
    guard power == .running, let device = vm?.socketDevices.first as? VZVirtioSocketDevice else {
      return
    }
    if let terminal {
      terminal.show()
      return
    }
    let generation = boot
    device.connect(toPort: 22) { [weak self] result in
      guard let self, self.boot == generation, self.power == .running, self.terminal == nil else {
        return
      }
      do {
        let channel = try result.get()
        let term = try ConsoleWindow(self.machine, channel: channel)
        self.terminal = term
        term.onClose = { [weak self] in self?.terminal = nil }
        self.issue = nil
        term.show()
      } catch { self.issue = "Could not open a terminal. \(error.localizedDescription)" }
    }
  }

  private func fail(_ reason: String) {
    issue = reason
    stop()
  }

  func stop(restart: Bool = false) {
    guard let vm, power == .running || power == .starting else { return }
    restartRequested = restart && power == .running
    if vm.state == .starting {
      cancelRequested = true
      stage = "Waiting to shut down"
      return
    }
    do {
      try vm.requestStop()
      awaitShutdown()
    } catch { issue = "Could not request a clean shutdown. \(error.localizedDescription)" }
  }

  func awaitShutdown() {
    guard power == .running || power == .starting else { return }
    terminal?.window.close()
    power = .stopping
    stage = restartRequested ? "Stopping before restart" : "Shutting down safely"
    since = Date()
    timeout?.cancel()
    let generation = boot
    timeout = Task { [weak self] in
      try? await Task.sleep(for: .seconds(45))
      guard !Task.isCancelled, let self, self.boot == generation, self.power == .stopping
      else { return }
      self.stage = "Waiting for shutdown"
      self.issue = "The guest hasn’t shut down. You can keep waiting or force it to stop."
      self.canForceStop = true
    }
  }

  // Called only after explicit confirmation. Keep the lock until VZ confirms a terminal state.
  func forceStop() {
    guard canForceStop, power == .stopping else { return }
    stopImmediately()
  }

  // A discarded verifier may still be in EFI and unable to handle ACPI shutdown.
  func abortDisposable() {
    guard machine.ephemeral == true, vm?.canStop == true else { return }
    if power != .stopping { awaitShutdown() }
    stopImmediately()
  }

  private var stoppingImmediately = false
  private func stopImmediately() {
    guard let vm, !stoppingImmediately else { return }
    guard vm.canStop else {
      issue = "The virtual machine is changing state. Wait for shutdown to finish or try again."
      return
    }
    canForceStop = false
    stoppingImmediately = true
    restartRequested = false
    issue = nil
    stage = "Forcing shutdown"
    let generation = boot
    vm.stop { [weak self] error in
      guard let self, self.boot == generation, let current = self.vm else { return }
      self.stoppingImmediately = false
      if let error, current.state != .stopped {
        if current.state == .error {
          self.finished(error.localizedDescription)
          return
        }
        self.stage = "Waiting for shutdown"
        self.issue = "Force Stop failed. \(error.localizedDescription)"
        self.canForceStop = true
        return
      }
      self.finished(nil)
    }
  }

  func cancelRestart() { restartRequested = false }

  private func finished(_ error: String?) {
    stoppingImmediately = false
    let restart = restartRequested && error == nil
    restartRequested = false
    if canForceStop { issue = nil }
    canForceStop = false
    boot = UUID()
    timeout?.cancel()
    terminal?.window.close()
    console?.fileHandleForReading.readabilityHandler = nil
    console = nil
    vm?.delegate = nil
    vm = nil
    lock = nil
    stage = ""
    power = .stopped
    if let error { issue = error }
    if needsNewClone { issue = Self.provisioningMessage }
    if restart { start() }
  }

  func guestDidStop(_ virtualMachine: VZVirtualMachine) {
    guard virtualMachine === vm else { return }
    finished(nil)
  }
  func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
    guard virtualMachine === vm else { return }
    finished(error.localizedDescription)
  }
}
