import Foundation

/// Unpacks a gzip file (RFC 1952) with one member, using the system's Deflate decoder.
enum GzipArchive {
  /// Nil when the data is not such a file or does not unpack to the size it states.
  static func unpack(_ data: Data) -> Data? {
    // Magic number, Deflate, flags; the last 8 bytes are a checksum and the unpacked size.
    let bytes = [UInt8](data.prefix(10))
    guard data.count > 18, bytes[0] == 0x1f, bytes[1] == 0x8b, bytes[2] == 8 else { return nil }
    let flags = bytes[3]
    var start = data.startIndex + 10
    let end = data.endIndex - 8
    if flags & 0x04 != 0 {
      guard start + 2 <= end else { return nil }
      start += 2 + Int(data[start]) + Int(data[start + 1]) << 8
    }
    // The original file name, then a comment: each ends with a zero byte.
    for flag: UInt8 in [0x08, 0x10] where flags & flag != 0 {
      guard start < end, let zero = data[start..<end].firstIndex(of: 0) else { return nil }
      start = zero + 1
    }
    if flags & 0x02 != 0 { start += 2 }
    guard start < end,
          let content = try? (Data(data[start..<end]) as NSData).decompressed(using: .zlib) as Data
    else { return nil }
    let size = data.suffix(4).reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    return UInt32(truncatingIfNeeded: content.count) == size ? content : nil
  }
}
