// SPDX-License-Identifier: Apache-2.0
import Foundation
import Virtualization
import Darwin

func configuration(_ m: Machine, fresh: Bool, output: FileHandle) throws -> VZVirtualMachineConfiguration {
    let c = VZVirtualMachineConfiguration()
    c.cpuCount = 4
    c.memorySize = 4 * gib
    let platform = VZGenericPlatformConfiguration()
    let identifier = m.path("platform")
    if fresh {
        try platform.machineIdentifier.dataRepresentation.write(to: identifier, options: .withoutOverwriting)
    } else {
        guard let saved = VZGenericMachineIdentifier(dataRepresentation: try Data(contentsOf: identifier))
        else { throw Failure("Invalid platform ID") }
        platform.machineIdentifier = saved
    }
    c.platform = platform
    let efi = VZEFIBootLoader()
    let store = m.path("efi")
    efi.variableStore = fresh ? try VZEFIVariableStore(creatingVariableStoreAt: store) : VZEFIVariableStore(url: store)
    c.bootLoader = efi
    let block = VZVirtioBlockDeviceConfiguration(attachment: try VZDiskImageStorageDeviceAttachment(url: m.disk, readOnly: false))
    try VZVirtioBlockDeviceConfiguration.validateBlockDeviceIdentifier("SAOS-INSTANCE")
    block.blockDeviceIdentifier = "SAOS-INSTANCE"
    c.storageDevices = [block]
    if fresh {
        let seed = try VZDiskImageStorageDeviceAttachment(url: m.path("seed.img"), readOnly: true)
        c.storageDevices.append(VZUSBMassStorageDeviceConfiguration(attachment: seed))
    }
    let console = VZVirtioConsoleDeviceSerialPortConfiguration()
    console.attachment = VZFileHandleSerialPortAttachment(fileHandleForReading: nil, fileHandleForWriting: output)
    c.serialPorts = [console]
    c.entropyDevices = [VZVirtioEntropyDeviceConfiguration()]
    c.socketDevices = [VZVirtioSocketDeviceConfiguration()]
    if m.online {
        let net = VZVirtioNetworkDeviceConfiguration()
        net.attachment = VZNATNetworkDeviceAttachment()
        c.networkDevices = [net]
    }
    try c.validate()
    return c
}

final class Runner: NSObject, VZVirtualMachineDelegate {
    let machine: Machine
    let vm: VZVirtualMachine
    let pipe = Pipe()
    var start = 0.0
    var buffer = Data()
    var bytes = 0
    var pinned = false
    var stopping = false
    var stopTime = 0.0
    var signals: [DispatchSourceSignal] = []
    var elapsed: Double { ProcessInfo.processInfo.systemUptime - start }
    func report(_ line: String) { print(String(format: "[%.3fs] ", elapsed) + line) }

    init(machine: Machine, fresh: Bool) throws {
        self.machine = machine
        let c = try configuration(machine, fresh: fresh, output: pipe.fileHandleForWriting)
        vm = VZVirtualMachine(configuration: c)
        super.init()
        vm.delegate = self
        print("Configuration validated. NICs=\(c.networkDevices.count) storage=\(c.storageDevices.count)")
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
            if data.isEmpty { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { [weak self] in self?.consume(data) }
        }
        start = ProcessInfo.processInfo.systemUptime
        vm.start { result in
            switch result {
            case .failure(let error): print("VZ start failed: \(error.localizedDescription)"); exit(1)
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
            for event in ["Linux version ", "Booting Linux", "Run /init as init process", "Mounted root",
                          "Kernel panic", "SuperagentOS 0.6.0", "SAOS-INSTANCE", "Waiting for removable",
                          "Found one SAOS_SEED", "Refusing a non-removable seed", "Missing or ambiguous",
                          "Operator key enrolled", "Failed to start saos-enroll", "Reached target Multi-User",
                          "CHANGED: partition", "resize2fs ", "Power down"] where line.contains(event) {
                report(event)
            }
            for hint in ["hvc0", "ttyAMA0", "virtio_blk", "virtio_console", "saos-enroll.service",
                         "No operator key", "usb-storage", "Removable Disk", "Attached SCSI disk",
                         "login:", "sshd-vsock.socket", "Failed to mount", "SAOS_SEED", "EXT4-fs",
                         "VFS:", "emergency mode", "saos-host", "systemd[1]: Detected virtualization"] where line.contains(hint) {
                report(hint)
            }
            if line.hasPrefix("SAOS_HOST_KEY ") {
                do {
                    let key = try publicKey(String(line.dropFirst("SAOS_HOST_KEY ".count)))
                    let pin = Data("saos-instance \(key)\n".utf8)
                    let known = machine.path("known")
                    if FileManager.default.fileExists(atPath: known.path) {
                        try check(try Data(contentsOf: known) == pin, "Guest host key changed")
                    } else {
                        try pin.write(to: known, options: .withoutOverwriting)
                    }
                    pinned = true
                    report("Trusted console host key verified")
                } catch { report("Host key rejected"); shutdown() }
            }
        }
        if buffer.count > 65536 { buffer = Data([0]) }
    }

    func tick() {
        if stopping { return }
        report("Console bytes=\(bytes) pinned=\(pinned)")
        if elapsed >= 115 { shutdown(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { self.tick() }
    }

    func shutdown() {
        if stopping { return }
        do {
            try vm.requestStop()
            stopping = true
            stopTime = elapsed
            report("Requested guest shutdown")
            DispatchQueue.main.asyncAfter(deadline: .now()+40) {
                self.report("Guest has not stopped. No forced shutdown requested.")
            }
        } catch { report("Guest stop unavailable: \(error.localizedDescription)") }
    }

    func guestDidStop(_ virtualMachine: VZVirtualMachine) {
        report("Guest stopped. Shutdown seconds=\(elapsed - stopTime)")
        exit(pinned ? 0 : 2)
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
        setbuf(stdout, nil)
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            try check(VZVirtualMachine.isSupported, "Virtualization is unavailable")
            print("Virtualization supported. CPUs=\(ProcessInfo.processInfo.processorCount) RAM=\(ProcessInfo.processInfo.physicalMemory / gib) GiB")
            if args == ["check"] { return }
            try check(args == ["stock"] || args == ["hvc"], "Usage: saos-mac check | stock | hvc")
            _ = try metadata(root, directory: true)
            let machines = root.appending(path: "Machines")
            if mkdir(machines.path, 0o700) != 0 { _ = try metadata(machines, directory: true) }
            let machine = try Machine.create(hvc: args == ["hvc"], online: false)
            let runner = try Runner(machine: machine, fresh: true)
            runner.launch()
            dispatchMain()
        } catch { print("Error: \(error)"); exit(1) }
    }
}
