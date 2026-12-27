// SPDX-License-Identifier: Apache-2.0
import Darwin
import Foundation
import zlib

struct Work {
  let title: String
  var done: UInt64 = 0
  var total: UInt64 = 0
}
typealias Report = @Sendable (Work) -> Void

struct SystemImage: Codable, Identifiable {
  let id: String
  let version: String
  let size: UInt64
  let digest: String
  let compressedDigest: String?
  var file: URL { Library.images.appending(path: id + ".raw") }
}

enum ImportSource {
  case official
  case local(URL, AppleManifest)
}

// The OS builder emits a sha256sum file for both the transport and the 8 GiB GPT disk.
struct AppleManifest {
  let archive: String
  let disk: String

  init(_ contents: Data) throws {
    try check(contents.count <= 4096, "The Apple checksum file is too large.")
    let text = String(decoding: contents, as: UTF8.self)
    archive = try Images.checksum(text, name: Images.filename)
    disk = try Images.checksum(text, name: Images.rawName)
  }

  init(file: URL) throws {
    var s = stat()
    try check(
      lstat(file.path, &s) == 0 && s.st_mode & S_IFMT == S_IFREG && s.st_size <= 4096,
      "Choose the matching \(Images.manifestName) file from the OS team.")
    try self.init(Data(contentsOf: file))
  }

  // A replacement archive and manifest must not silently change the published release.
  func verifyOfficial() throws {
    try check(
      archive == Images.archiveSHA256 && disk == Images.diskSHA256,
      "The published checksums do not match the Apple image pinned by this app.")
  }

  func verifyDisk(_ actual: String) throws {
    try check(
      actual == disk, "Expanded disk SHA-256 mismatch. Check the Apple image and its checksum file."
    )
  }
}

enum Images {
  static let version = "0.6.1"
  static let archiveSHA256 = "1882bf0d2c60ca393fa93bd733f8bd5f4856a67b202a185f5f64e06e875474ed"
  static let diskSHA256 = "c3fc61ae2588dc4c781fbf8acf7c6e5c792ac5f359a0ae185720197a3b9343e7"
  static let stem = "superagentos-\(version)-arm64-apple"
  static let rawName = stem + ".raw"
  static let filename = rawName + ".gz"
  static let manifestName = stem + ".sha256"
  static let release =
    "https://github.com/SuperagenticAI/SuperagentOS/releases/download/v\(version)/"
  static let maxSize: UInt64 = 8 * gib

  static func checksum(_ text: String, name: String) throws -> String {
    let entries = text.split(whereSeparator: \.isNewline).compactMap { line -> String? in
      let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
      guard parts.count == 2, parts[1].trimmingCharacters(in: .whitespaces) == name else {
        return nil
      }
      return String(parts[0])
    }
    try check(entries.count == 1 && valid(entries[0]), "Missing or ambiguous SHA-256 for \(name).")
    return entries[0].lowercased()
  }

  static func valid(_ value: String) -> Bool {
    value.utf8.count == 64
      && value.utf8.allSatisfy {
        (48...57).contains($0) || (97...102).contains($0) || (65...70).contains($0)
      }
  }

  static func importImage(_ source: ImportSource, report: @escaping Report) async throws
    -> SystemImage
  {
    let work = try Library.scratch(in: Library.images)
    defer { try? FileManager.default.removeItem(at: work) }
    let raw = work.appending(path: "base.raw")
    let manifest: AppleManifest
    switch source {
    case .official:
      report(Work(title: "Checking the official ARM64 release"))
      let configuration = URLSessionConfiguration.ephemeral
      configuration.urlCredentialStorage = nil
      configuration.httpCookieStorage = nil
      configuration.httpShouldSetCookies = false
      configuration.urlCache = nil
      let session = URLSession(configuration: configuration)
      defer { session.invalidateAndCancel() }
      let (data, response) = try await session.data(from: URL(string: release + manifestName)!)
      guard (response as? HTTPURLResponse)?.statusCode == 200 else {
        throw Failure(
          "Could not fetch the Apple checksum file. Check your connection or import the release files locally."
        )
      }
      let expected = try AppleManifest(data)
      try expected.verifyOfficial()
      let progress = DownloadProgress(report)
      report(Work(title: "Downloading SuperagentOS \(version)"))
      let (download, response2) = try await session.download(
        from: URL(string: release + filename)!, delegate: progress)
      try check(
        (response2 as? HTTPURLResponse)?.statusCode == 200,
        "Could not download the ARM64 Apple image.")
      let archive = work.appending(path: filename)
      try FileManager.default.moveItem(at: download, to: archive)
      try extract(archive, expected: expected.archive, into: raw, report: report)
      manifest = expected
    case .local(let file, let expected):
      try extract(file, expected: expected.archive, into: raw, report: report)
      manifest = expected
    }
    try Task.checkCancellation()
    let size = UInt64(try metadata(raw).st_size)
    try check(size == maxSize, "Expected the 8 GiB SuperagentOS Apple ARM64 template.")
    let disk = try FileHandle(forReadingFrom: raw)
    defer { try? disk.close() }
    try disk.seek(toOffset: 512)
    try check(
      try disk.read(upToCount: 8) == Data("EFI PART".utf8),
      "Missing GPT header. Choose the Apple ARM64 disk image.")
    let digest = try hash(raw, total: size, title: "Verifying expanded disk", report: report)
    try manifest.verifyDisk(digest)
    let image = SystemImage(
      id: digest, version: version, size: size, digest: digest,
      compressedDigest: manifest.archive)
    try check(chmod(raw.path, 0o400) == 0, "Could not protect the base disk.")
    let fm = FileManager.default
    if fm.fileExists(atPath: image.file.path) {
      _ = try metadata(image.file)
      try check(
        try hash(image.file, total: size, title: "Checking cached disk", report: report) == digest,
        "The existing base disk has changed.")
    } else {
      try fm.moveItem(at: raw, to: image.file)
    }
    try Library.save(image, at: Library.currentImage)
    return image
  }

