import Foundation

/// Recognises a file by its leading bytes and derives its exact length from the format's own
/// structure. A hit means the structure parsed cleanly from start to end.
enum FormatParser {
  struct Hit: Equatable {
    let fileExtension: String
    let size: UInt64
  }

  private static let searchLimit: UInt64 = 1 << 30

  /// Cheap test on the first eight bytes: is it worth running a parser here?
  @inline(__always)
  static func looksLikeStart(_ p: UnsafePointer<UInt8>) -> Bool {
    switch p[0] {
    case 0xFF: return p[1] == 0xD8 && p[2] == 0xFF
    case 0x89: return p[1] == 0x50 && p[2] == 0x4E && p[3] == 0x47
    case 0x47: return p[1] == 0x49 && p[2] == 0x46 && p[3] == 0x38
    case 0x42: return p[1] == 0x4D
    case 0x25: return p[1] == 0x50 && p[2] == 0x44 && p[3] == 0x46
    case 0x50: return p[1] == 0x4B && p[2] == 0x03 && p[3] == 0x04
    case 0x52: return p[1] == 0x49 && p[2] == 0x46 && p[3] == 0x46
    case 0x49: return p[1] == 0x44 && p[2] == 0x33
    default: break
    }
    return p[4] == 0x66 && p[5] == 0x74 && p[6] == 0x79 && p[7] == 0x70
  }

  static func detect(_ reader: inout ByteReader, at offset: UInt64) -> Hit? {
    guard let head = reader.bytes(offset, min(16, Int(min(16, reader.size - offset)))), head.count >= 12
    else { return nil }
    let hit: Hit?
    switch head[0] {
    case 0xFF where head[1] == 0xD8: hit = jpeg(&reader, offset)
    case 0x89 where head.hasPrefix("PNG", at: 1): hit = png(&reader, offset)
    case 0x47 where head.hasPrefix("GIF8"): hit = gif(&reader, offset)
    case 0x25 where head.hasPrefix("%PDF-"): hit = pdf(&reader, offset)
    case 0x50 where head[1] == 0x4B && head[2] == 3 && head[3] == 4: hit = zip(&reader, offset)
    case 0x52 where head.hasPrefix("RIFF"): hit = riff(&reader, offset)
    case 0x49 where head.hasPrefix("ID3"): hit = mp3(&reader, offset)
    case 0x42 where head[1] == 0x4D: hit = bmp(&reader, offset)
    default: hit = nil
    }
    if let hit { return hit }
    if head.hasPrefix("ftyp", at: 4) { return isoMedia(&reader, offset) }
    return nil
  }

  // MARK: JPEG

  private static func jpeg(_ r: inout ByteReader, _ start: UInt64) -> Hit? {
    var position = start + 2
    var sawFrame = false
    for _ in 0..<4096 {
      guard let header = r.bytes(position, 4), header[0] == 0xFF else { return nil }
      let marker = header[1]
      if marker == 0xFF {
        position += 1
        continue
      }
      if marker == 0x01 || (0xD0...0xD7).contains(marker) {
        position += 2
        continue
      }
      guard marker >= 0xC0, marker != 0xD8, marker != 0xD9 else { return nil }
      let length = header.be16(2)
      guard length >= 2 else { return nil }
      if marker == 0xDA {
        guard sawFrame else { return nil }
        // Inside entropy-coded data 0xFF is always stuffed, so the first FF D9 ends the image.
        let scan = position + 2 + UInt64(length)
        guard let end = r.find([0xFF, 0xD9], from: scan, limit: 256 << 20) else { return nil }
        return Hit(fileExtension: "jpg", size: end + 2 - start)
      }
      if (0xC0...0xCF).contains(marker), marker != 0xC4, marker != 0xC8, marker != 0xCC {
        sawFrame = true
      }
      position += 2 + UInt64(length)
    }
    return nil
  }

  // MARK: PNG

  private static func png(_ r: inout ByteReader, _ start: UInt64) -> Hit? {
    guard let signature = r.bytes(start, 8),
      signature == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    else { return nil }
    var position = start + 8
    var first = true
    for _ in 0..<1_000_000 {
      guard let header = r.bytes(position, 8) else { return nil }
      let length = header.be32(0)
      let type = header[4..<8]
      guard length < 1 << 31, type.allSatisfy(isASCIILetter) else { return nil }
      if first {
        guard header.hasPrefix("IHDR", at: 4), length == 13 else { return nil }
        first = false
      }
      position += 12 + length
      guard position <= r.size else { return nil }
      if header.hasPrefix("IEND", at: 4) { return Hit(fileExtension: "png", size: position - start) }
    }
    return nil
  }

  // MARK: GIF

