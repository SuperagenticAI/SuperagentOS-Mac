// SPDX-License-Identifier: Apache-2.0
import Foundation
import Virtualization

func configuration(
  _ m: GuestDisk, fresh: Bool, output: FileHandle, cpus: Int = 4, memory: UInt64 = 4 * gib
) throws
  -> VZVirtualMachineConfiguration
{
  let c = VZVirtualMachineConfiguration()
  c.cpuCount = cpus
  c.memorySize = memory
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