  static func hash(_ file: URL, total: UInt64, title: String, report: Report) throws -> String {
    var last: UInt64 = 0
    report(Work(title: title, total: total))
    return try sha256(file) { count in
      try Task.checkCancellation()
      if count == total || count - last >= 64 << 20 {
        report(Work(title: title, done: count, total: total))
        last = count
      }
    }
  }

  static func extract(_ archive: URL, expected: String, into raw: URL, report: Report) throws {
    var info = stat()
    try check(
      lstat(archive.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && info.st_size > 18
        && info.st_size <= maxSize, "Select a regular gzip image up to 8 GiB.")
    try check(valid(expected), "Enter the 64-digit SHA-256 published with the release.")
    // Work from a private snapshot so verification and decompression use the same bytes.
    let snapshot = raw.deletingLastPathComponent().appending(path: UUID().uuidString)
    try Library.clone(archive, snapshot)
    defer { try? FileManager.default.removeItem(at: snapshot) }
    let total = UInt64(info.st_size)
    try check(
      try hash(snapshot, total: total, title: "Checking download checksum", report: report)
        == expected,
      "SHA-256 mismatch. This image has not been imported.")
    try inflateSparse(snapshot, into: raw, compressedSize: total, report: report)
  }

  // zlib validates the gzip trailer. Logical holes are extended even when the last chunk is zero.
  static func inflateSparse(
    _ input: URL, into output: URL, compressedSize: UInt64,
    limit: UInt64 = maxSize, report: Report
  ) throws {
    let archive = try FileHandle(forReadingFrom: input)
    defer { try? archive.close() }
    var stream = z_stream()
    try check(
      inflateInit2_(&stream, MAX_WBITS + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        == Z_OK,
      "Could not start gzip decompression.")
    defer { inflateEnd(&stream) }
    let fd = open(output.path, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY, 0o600)
    try check(fd >= 0, "Could not create a private RAW disk.")
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? file.close() }
    var bytes = Data(count: 1 << 20)
    let zero = Data(count: 64 << 10)
    var logical: UInt64 = 0
    var last: UInt64 = 0
    let title = "Expanding sparse disk"
    report(Work(title: title, total: compressedSize))
    var complete = false
    while !complete {
      guard let chunk = try archive.read(upToCount: 256 << 10), !chunk.isEmpty else {
        throw Failure("Incomplete gzip image. Download the archive again.")
      }
      try chunk.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
        stream.next_in = UnsafeMutablePointer(
          mutating: buffer.bindMemory(to: Bytef.self).baseAddress)
        stream.avail_in = uInt(buffer.count)
        while stream.avail_in > 0 {
          try Task.checkCancellation()
          let status = bytes.withUnsafeMutableBytes {
            (out: UnsafeMutableRawBufferPointer) -> Int32 in
            stream.next_out = out.bindMemory(to: Bytef.self).baseAddress
            stream.avail_out = uInt(out.count)
            return inflate(&stream, Z_NO_FLUSH)
          }
          try check(status == Z_OK || status == Z_STREAM_END, "Invalid or damaged gzip image.")
          let n = bytes.count - Int(stream.avail_out)
          try check(logical + UInt64(n) <= limit, "Expanded image exceeds the disk limit.")
          for start in stride(from: 0, to: n, by: zero.count) {
            let block = bytes[start..<min(start + zero.count, n)]
            if block != zero.prefix(block.count) {
              try file.seek(toOffset: logical)
              try file.write(contentsOf: block)
            }
            logical += UInt64(block.count)
          }
          if logical - last >= 64 << 20 {
            last = logical
            report(Work(title: title, done: UInt64(stream.total_in), total: compressedSize))
          }
          if status == Z_STREAM_END {
            try check(stream.total_in == compressedSize, "Unexpected data after the gzip image.")
            complete = true
            break
          }
        }
      }
    }
    try check(logical > 0 && ftruncate(fd, off_t(logical)) == 0, "Could not finish RAW disk.")
    try file.synchronize()
    report(Work(title: title, done: compressedSize, total: compressedSize))
  }
}

private final class DownloadProgress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
  let report: Report
  init(_ report: @escaping Report) { self.report = report }
  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo location: URL
  ) {}
  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
  ) {
    if totalBytesWritten > Int64(Images.maxSize) { downloadTask.cancel() }
    report(
      Work(
        title: "Downloading SuperagentOS", done: UInt64(totalBytesWritten),
        total: UInt64(max(0, totalBytesExpectedToWrite))))
  }
}
