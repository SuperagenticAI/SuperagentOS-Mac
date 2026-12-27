// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
import zlib

@testable import SuperagentOS

private func fixture(_ action: (URL, URL) throws -> Void) throws {
  let directory = FileManager.default.temporaryDirectory.appending(
    path: "saos-fixture-" + UUID().uuidString)
  try FileManager.default.createDirectory(
    at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
  defer { try? FileManager.default.removeItem(at: directory) }
  let input = directory.appending(path: "test.raw.gz")
  let output = directory.appending(path: "expanded.raw")
  let zip = try #require(gzopen(input.path, "wb1"))
  var data = Data(count: 1 << 20)
  for block in 0..<64 {
    data[7] = block == 0 ? 0x51 : block == 40 ? 0x99 : 0
    let count = data.withUnsafeBytes { gzwrite(zip, $0.baseAddress, UInt32($0.count)) }
    #expect(count == data.count)
  }
  #expect(gzclose(zip) == Z_OK)
  try action(input, output)
}

@Test func sparseImportSkipsZeroBlocks() throws {
  try fixture { input, output in
    try Images.extract(input, expected: sha256(input), into: output, report: { _ in })
    let info = try metadata(output)
    #expect(info.st_size == 64 << 20)
    #expect(info.st_blocks * 512 < 4 << 20)
    let file = try FileHandle(forReadingFrom: output)
    defer { try? file.close() }
    for block in 0..<64 {
      let bytes = try #require(try file.read(upToCount: 1 << 20))
      var expected = Data(count: 1 << 20)
      expected[7] = block == 0 ? 0x51 : block == 40 ? 0x99 : 0
      #expect(bytes == expected)
    }
  }
}

@Test func rejectMismatchAndTruncation() throws {
  try fixture { input, output in
    #expect(throws: Failure.self) {
      try Images.extract(
        input, expected: String(repeating: "0", count: 64), into: output, report: { _ in })
    }
    #expect(!FileManager.default.fileExists(atPath: output.path))
    let data = try Data(contentsOf: input)
    try data.dropLast(5).write(to: input)
    #expect(throws: Failure.self) {
      try Images.extract(input, expected: sha256(input), into: output, report: { _ in })
    }
  }
}

@Test func refuseOversizedExpansion() throws {
  try fixture { input, output in
    let size = UInt64(try Data(contentsOf: input).count)
    #expect(throws: Failure.self) {
      try Images.inflateSparse(
        input, into: output, compressedSize: size, limit: 4096, report: { _ in })
    }
  }
}

@Test(arguments: [true, false]) func rejectInvalidTrailer(corruptCRC: Bool) throws {
  try fixture { input, output in
    var data = try Data(contentsOf: input)
    if corruptCRC { data[data.count - 8] ^= 1 } else { data.append(1) }
    try data.write(to: input)
    #expect(throws: Failure.self) {
      try Images.extract(input, expected: sha256(input), into: output, report: { _ in })
    }
  }
}

@Test func refuseUncompressedDisguisedAsGzip() throws {
  try fixture { input, output in
    try Data(repeating: 1, count: 4096).write(to: input)
    #expect(throws: Failure.self) {
      try Images.extract(input, expected: sha256(input), into: output, report: { _ in })
    }
  }
}

@Test func exactChecksumNameAndUniqueness() throws {
  let hash = String(repeating: "a1", count: 32)
  let row = "\(hash)  \(Images.filename)\n"
  #expect(try Images.checksum(row, name: Images.filename) == hash)
  #expect(throws: Failure.self) { try Images.checksum(row + row, name: Images.filename) }
  #expect(throws: Failure.self) { try Images.checksum(row, name: "other.gz") }
  #expect(!Images.valid(String(repeating: "z", count: 64)))
}

@Test func privateSSHTerminalOptions() {
  let args = sshArguments(URL(fileURLWithPath: "/private/tmp/fixture"), interactive: true)
  for option in [
    "-tt", "/dev/null", "IdentityAgent=none", "IdentitiesOnly=yes", "StrictHostKeyChecking=yes",
    "ClearAllForwardings=yes", "ForwardAgent=no", "ForwardX11=no", "UseKeychain=no",
    "UserKnownHostsFile=known",
  ] {
    #expect(args.contains(option))
  }
  #expect(NewMachine().online == false)
}

@Test func verifyBothAppleChecksums() throws {
  let compressed = String(repeating: "1", count: 64)
  let raw = String(repeating: "2", count: 64)
  let first = "\(compressed)  superagentos-0.6.1-arm64-apple.raw.gz\n"
  let second = "\(raw)  superagentos-0.6.1-arm64-apple.raw\n"
  let manifest = try AppleManifest(Data((first + second).utf8))
  #expect(manifest.archive == compressed)
  try manifest.verifyDisk(raw)
  #expect(throws: Failure.self) { try manifest.verifyDisk(compressed) }
  #expect(throws: Failure.self) { try AppleManifest(Data(first.utf8)) }
  #expect(throws: Failure.self) { try AppleManifest(Data((first + second + second).utf8)) }
}

@Test func pinBothPublicReleaseDigests() throws {
  func manifest(_ compressed: String, _ raw: String) throws -> AppleManifest {
    try AppleManifest(Data("\(compressed)  \(Images.filename)\n\(raw)  \(Images.rawName)\n".utf8))
  }
  let other = String(repeating: "0", count: 64)
  try manifest(Images.archiveSHA256, Images.diskSHA256).verifyOfficial()
  #expect(throws: Failure.self) { try manifest(other, Images.diskSHA256).verifyOfficial() }
  #expect(throws: Failure.self) { try manifest(Images.archiveSHA256, other).verifyOfficial() }
  #expect(throws: Failure.self) { try manifest(other, other).verifyOfficial() }
}

@Test func cancelBeforeInflation() async throws {
  try await Task.detached {
    try fixture { input, output in
      let digest = try sha256(input)
      withUnsafeCurrentTask { $0?.cancel() }
      #expect(throws: CancellationError.self) {
        try Images.extract(input, expected: digest, into: output, report: { _ in })
      }
      #expect(!FileManager.default.fileExists(atPath: output.path))
    }
  }.value
}
