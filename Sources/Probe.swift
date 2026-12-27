// SPDX-License-Identifier: Apache-2.0
import Foundation
import Virtualization

extension Runner {
  func execute(_ script: String, negative: Bool = false, completion: @escaping (SSHResult) -> Void)
  {
    guard !stopping, pinned, let device = vm.socketDevices.first as? VZVirtioSocketDevice else {
      return
    }
    device.connect(toPort: 22) { result in
      guard self.pinned && !self.stopping else { return }
      switch result {
      case .failure:
        self.report("VSOCK port 22 unavailable")
        completion(SSHResult(status: 255, output: ""))
      case .success(let channel):
        let fd = channel.fileDescriptor
        DispatchQueue.global().async {
          do {
            let result = try ssh(self.machine, socket: fd, command: script, negative: negative)
            DispatchQueue.main.async {
              channel.close()
              if !self.stopping { completion(result) }
            }
          } catch {
            DispatchQueue.main.async {
              channel.close()
              self.report("Local SSH failure: \(error)")
              self.shutdown()
            }
          }
        }
      }
    }
  }

  func probe() {
    execute(
      "test -d /sys/firmware/efi && test $(uname -m) = aarch64 && test -w /work && sudo -n true && echo READY"
    ) { response in
      if response.status != 0 || !response.output.contains("READY") {
        self.report(response.diagnostic)
        if self.elapsed < 18 {
          DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.probe() }
        } else {
          self.shutdown()
        }
        return
      }
      self.report("Authenticated SSH via VSOCK 22. ARM64, EFI, sudo and writable /work confirmed")
      self.execute("exit 0", negative: true) { wrong in
        self.report(wrong.changed ? "SSH rejected changed host identity" : "Negative test failed")
        if wrong.changed { self.validate() } else { self.shutdown() }
      }
    }
  }
}
