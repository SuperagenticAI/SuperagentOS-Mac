// SPDX-License-Identifier: Apache-2.0
#if DEBUG
  import CryptoKit
  import Foundation
  import zlib

  enum ImportFixture {
    // Compare the complete EFI partition on the stopped guest with the verified base.
    // Read the partition bounds from the base GPT. The root partition grows on boot.
    static func verifyEFI(base: URL, machine: URL) throws {
      let source = try FileHandle(forReadingFrom: base)
      defer { try? source.close() }
      let clone = try FileHandle(forReadingFrom: machine)
      defer { try? clone.close() }
      let sector: UInt64 = 512
      let sectors = Images.maxSize / sector
      func read(_ file: FileHandle, _ count: Int) throws -> Data {
        guard let bytes = try file.read(upToCount: count), bytes.count == count else {
          throw Failure("Short read checking EFI")
        }
        return bytes
      }
      func lba(_ bytes: Data, _ offset: Int) -> UInt64 {
        bytes.withUnsafeBytes {
          UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
        }
      }
      try source.seek(toOffset: sector)
      let header = try read(source, 512)
      let table = lba(header, 72)
      try check(header.starts(with: "EFI PART".utf8) && table < sectors, "Invalid GPT")
      try source.seek(toOffset: table * sector)
      let entry = try read(source, 128)
      let esp: [UInt8] = [
        0x28, 0x73, 0x2a, 0xc1, 0x1f, 0xf8, 0xd2, 0x11,
        0xba, 0x4b, 0x00, 0xa0, 0xc9, 0x3e, 0xc9, 0x3b,
      ]
      let first = lba(entry, 32)
      let last = lba(entry, 40)
      try check(
        entry.starts(with: esp) && first > table && first <= last && last < sectors,
        "Expected EFI as the first GPT partition")
      try source.seek(toOffset: first * sector)
      try clone.seek(toOffset: first * sector)
      var remaining = Int((last - first + 1) * sector)
      while remaining > 0 {
        let length = min(remaining, 1 << 20)
        try check(try read(source, length) == read(clone, length), "EFI partition changed")
        remaining -= length
      }
    }

    // Exercise disk preservation across 4 GiB boundaries. Never boot this synthetic fixture.
    static func run() async throws {
      print("Generating a nonbootable 8 GiB sparse import fixture")
      let input = Library.home.appending(path: Images.filename)
      let checksum = Library.home.appending(path: Images.manifestName)
      guard let gzip = gzopen(input.path, "wb1") else { throw Failure("Cannot create test gzip") }
      var hash = SHA256()
      var bytes = Data(count: 1 << 20)
      for i in 0..<8192 {
        if i == 0 { bytes.replaceSubrange(512..<520, with: "EFI PART".utf8) }
        if [1, 5, 707, 4097, 8190].contains(i) { bytes[12] = 0xAA }
        hash.update(data: bytes)
        let written = bytes.withUnsafeBytes { gzwrite(gzip, $0.baseAddress, uInt($0.count)) }
        if written != bytes.count {
          gzclose(gzip)
          throw Failure("Fixture compression failed")
        }
        if i == 0 { bytes = Data(count: bytes.count) }
        bytes[12] = 0
      }
      try check(gzclose(gzip) == Z_OK, "Fixture gzip close failed")
      let raw = hash.finalize().map { String(format: "%02x", $0) }.joined()
      let sums = try "\(sha256(input))  \(Images.filename)\n\(raw)  \(Images.rawName)\n"
      try Data(sums.utf8).write(to: checksum, options: .withoutOverwriting)
      let manifest = try AppleManifest(file: checksum)
      let report: Report = { if $0.done == 0 { print($0.title) } }
      let image = try await Images.importImage(.local(input, manifest), report: report)
      let info = try metadata(image.file)
      let allocation = info.st_blocks * 512
      try check(allocation < 16 << 20 && info.st_size == 8 * gib, "Base lost sparse storage")
      let machine = try Library.create(NewMachine(), image: image, report: report)
      try machine.checkFiles()
      let disk = try FileHandle(forReadingFrom: machine.disk)
      defer { try? disk.close() }
      var cloned = SHA256()
      for _ in 0..<2048 {
        guard let chunk = try disk.read(upToCount: 4 << 20), chunk.count == 4 << 20 else {
          throw Failure("Short clone")
        }
        cloned.update(data: chunk)
      }
      try manifest.verifyDisk(cloned.finalize().map { String(format: "%02x", $0) }.joined())
      print(
        "PASS 8 GiB base (\(allocation) bytes allocated), both digests, 40 GiB clone, all original bytes unchanged"
      )
    }
  }
#endif
