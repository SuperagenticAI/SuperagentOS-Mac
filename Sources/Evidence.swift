// SPDX-License-Identifier: Apache-2.0
import Foundation

struct Evidence: Codable {
  let machine: String
  var boots: [UUID]
  let capacity: UInt64
  let kernel: String
}

extension Runner {
  // All commands in this script execute inside the authenticated guest.
  var checks: String {
    let project =
      fresh
      ? """
      test ! -e /work/macproof
      saos space create macproof >/dev/null
      (set -C; echo '\(machine.id.uuidString)' > /work/macproof/instance)
      (set -C; echo 'print(sum(range(101)))' > /work/macproof/test.py)
      sync -f /work/macproof
      """ : "test ! -e /dev/sda"
    let networking =
      machine.online
      ? """
      for n in {1..12}; do
          if ip -4 route show default | grep -qw default; then break; fi
          sleep 0.5
      done
      ip -4 route show default | grep -qw default
      echo VERIFIED_ROUTE
      timeout 6 getent ahostsv4 deb.debian.org >/dev/null
      echo VERIFIED_DNS
      curl -4fsS --retry 1 --max-time 8 --retry-max-time 10 -o /dev/null https://deb.debian.org/debian/dists/trixie/InRelease
      echo VERIFIED_HTTPS
      """
      : #"""
      sudo -n python3 - <<'PY'
      import errno, os, socket
      assert os.geteuid() == 0
      assert os.listdir('/sys/class/net') == ['lo']
      for af,addr in [(socket.AF_INET, '192.0.2.1'),(socket.AF_INET, '10.0.0.1'),
                      (socket.AF_INET6, '2001:db8::1')]:
          with socket.socket(af) as s:
              s.settimeout(1)
              assert s.connect_ex((addr,443)) in (errno.ENETUNREACH, errno.EADDRNOTAVAIL)
      assert 'virtiofs' not in open('/proc/mounts').read()
      PY
      """#
    return #"""
      set -eu
      test "$(cat /etc/superagentos/version)" = 0.6.0
      test "$(findmnt -no SOURCE /)" = /dev/vda2
      test "$(lsblk -dnro SERIAL /dev/vda)" = SAOS-INSTANCE
      test "$(lsblk -bdnro SIZE /dev/vda)" = 42949672960
      test ! -e /etc/superagentos/first-boot
      test -s /etc/superagentos/authorized_keys
      systemctl is-active --quiet saos-enroll.service
      systemctl is-active --quiet sshd-vsock.socket
      echo VERIFIED_DISK
      \#(networking)
      echo VERIFIED_NETWORK
      saos info >/dev/null
      \#(project)
      test "$(cat /work/macproof/instance)" = '\#(machine.id.uuidString)'
      test "$(python3 /work/macproof/test.py)" = 5050
      echo VERIFIED_PROJECT
      python3 - <<'PY'
      from pathlib import Path
      import hashlib, json, os, shutil, time
      def sample():
          cpu = [int(x) for x in Path('/proc/stat').read_text().splitlines()[0].split()[1:9]]
          return sum(cpu),cpu[3]+cpu[4]
      time.sleep(2)
      a,b = sample()
      time.sleep(5)
      c,d = sample()
      mem = {k:int(x.split()[0]) for line in Path('/proc/meminfo').read_text().splitlines()
             for k,x in [line.split(':',1)] if k in ['MemTotal','MemAvailable']}
      print('METRICS',round(10000*(1-(d-b)/(c-a))),1024*(mem['MemTotal']-mem['MemAvailable']))
      print(json.dumps(dict(machine=hashlib.sha256(Path('/etc/machine-id').read_bytes()).hexdigest(),
          boots=[Path('/proc/sys/kernel/random/boot_id').read_text().strip()],
          capacity=shutil.disk_usage('/work').total,kernel=os.uname().release)))
      PY
      """#
  }

  func validate() {
    report("Checking disk, networking, Agent Space and idle usage")
    execute(checks) { result in
      do {
        let lines = result.output.split(separator: "\n").map(String.init)
        let network =
          self.machine.online ? ["VERIFIED_ROUTE", "VERIFIED_DNS", "VERIFIED_HTTPS"] : []
        for stage in ["VERIFIED_DISK"] + network + ["VERIFIED_NETWORK", "VERIFIED_PROJECT"] {
          try check(lines.contains(stage), "Failed at \(stage)")
          self.report(stage)
        }
        try check(result.status == 0, result.diagnostic)
        guard let json = lines.last(where: { $0.hasPrefix("{") }) else {
          throw Failure("Missing metrics")
        }
        var current = try JSONDecoder().decode(Evidence.self, from: Data(json.utf8))
        try check(
          current.capacity > 38 * gib && current.capacity < 40 * gib
            && current.machine.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
            && current.kernel == "6.12.122+deb13-arm64" && current.boots.count == 1,
          "Unexpected kernel, boot ID, machine ID or filesystem capacity")
        let url = self.machine.path("proof.json")
        if !self.fresh {
          let previous = try JSONDecoder().decode(Evidence.self, from: Data(contentsOf: url))
          try check(
            previous.machine == current.machine && !previous.boots.contains(current.boots[0]),
            "Expected persistent machine identity with a new boot ID")
          current.boots = previous.boots + current.boots
        }
        try JSONEncoder().encode(current).write(
          to: url, options: self.fresh ? .withoutOverwriting : .atomic)
        if let line = lines.first(where: {
          $0.range(
            of: "^METRICS [0-9]{1,5} [0-9]{1,11}$",
            options: .regularExpression) != nil
        }) {
          self.report("Guest CPU (basis points) and RAM (bytes): " + line)
        }
        self.report(
          "Kernel \(current.kernel), usable filesystem \(current.capacity) bytes, verified boots \(current.boots.count)"
        )
        self.passed = true
      } catch { self.report("Validation failed: \(error)") }
      self.shutdown()
    }
  }
}
