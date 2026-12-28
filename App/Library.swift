// SPDX-License-Identifier: Apache-2.0
import Darwin
import Foundation
import Virtualization

struct Machine: Codable, GuestDisk, Identifiable, Equatable {
  enum Provisioning: String, Codable { case prepared, enrolling, pinned, ready }
  let id: UUID
  var name: String
  let online: Bool
  let cpus: Int
  let memoryGiB: Int
  let diskGiB: Int
  let version: String
  let created: Date
  var lastStarted: Date?
  var provisioning = Provisioning.prepared
  var ephemeral: Bool?
  var dir: URL {
    (ephemeral == true ? Library.disposables : Library.machines).appending(path: id.uuidString)
  }
  var manifest: URL { path("machine.json") }
  var usedBytes: Int64 { ((try? metadata(disk).st_blocks) ?? 0) * 512 }
  func save() throws { try Library.save(self, at: manifest) }

  func verifyRecord() throws {
    try check(
      try Library.load(Machine.self, at: manifest) == self,
      "This machine changed in another session. Reopen SuperagentOS before continuing.")
  }

  func checkFiles() throws {
    _ = try metadata(dir, directory: true)
    _ = try metadata(manifest)
    try check(
      (1...32).contains(cpus) && (1...128).contains(memoryGiB) && (8...512).contains(diskGiB),
      "Machine resources are invalid.")
    try check(
      try metadata(disk).st_size == Int64(diskGiB) * Int64(gib), "Machine disk size changed.")
    _ = try metadata(path("id"))
    if provisioning == .prepared {
      let seed = path("seed.img")
      let info = try metadata(seed)
      try check(info.st_size == 8 << 20 && info.st_mode & 0o222 == 0, "Invalid enrollment disk.")
      try check(try metadata(path("id.pub")).st_size <= 4096, "Invalid machine public key.")
      let key = try String(contentsOf: path("id.pub"), encoding: .utf8)
      try check(try Data(contentsOf: seed) == fatSeed(key), "The enrollment disk has changed.")
    } else {
      for file in ["known", "efi", "platform"] { _ = try metadata(path(file)) }
    }
  }
}

struct NewMachine {
  var name = "Agent Mac"
  var cpus = 4
  var memoryGiB = 4
  var diskGiB = 40
  var online = false
  static let cpuLimit = max(
    1,
    min(
      16, VZVirtualMachineConfiguration.maximumAllowedCPUCount,
      ProcessInfo.processInfo.processorCount))
  static let memoryLimit = max(
    2,
    min(
      64, Int(VZVirtualMachineConfiguration.maximumAllowedMemorySize / gib),
      Int(ProcessInfo.processInfo.physicalMemory / (2 * gib))))
}

enum Library {
  static let home: URL = {
    #if DEBUG
      if CommandLine.arguments.contains("--control-test") {
        guard let path = ProcessInfo.processInfo.environment["SAOS_TEST_HOME"],
          path.hasPrefix("/private/tmp/saos-control-"), !path.contains("..")
        else { fatalError("Expected an isolated test home") }
        return URL(fileURLWithPath: path).appending(
          path: "Library/Application Support/SuperagentOS")
      }
      if CommandLine.arguments.contains("--self-test") {
        return URL(fileURLWithPath: "/private/tmp/saos-ui-" + UUID().uuidString)
      }
    #endif
    return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appending(path: "SuperagentOS")
  }()
  static var images: URL { home.appending(path: "Images") }
  static var machines: URL { home.appending(path: "Machines") }
  static var disposables: URL { home.appending(path: "Ephemeral") }
  static var currentImage: URL { images.appending(path: "current.json") }

  static func prepare() throws {
    for path in [home, images, machines, disposables] {
      if mkdir(path.path, 0o700) != 0 { _ = try metadata(path, directory: true) }
    }
  }

  static func scratch(in parent: URL) throws -> URL {
    _ = try metadata(parent, directory: true)
    let folder = parent.appending(path: ".partial-" + UUID().uuidString)
    try check(mkdir(folder.path, 0o700) == 0, "Could not create private storage.")
    return folder
  }

  static func save<T: Encodable>(_ value: T, at url: URL) throws {
    try JSONEncoder().encode(value).write(to: url, options: .atomic)
  }

  static func load<T: Decodable>(_ type: T.Type, at url: URL) throws -> T {
    let s = try metadata(url)
    try check(s.st_size < 65536, "Invalid record size.")
    return try JSONDecoder().decode(type, from: Data(contentsOf: url))
  }

  static func current() throws -> SystemImage? {
    guard FileManager.default.fileExists(atPath: currentImage.path) else { return nil }
    let item = try load(SystemImage.self, at: currentImage)
    // Keep existing machines and old cache files intact. Only reuse a compatible base.
    guard item.version == Images.version else { return nil }
    try check(
      Images.valid(item.id) && item.id == item.digest && item.size <= Images.maxSize,
      "Invalid image record.")
    let info = try metadata(item.file)
    try check(
      info.st_size == item.size && info.st_mode & 0o222 == 0,
      "Base image size or permissions changed.")
    return item
  }