  private static func gif(_ r: inout ByteReader, _ start: UInt64) -> Hit? {
    guard let header = r.bytes(start, 13), header.hasPrefix("GIF87a") || header.hasPrefix("GIF89a")
    else { return nil }
    var position = start + 13
    if header[10] & 0x80 != 0 { position += 3 << (UInt64(header[10] & 7) + 1) }
    var images = 0

    func skipSubBlocks(_ r: inout ByteReader, _ position: inout UInt64) -> Bool {
      for _ in 0..<10_000_000 {
        guard let length = r.byte(position) else { return false }
        position += 1 + UInt64(length)
        if length == 0 { return true }
      }
      return false
    }

    for _ in 0..<100_000 {
      guard let block = r.byte(position) else { return nil }
      switch block {
      case 0x3B:
        guard images > 0 else { return nil }
        return Hit(fileExtension: "gif", size: position + 1 - start)
      case 0x21:
        position += 2
        guard skipSubBlocks(&r, &position) else { return nil }
      case 0x2C:
        guard let descriptor = r.bytes(position, 10) else { return nil }
        position += 10
        if descriptor[9] & 0x80 != 0 { position += 3 << (UInt64(descriptor[9] & 7) + 1) }
        position += 1
        guard skipSubBlocks(&r, &position) else { return nil }
        images += 1
      default:
        return nil
      }
    }
    return nil
  }

  // MARK: BMP

  private static func bmp(_ r: inout ByteReader, _ start: UInt64) -> Hit? {
    guard let header = r.bytes(start, 30) else { return nil }
    let size = header.le32(2)
    let dataOffset = header.le32(10)
    let infoSize = header.le32(14)
    guard header.le32(6) == 0,
      [12, 40, 52, 56, 108, 124].contains(infoSize),
      dataOffset >= 14 + infoSize, dataOffset < size,
      size >= 58, size <= 512 << 20, start + size <= r.size,
      header.le16(26) == 1, [1, 4, 8, 16, 24, 32].contains(header.le16(28))
    else { return nil }
    return Hit(fileExtension: "bmp", size: size)
  }

  // MARK: PDF

  private static func pdf(_ r: inout ByteReader, _ start: UInt64) -> Hit? {
    guard let header = r.bytes(start, 8), isASCIIDigit(header[5]), header[6] == 0x2E,
      isASCIIDigit(header[7])
    else { return nil }
    var position = start
    for _ in 0..<64 {
      let remaining = searchLimit - min(searchLimit, position - start)
      guard let marker = r.find(Array("%%EOF".utf8), from: position, limit: remaining) else {
        return nil
      }
      var end = marker + 5
      for _ in 0..<2 {
        if let next = r.byte(end), next == 0x0D || next == 0x0A { end += 1 }
      }
      // Incremental updates and linearized files carry several %%EOF markers. Keep going
      // while what follows still reads like PDF.
      let peek = r.bytes(end, Int(min(48, r.size - end))) ?? []
      if !continuesPDF(peek) { return Hit(fileExtension: "pdf", size: end - start) }
      position = end
    }
    return nil
  }

  private static func continuesPDF(_ bytes: [UInt8]) -> Bool {
    let trimmed = Array(bytes.drop { $0 == 0x20 || $0 == 0x0D || $0 == 0x0A || $0 == 0x09 })
    guard let first = trimmed.first else { return false }
    if trimmed.hasPrefix("xref") || trimmed.hasPrefix("startxref") || trimmed.hasPrefix("trailer") {
      return true
    }
    guard isASCIIDigit(first) else { return false }
    let text = String(decoding: trimmed, as: UTF8.self)
    return text.contains(" obj")
  }

  // MARK: ZIP and the Office formats built on it

  private static func zip(_ r: inout ByteReader, _ start: UInt64) -> Hit? {
    guard let local = r.bytes(start, 30), local.le16(26) > 0, local.le16(4) < 100 else { return nil }
    var position = start + 30
    for _ in 0..<1000 {
      let remaining = searchLimit - min(searchLimit, position - start)
      guard let marker = r.find([0x50, 0x4B, 0x05, 0x06], from: position, limit: remaining),
        let record = r.bytes(marker, 22)
      else { return nil }
      let directorySize = record.le32(12)
      let directoryOffset = record.le32(16)
      // The end record states where the central directory sits. It only adds up for the
      // archive that actually starts at `start`.
      if start + directoryOffset + directorySize == marker {
        let size = marker + 22 + UInt64(record.le16(20)) - start
        guard start + size <= r.size else { return nil }
        let directory = r.bytes(start + directoryOffset, Int(min(directorySize, 1 << 20))) ?? []
        return Hit(fileExtension: zipFlavor(directory: directory, local: local, &r, start), size: size)
      }
      position = marker + 4
    }
    return nil
  }

  private static func zipFlavor(
    directory: [UInt8], local: [UInt8], _ r: inout ByteReader, _ start: UInt64
  ) -> String {
    func contains(_ needle: String) -> Bool {
      let pattern = Array(needle.utf8)
      guard directory.count >= pattern.count else { return false }
      return directory.indices.dropLast(pattern.count - 1).contains { index in
        directory[index] == pattern[0] && directory.hasPrefix(needle, at: index)
      }
    }
    if contains("word/") { return "docx" }
    if contains("xl/") { return "xlsx" }
    if contains("ppt/") { return "pptx" }
    if let name = r.bytes(start + 30, min(local.le16(26), 64)), name.hasPrefix("mimetype"),
      let body = r.bytes(start + 30 + UInt64(local.le16(26)) + UInt64(local.le16(28)), 48)
    {
      if body.hasPrefix("application/epub") { return "epub" }
      if body.hasPrefix("application/vnd.oasis.opendocument.text") { return "odt" }
    }
    return "zip"
  }

