// SPDX-License-Identifier: Apache-2.0
#if !SWIFT_PACKAGE || DEBUG
  import Foundation

  // Fixed sizes and offsets belong only to the pinned RAW base. No filesystem
  // mounts or host block devices. Run exclusively during creation of a new clone.
  func experiment(_ disk: FileHandle, seed: String) throws {
    let grubOffset: UInt64 = 5_626_800
    let scriptOffset: UInt64 = 741_355_520
    try disk.seek(toOffset: grubOffset)
    guard let data = try disk.read(upToCount: 600),
      let start = data.range(of: Data("# SPDX-License-Identifier:".utf8)),
      let end = data.range(of: Data("\ninitrd /initrd.img".utf8))
    else {
      throw Failure("Unexpected ARM64 EFI layout")
    }
    let original = data[start.lowerBound..<end.lowerBound]
    let lines = String(decoding: original, as: UTF8.self).split(separator: "\n")
    let command =
      lines.filter { !$0.hasPrefix("#") }.joined(separator: "\n")
      .trimmingCharacters(in: .whitespaces) + " saos.seed_sha256=" + seed
    try check(
      command.utf8.count <= original.count && command.contains("console=hvc0"),
      "GRUB edit too large")
    try disk.seek(toOffset: grubOffset + UInt64(start.lowerBound))
    try disk.write(
      contentsOf: Data(command.padding(toLength: original.count, withPad: " ", startingAt: 0).utf8))

    try disk.seek(toOffset: scriptOffset)
    let size = 3771
    let code = try disk.read(upToCount: size) ?? Data()
    let text = String(decoding: code, as: UTF8.self)
    guard text.contains("if [[ -e $marker ]]; then"), text.hasPrefix("#!/usr/bin/env bash\n"),
      text.hasSuffix(">/dev/console\n"),
      let begin = text.range(of: "    [[ -b $seed &&"),
      let end = text.range(of: "    dir=$(mktemp")
    else { throw Failure("Unexpected enrollment script") }
    let policy = #"""
          if [[ " $(</proc/cmdline) " == *" saos.seed_sha256="* ]]; then
              [[ $template == 1 && $(systemd-detect-virt --vm) == apple ]]
              mapfile -t pins < <(tr ' ' '\n' </proc/cmdline | sed -n 's/^saos\.seed_sha256=//p')
              [[ ${#pins[@]} == 1 && ${pins[0]} =~ ^[0-9a-f]{64}$ ]]
              [[ -b $seed && $seed == /dev/sda ]]
              media=$(lsblk -bdnro RM,RO,TRAN,SIZE "$seed")
              echo "SAOS_MEDIA apple $media"
              [[ $media == "0 1 usb 8388608" ]]
              [[ $(sha256sum "$seed") == "${pins[0]}  $seed" ]] || { echo 'Seed digest rejected'; exit 1; }
          else
              [[ -b $seed && $(lsblk -dnro RM "$seed") == 1 ]] || {
                  echo 'Refusing a non-removable seed.' >&2; exit 1
              }
          fi

      """#
    let patched = text.replacingCharacters(in: begin.lowerBound..<end.lowerBound, with: policy)
      .replacingOccurrences(
        of: "if [[ -e $marker ]]; then",
        with: "template=0\nif [[ -e $marker ]]; then\n    template=1"
      )
      .split(separator: "\n", omittingEmptySubsequences: false).filter {
        !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") || $0.hasPrefix("#!")
          || $0.hasPrefix("# SPDX")
      }.joined(separator: "\n")
    try check(patched.utf8.count <= size && patched.hasSuffix("\n"), "Enrollment edit too large")
    try disk.seek(toOffset: scriptOffset)
    try disk.write(
      contentsOf: Data(patched.padding(toLength: size, withPad: "\n", startingAt: 0).utf8))
  }
#endif
