import Darwin
// SPDX-License-Identifier: Apache-2.0
import Foundation
import Virtualization

func configuration(_ m: Machine, fresh: Bool, output: FileHandle) throws
  -> VZVirtualMachineConfiguration
{
  let c = VZVirtualMachineConfiguration()
  c.cpuCount = 4
  c.memorySize = 4 * gib
  let platform = VZGenericPlatformConfiguration()
  let identifier = m.path("platform")
  if fresh {
    try platform.machineIdentifier.dataRepresentation.write(
      to: identifier, options: .withoutOverwriting)
  } else {
    guard
      let saved = VZGenericMachineIdentifier(dataRepresentation: try Data(contentsOf: identifier))
    else { throw Failure("Invalid platform ID") }
    platform.machineIdentifier = saved
  }
  c.platform = platform
  let efi = VZEFIBootLoader()
  let store = m.path("efi")
  efi.variableStore =
    fresh ? try VZEFIVariableStore(creatingVariableStoreAt: store) : VZEFIVariableStore(url: store)
  c.bootLoader = efi
  let block = VZVirtioBlockDeviceConfiguration(
    attachment: try VZDiskImageStorageDeviceAttachment(url: m.disk, readOnly: false))
  try VZVirtioBlockDeviceConfiguration.validateBlockDeviceIdentifier("SAOS-INSTANCE")
  block.blockDeviceIdentifier = "SAOS-INSTANCE"
  c.storageDevices = [block]
  if fresh {
    let seed = try VZDiskImageStorageDeviceAttachment(url: m.path("seed.img"), readOnly: true)
    c.storageDevices.append(VZUSBMassStorageDeviceConfiguration(attachment: seed))
  }
  let console = VZVirtioConsoleDeviceSerialPortConfiguration()
  console.attachment = VZFileHandleSerialPortAttachment(
    fileHandleForReading: nil, fileHandleForWriting: output)
  c.serialPorts = [console]
  c.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
  c.socketDevices = [VZVirtioSocketDeviceConfiguration()]
  if m.online {
    let net = VZVirtioNetworkDeviceConfiguration()
    net.attachment = VZNATNetworkDeviceAttachment()
    c.networkDevices = [net]
  }
  try check(
    c.networkDevices.count == (m.online ? 1 : 0) && c.directorySharingDevices.isEmpty
      && c.audioDevices.isEmpty && c.keyboards.isEmpty && c.pointingDevices.isEmpty
      && c.graphicsDevices.isEmpty, "Unexpected device exposure")
  try c.validate()
  return c
}

final class Runner: NSObject, VZVirtualMachineDelegate {
  let machine: Machine
  let vm: VZVirtualMachine
  let fresh: Bool
  let lock: FileHandle
  let pipe = Pipe()
  var start = 0.0
  var buffer = Data()
  var events = Set<String>()
  var bytes = 0
  var pinned = false
  var passed = false
  var stopping = false
  var stopTime = 0.0
  var signals: [DispatchSourceSignal] = []
  var elapsed: Double { ProcessInfo.processInfo.systemUptime - start }
  func report(_ line: String) { print(String(format: "[%.3fs] ", elapsed) + line) }

  init(machine: Machine, fresh: Bool) throws {
    self.machine = machine
    self.fresh = fresh
    lock = try machine.lock()
    let c = try configuration(machine, fresh: fresh, output: pipe.fileHandleForWriting)
    vm = VZVirtualMachine(configuration: c)
    super.init()
    vm.delegate = self
    print(
      "Configuration validated. NICs=\(c.networkDevices.count) storage=\(c.storageDevices.count)")
  }