  // MARK: ISO base media (MP4, MOV, HEIC, M4A)

  private static let mediaBoxes: Set<String> = [
    "ftyp", "moov", "mdat", "free", "skip", "wide", "meta", "uuid", "moof", "mfra", "sidx",
    "styp", "pnot", "udta",
  ]

  private static func isoMedia(_ r: inout ByteReader, _ start: UInt64) -> Hit? {
    guard let header = r.bytes(start, 12) else { return nil }
    let first = header.be32(0)
    guard (12...1024).contains(first) else { return nil }
    let brand = String(decoding: header[8..<12], as: UTF8.self)

    var position = start
    var seen: Set<String> = []
    for _ in 0..<100_000 {
      guard let box = r.bytes(position, 8) else { break }
      let type = String(decoding: box[4..<8], as: UTF8.self)
      guard mediaBoxes.contains(type) else { break }
      var size = box.be32(0)
      if size == 1 {
        guard let large = r.bytes(position + 8, 8) else { break }
        size = large.be64(0)
      }
      guard size >= 8, size <= r.size - position else { break }
      seen.insert(type)
      position += size
    }

    let isStill = ["heic", "heix", "hevc", "mif1", "msf1", "avif"].contains(brand)
    guard seen.contains("mdat"), seen.contains("moov") || (isStill && seen.contains("meta")) else {
      return nil
    }
    let fileExtension =
      switch brand {
      case "qt  ": "mov"
      case "crx ": "cr3"
      case "avif": "avif"
      case "M4A ": "m4a"
      case "M4V ": "m4v"
      case _ where isStill: "heic"
      case _ where brand.hasPrefix("3gp"): "3gp"
      default: "mp4"
      }
    return Hit(fileExtension: fileExtension, size: position - start)
  }

  // MARK: RIFF (WAV, AVI, WebP)

  private static func riff(_ r: inout ByteReader, _ start: UInt64) -> Hit? {
    guard let header = r.bytes(start, 12) else { return nil }
    let size = header.le32(4) + 8
    let fileExtension: String
    if header.hasPrefix("WAVE", at: 8) {
      fileExtension = "wav"
    } else if header.hasPrefix("AVI ", at: 8) {
      fileExtension = "avi"
    } else if header.hasPrefix("WEBP", at: 8) {
      fileExtension = "webp"
    } else {
      return nil
    }
    guard size > 20, size <= r.size - start else { return nil }
    return Hit(fileExtension: fileExtension, size: size)
  }

  // MARK: MP3 with an ID3v2 tag

  private static let bitratesV1 = [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
  private static let bitratesV2 = [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160]

  private static func mp3(_ r: inout ByteReader, _ start: UInt64) -> Hit? {
    guard let tag = r.bytes(start, 10), tag[3] != 0xFF, tag[4] != 0xFF,
      tag[6..<10].allSatisfy({ $0 < 0x80 })
    else { return nil }
    let tagSize =
      UInt64(tag[6]) << 21 | UInt64(tag[7]) << 14 | UInt64(tag[8]) << 7 | UInt64(tag[9])
    var position = start + 10 + tagSize
    var frames = 0
    while frames < 2_000_000, let header = r.bytes(position, 4) {
      guard header[0] == 0xFF, header[1] & 0xE0 == 0xE0, (header[1] >> 1) & 3 == 1 else { break }
      let version = (header[1] >> 3) & 3
      let bitrateIndex = Int(header[2] >> 4)
      let rateIndex = Int((header[2] >> 2) & 3)
      guard version != 1, (1...14).contains(bitrateIndex), rateIndex < 3 else { break }
      let padding = Int((header[2] >> 1) & 1)
      let length: Int
      if version == 3 {
        length = 144_000 * bitratesV1[bitrateIndex] / [44100, 48000, 32000][rateIndex] + padding
      } else {
        let rates = version == 2 ? [22050, 24000, 16000] : [11025, 12000, 8000]
        length = 72_000 * bitratesV2[bitrateIndex] / rates[rateIndex] + padding
      }
      guard length > 4, position + UInt64(length) <= r.size else { break }
      position += UInt64(length)
      frames += 1
    }
    guard frames >= 8 else { return nil }
    if let trailer = r.bytes(position, 3), trailer.hasPrefix("TAG"), position + 128 <= r.size {
      position += 128
    }
    return Hit(fileExtension: "mp3", size: position - start)
  }

  // MARK: Helpers

  private static func isASCIILetter(_ byte: UInt8) -> Bool {
    (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
  }

  private static func isASCIIDigit(_ byte: UInt8) -> Bool { (0x30...0x39).contains(byte) }
}
