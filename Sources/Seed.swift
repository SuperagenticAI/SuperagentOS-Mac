// SPDX-License-Identifier: Apache-2.0
import Foundation

func publicKey(_ line: String) throws -> String {
    let fields = line.split(whereSeparator: { $0.isWhitespace })
    guard fields.count == 2, fields[0] == "ssh-ed25519",
          let blob = Data(base64Encoded: String(fields[1])), blob.count == 51,
          blob.starts(with: Data("\0\0\0\u{b}ssh-ed25519\0\0\0 ".utf8)),
          blob.base64EncodedString() == fields[1] else { throw Failure("Invalid Ed25519 key") }
    return "ssh-ed25519 " + fields[1]
}

// FAT16 superfloppy. Two 64-sector FATs, 512 root entries, 1 sector/cluster.
// Cluster 2 is the only allocated data cluster. No host files or metadata.
func fatSeed(_ line: String) throws -> Data {
    let key = try Data((publicKey(line) + "\n").utf8)
    var image = Data(count: 16384 * 512)
    func word(_ index: Int, _ value: Int) {
        image[index] = UInt8(value & 255)
        image[index+1] = UInt8(value >> 8)
    }
    func ascii(_ offset: Int, _ string: String) {
        image.replaceSubrange(offset..<(offset + string.utf8.count), with: string.utf8)
    }
    image[0...2] = Data([0xeb, 0x3c, 0x90])
    ascii(3, "SAOS    ")
    word(11, 512)
    image[13] = 1
    word(14, 1)
    image[16] = 2
    word(17, 512)
    word(19, 16384)
    image[21] = 0xf8
    word(22, 64)
    word(24, 32)
    word(26, 64)
    image[36] = 0x80
    image[38] = 0x29
    word(39, 1)
    ascii(43, "SAOS_SEED  ")
    ascii(54, "FAT16   ")
    word(510, 0xaa55)
    for fat in [512, 65 * 512] {
        word(fat, 0xfff8)
        word(fat+2, 0xffff)
        word(fat+4, 0xffff)
    }
    let root = 129 * 512
    ascii(root, "SAOS_SEED  ")
    image[root+11] = 0x08
    ascii(root+32, "AGENT   PUB")
    image[root+43] = 0x20
    image[root+44] = 0x18
    word(root+58, 2)
    word(root+60, key.count)
    let data = 161 * 512
    image.replaceSubrange(data..<(data + key.count), with: key)
    return image
}