  func launch() {
    for sig in [SIGINT, SIGTERM] {
      signal(sig, SIG_IGN)
      let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
      source.setEventHandler { self.shutdown() }
      signals.append(source)
      source.resume()
    }
    pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
      let data = handle.availableData
      if data.isEmpty {
        handle.readabilityHandler = nil
        return
      }
      DispatchQueue.main.sync { [weak self] in self?.consume(data) }
    }
    start = ProcessInfo.processInfo.systemUptime
    vm.start { result in
      switch result {
      case .failure(let error):
        print("VZ start failed: \(error.localizedDescription)")
        exit(1)
      case .success:
        self.report("VZ running. Waiting for guest evidence.")
        self.tick()
      }
    }
  }

  func consume(_ data: Data) {
    if bytes == 0 { report("First console bytes") }
    bytes += data.count
    buffer.append(data)
    while let end = buffer.firstIndex(of: 10) {
      let line = String(decoding: buffer[..<end], as: UTF8.self)
        .trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
      buffer.removeSubrange(...end)
      // Never echo arbitrary guest-controlled terminal output.
      for event in [
        "Run /init as init process", "Kernel panic", "SuperagentOS 0.6.0",
        "Found one SAOS_SEED", "Refusing a non-removable seed", "Missing or ambiguous",
        "Operator key enrolled", "Seed digest rejected", "CHANGED: partition",
        "resize2fs ", "hvc0", "ttyAMA0", "No operator key", "Attached SCSI disk",
        "sshd-vsock.socket", "Failed to mount", "EXT4-fs", "emergency mode",
      ] {
        if line.contains(event) && events.insert(event).inserted { report(event) }
      }
      if let range = line.range(of: "SAOS_MEDIA ") {
        let media = String(line[range.upperBound...])
        if media.range(
          of: #"^[a-z0-9-]{1,18} [01] [01] [a-z]{0,10} [0-9]{1,12}$"#, options: .regularExpression)
          != nil
        {
          report("VM RM RO TRAN SIZE = " + media)
        } else {
          report("Unexpected storage inventory")
        }
      }
      if line.contains("Seed digest rejected") || line.contains("Refusing a non-removable seed") {
        report("Enrollment refused. Retain this disk and create a fresh clone.")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.shutdown() }
      }
      if !stopping && line.hasPrefix("SAOS_HOST_KEY ") {
        do {
          try machine.pin(String(line.dropFirst("SAOS_HOST_KEY ".count)), fresh: fresh && !pinned)
          if !pinned {
            pinned = true
            report("Trusted console host key verified")
            probe()
          }
        } catch {
          pinned = false
          passed = false
          report("Host key rejected")
          shutdown()
        }
      }
    }
    if buffer.count > 65536 { buffer = Data([0]) }
  }

  func tick() {
    if stopping { return }
    report("Console bytes=\(bytes) pinned=\(pinned)")
    if elapsed >= (machine.variant == "stock" ? 30 : 115) {
      report(pinned ? "Guest probe timed out" : "No trusted host key. SSH disabled.")
      shutdown()
      return
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { self.tick() }
  }

  func shutdown() {
    if stopping { return }
    do {
      try vm.requestStop()
      stopping = true
      stopTime = elapsed
      report("Requested guest shutdown")
      DispatchQueue.main.asyncAfter(deadline: .now() + 40) {
        self.report("Guest has not stopped. No forced shutdown requested.")
      }
    } catch { report("Guest stop unavailable: \(error.localizedDescription)") }
  }

  func guestDidStop(_ virtualMachine: VZVirtualMachine) {
    guard stopping else {
      report("Unexpected guest shutdown")
      exit(2)
    }
    report("Guest stopped. Shutdown seconds=\(elapsed - stopTime)")
    exit(passed ? 0 : 2)
  }
  func virtualMachine(_ virtualMachine: VZVirtualMachine, didStopWithError error: Error) {
    report("VZ failure: \(error.localizedDescription)")
    exit(1)
  }
}

@main
enum Launcher {
  static func main() {
    umask(0o077)
    signal(SIGPIPE, SIG_IGN)
    setbuf(stdout, nil)
    do {
      var args = Array(CommandLine.arguments.dropFirst())
      let online = args.last == "--online"
      if online {
        args.removeLast()
        print("Apple NAT enabled. Guest may reach the Mac, LAN and internet.")
      }
      try check(VZVirtualMachine.isSupported, "Virtualization is unavailable")
      print(
        "Virtualization supported. CPUs=\(ProcessInfo.processInfo.processorCount) RAM=\(ProcessInfo.processInfo.physicalMemory / gib) GiB"
      )
      if args == ["check"] { return }
      let fresh = args.count == 1 && ["stock", "hvc", "compat", "badseed"].contains(args[0])
      try check(
        fresh || (args.count == 2 && args[0] == "resume"),
        "Usage: saos-mac check | stock | hvc | compat | badseed | resume UUID [--online]")
      _ = try metadata(root, directory: true)
      let machines = root.appending(path: "Machines")
      if mkdir(machines.path, 0o700) != 0 { _ = try metadata(machines, directory: true) }
      let machine =
        try fresh
        ? Machine.create(variant: args[0], online: online)
        : Machine.existing(args[1], online: online)
      let runner = try Runner(machine: machine, fresh: fresh)
      runner.launch()
      dispatchMain()
    } catch {
      print("Error: \(error)")
      exit(1)
    }
  }
}