  static func records() throws -> ([Machine], Int) {
    var result: [Machine] = []
    var skipped = 0
    for folder in try FileManager.default.contentsOfDirectory(
      at: machines, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
    {
      guard let id = UUID(uuidString: folder.lastPathComponent) else { continue }
      do {
        _ = try metadata(folder, directory: true)
        let record = try load(Machine.self, at: folder.appending(path: "machine.json"))
        try check(record.id == id && record.ephemeral != true, "Machine identity mismatch")
        result.append(record)
      } catch { skipped += 1 }
    }
    return (result.sorted { $0.created < $1.created }, skipped)
  }

  static func clone(_ source: URL, _ dest: URL) throws {
    if clonefile(source.path, dest.path, UInt32(CLONE_NOFOLLOW)) != 0 {
      try sparseCopy(source, dest)
    }
    let fd = open(dest.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    try check(fd >= 0, "Could not access the new disk copy.")
    defer { close(fd) }
    try check(fchmod(fd, 0o600) == 0, "Could not protect disk copy.")
    _ = try metadata(dest)
  }

  static func create(
    _ spec: NewMachine, image: SystemImage, ephemeral: Bool = false, report: Report
  ) throws -> Machine {
    let name = spec.name.trimmingCharacters(in: .whitespacesAndNewlines)
    try check(
      image.version == Images.version,
      "Import the official Apple ARM64 image to create a machine.")
    try check(
      !name.isEmpty && name.count <= 64 && (1...NewMachine.cpuLimit).contains(spec.cpus)
        && (2...NewMachine.memoryLimit).contains(spec.memoryGiB)
        && (30...256).contains(spec.diskGiB) && image.size <= UInt64(spec.diskGiB) * gib,
      "Check the machine name and resource limits.")
    let machine = Machine(
      id: UUID(), name: name, online: spec.online, cpus: spec.cpus, memoryGiB: spec.memoryGiB,
      diskGiB: spec.diskGiB, version: image.version, created: Date(),
      ephemeral: ephemeral ? true : nil)
    let staging = try scratch(in: ephemeral ? disposables : machines)
    defer { try? FileManager.default.removeItem(at: staging) }
    if ephemeral { try save(machine, at: staging.appending(path: "machine.json")) }
    report(Work(title: "Cloning the system disk"))
    let disk = staging.appending(path: "disk.raw")
    try check(Images.valid(image.id) && image.id == image.digest, "Invalid disk identifier.")
    _ = try metadata(image.file)
    try clone(image.file, disk)
    let s = try metadata(disk)
    try check(s.st_size == image.size, "Incomplete disk clone.")
    let digest = try Images.hash(
      disk, total: image.size, title: "Verifying the machine disk", report: report)
    try check(digest == image.digest, "The base disk has changed. Import a verified image again.")
    let writable = try FileHandle(forUpdating: disk)
    try check(
      ftruncate(writable.fileDescriptor, off_t(UInt64(spec.diskGiB) * gib)) == 0,
      "Cannot grow sparse disk.")
    report(Work(title: "Creating a dedicated Ed25519 identity"))
    let key = Process()
    key.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
    key.environment = ["HOME": staging.path, "PATH": "/usr/bin:/bin"]
    key.arguments = [
      "-q", "-t", "ed25519", "-C", "", "-N", "", "-f", staging.appending(path: "id").path,
    ]
    try key.run()
    key.waitUntilExit()
    try check(key.terminationStatus == 0, "Key creation failed.")
    let seed = staging.appending(path: "seed.img")
    let pub = try String(contentsOf: staging.appending(path: "id.pub"), encoding: .utf8)
    try fatSeed(pub).write(to: seed, options: .withoutOverwriting)
    try check(chmod(seed.path, 0o400) == 0, "Could not protect the enrollment disk.")
    // Apple RAW images keep their shipped EFI executable and guest filesystem intact.
    try writable.close()
    try Task.checkCancellation()
    try save(machine, at: staging.appending(path: "machine.json"))
    try FileManager.default.moveItem(at: staging, to: machine.dir)
    return machine
  }

  static func discard(_ machine: Machine) throws {
    try check(machine.ephemeral == true, "Only disposable machines can be destroyed.")
    _ = try metadata(disposables, directory: true)
    _ = try metadata(machine.dir, directory: true)
    let lock = try machine.lock()
    defer { try? lock.close() }
    try machine.verifyRecord()
    try FileManager.default.removeItem(at: machine.dir)
  }

  // Multiple processes can select different socket paths. Only one may manage this
  // library's verifiers, including the interval when a verifier is powered off.
  static func claimDisposables() throws -> FileHandle {
    _ = try metadata(disposables, directory: true)
    let fd = open(disposables.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    try check(fd >= 0, "Cannot open verifier storage.")
    let lease = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try check(flock(fd, LOCK_EX | LOCK_NB) == 0, "Another instance manages disposable machines.")
    for folder in try FileManager.default.contentsOfDirectory(
      at: disposables, includingPropertiesForKeys: nil)
    {
      guard (try? metadata(folder, directory: true)) != nil,
        let machine = try? load(Machine.self, at: folder.appending(path: "machine.json")),
        machine.ephemeral == true
      else { continue }
      let name = folder.lastPathComponent
      if machine.id.uuidString == name {
        try? discard(machine)  // Never remove a locked or unrecognized machine.
      } else if name.hasPrefix(".partial-"), UUID(uuidString: String(name.dropFirst(9))) != nil {
        try FileManager.default.removeItem(at: folder)
      }
    }
    return lease
  }

  static func delete(
    _ machine: Machine,
    trash: (URL) throws -> Void = {
      try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }
  ) throws {
    _ = try metadata(machines, directory: true)
    _ = try metadata(machine.dir, directory: true)
    let lock = try machine.lock()
    defer { try? lock.close() }
    try machine.verifyRecord()
    try trash(machine.dir)
  }
}
