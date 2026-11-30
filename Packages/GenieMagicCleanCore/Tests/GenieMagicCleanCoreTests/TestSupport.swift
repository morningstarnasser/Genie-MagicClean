import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import GenieMagicCleanCore

/// A block source held in memory.
struct MemoryBlockSource: BlockSource {
  let bytes: [UInt8]
  var identifier: String { "memory" }
  var size: UInt64 { UInt64(bytes.count) }

  func read(offset: UInt64, length: Int) throws -> [UInt8] {
    guard offset < size else { return [] }
    let start = Int(offset)
    return Array(bytes[start..<min(bytes.count, start + length)])
  }
}

/// A block source whose reads fail inside one byte range, like a drive with bad sectors.
struct FailingBlockSource: BlockSource {
  let bytes: [UInt8]
  let bad: Range<UInt64>
  var identifier: String { "failing" }
  var size: UInt64 { UInt64(bytes.count) }

  func read(offset: UInt64, length: Int) throws -> [UInt8] {
    let end = min(size, offset + UInt64(length))
    if offset < bad.upperBound, end > bad.lowerBound {
      throw BlockSourceError.readFailed(offset: offset, errno: EIO)
    }
    return Array(bytes[Int(offset)..<Int(end)])
  }
}

/// Every suite that attaches real disk images lives in here and runs one test at a time.
///
/// Attaching, erasing and detaching several images at once races with the system's disk
/// arbitration: `hdiutil` then fails ("no mountable file systems"), or `diskutil` reports a
/// volume that is only half there. One at a time, it is reliable.
@Suite(.serialized) enum DiskImageSuites {}

/// Runs `hdiutil`, trying again when the system is briefly not ready.
@discardableResult
func hdiutil(_ arguments: String...) throws -> String {
  var lastError: Error = Fixtures.FixtureError.failed("hdiutil")
  for attempt in 0..<3 {
    do {
      return try run("/usr/bin/hdiutil", arguments)
    } catch {
      lastError = error
      // `create` refuses to overwrite what a failed attempt may have left behind.
      if arguments.first == "create", let path = arguments.last {
        try? FileManager.default.removeItem(atPath: path)
      }
      usleep(useconds_t(300_000 * (attempt + 1)))
    }
  }
  throw lastError
}

@discardableResult
func run(_ tool: String, _ arguments: String...) throws -> String {
  try run(tool, arguments)
}

@discardableResult
func run(_ tool: String, _ arguments: [String]) throws -> String {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: tool)
  process.arguments = arguments
  let pipe = Pipe()
  process.standardOutput = pipe
  process.standardError = pipe
  process.standardInput = FileHandle.nullDevice
  try process.run()
  let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
  process.waitUntilExit()
  guard process.terminationStatus == 0 else {
    throw ShellError(command: tool, status: process.terminationStatus, output: output)
  }
  return output
}

/// A scratch folder that is removed when the value goes away.
final class Scratch {
  let url: URL

  init() throws {
    url = FileManager.default.temporaryDirectory
      .appendingPathComponent("genie-magicclean-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  deinit { try? FileManager.default.removeItem(at: url) }

  func file(_ name: String) -> URL { url.appendingPathComponent(name) }
}

/// Real files of every format the deep scan understands, generated with system frameworks.
enum Fixtures {
  /// Writes one file per format into `directory` and returns them by file name.
  static func writeAll(to directory: URL) throws -> [String: URL] {
    var files: [String: URL] = [:]
    let image = try picture()
    for (name, type) in [
      ("foto.jpg", UTType.jpeg), ("grafik.png", .png), ("animation.gif", .gif), ("scan.bmp", .bmp),
    ] {
      let url = directory.appendingPathComponent(name)
      let destination = try unwrap(
        CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
      CGImageDestinationAddImage(destination, image, nil)
      guard CGImageDestinationFinalize(destination) else { throw FixtureError.failed(name) }
      files[name] = url
    }

    let pdf = directory.appendingPathComponent("vertrag.pdf")
    var box = CGRect(x: 0, y: 0, width: 400, height: 300)
    let context = try unwrap(CGContext(pdf as CFURL, mediaBox: &box, nil))
    for page in 0..<3 {
      context.beginPDFPage(nil)
      context.setFillColor(CGColor(red: 0.1 * CGFloat(page), green: 0.4, blue: 0.7, alpha: 1))
      context.fill(CGRect(x: 40, y: 40, width: 320, height: 220))
      context.endPDFPage()
    }
    context.closePDF()
    files["vertrag.pdf"] = pdf

    let wav = directory.appendingPathComponent("aufnahme.wav")
    try Data(waveFile(seconds: 2)).write(to: wav)
    files["aufnahme.wav"] = wav

    let m4a = directory.appendingPathComponent("lied.m4a")
    try run("/usr/bin/afconvert", "-f", "m4af", "-d", "aac", wav.path, m4a.path)
    files["lied.m4a"] = m4a

    let mp3 = directory.appendingPathComponent("podcast.mp3")
    try Data(syntheticMP3(frames: 200)).write(to: mp3)
    files["podcast.mp3"] = mp3

    let text = directory.appendingPathComponent("notizen.txt")
    try Data(String(repeating: "Einkaufsliste: Brot, Milch, Kaffee.\n", count: 400).utf8).write(to: text)
    files["notizen.txt"] = text

    files["bericht.docx"] = try officeArchive(
      named: "bericht.docx", in: directory,
      entries: ["[Content_Types].xml": "<Types/>", "word/document.xml": xmlBody()])
    files["archiv.zip"] = try officeArchive(
      named: "archiv.zip", in: directory, entries: ["eins.txt": xmlBody(), "zwei.txt": "zwei"])
    return files
  }

  /// A JPEG carrying EXIF capture time, camera and GPS position, like a photo from a camera.
  static func photoWithEXIF(to url: URL) throws {
    let destination = try unwrap(
      CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
    let properties: [CFString: Any] = [
      kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2019:07:14 10:30:00"],
      kCGImagePropertyTIFFDictionary: [
        kCGImagePropertyTIFFMake: "Canon", kCGImagePropertyTIFFModel: "EOS R5",
      ],
      kCGImagePropertyGPSDictionary: [
        kCGImagePropertyGPSLatitude: 47.3769, kCGImagePropertyGPSLatitudeRef: "N",
        kCGImagePropertyGPSLongitude: 8.5417, kCGImagePropertyGPSLongitudeRef: "E",
      ],
    ]
    CGImageDestinationAddImage(destination, try picture(), properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw FixtureError.failed("exif") }
  }

  /// A PDF with a title in its info dictionary.
  static func titledPDF(to url: URL, title: String) throws {
    var box = CGRect(x: 0, y: 0, width: 300, height: 200)
    let info = [kCGPDFContextTitle: title] as CFDictionary
    let context = try unwrap(CGContext(url as CFURL, mediaBox: &box, info))
    context.beginPDFPage(nil)
    context.fill(CGRect(x: 20, y: 20, width: 100, height: 100))
    context.endPDFPage()
    context.closePDF()
  }

  /// File names the deep scan can find by signature alone.
  static let carvable = [
    "foto.jpg", "grafik.png", "animation.gif", "scan.bmp", "vertrag.pdf", "aufnahme.wav",
    "lied.m4a", "podcast.mp3", "bericht.docx", "archiv.zip",
  ]

  enum FixtureError: Error { case failed(String) }

  private static func unwrap<T>(_ value: T?) throws -> T {
    guard let value else { throw FixtureError.failed(String(describing: T.self)) }
    return value
  }

  static func picture() throws -> CGImage {
    let width = 320
    let height = 240
    let context = try unwrap(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    for band in 0..<24 {
      context.setFillColor(
        CGColor(red: CGFloat(band) / 24, green: 0.3, blue: 1 - CGFloat(band) / 24, alpha: 1))
      context.fill(CGRect(x: 0, y: band * 10, width: width, height: 10))
      context.setFillColor(CGColor(red: 1, green: CGFloat(band % 5) / 5, blue: 0.2, alpha: 1))
      context.fillEllipse(in: CGRect(x: band * 13, y: band * 9, width: 30, height: 30))
    }
    return try unwrap(context.makeImage())
  }

  private static func waveFile(seconds: Int) -> [UInt8] {
    let rate = 22050
    let samples = rate * seconds
    var data: [UInt8] = []
    func le32(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(value >> ($0 * 8) & 0xFF) } }
    func le16(_ value: Int) -> [UInt8] { (0..<2).map { UInt8(value >> ($0 * 8) & 0xFF) } }
    data += Array("RIFF".utf8) + le32(36 + samples * 2) + Array("WAVEfmt ".utf8)
    data += le32(16) + le16(1) + le16(1) + le32(rate) + le32(rate * 2) + le16(2) + le16(16)
    data += Array("data".utf8) + le32(samples * 2)
    for index in 0..<samples {
      let value = Int(sin(Double(index) * 0.06) * 12000) & 0xFFFF
      data += le16(value)
    }
    return data
  }

  /// An ID3v2 tag followed by valid MPEG-1 Layer III frame headers (128 kbit/s, 44.1 kHz).
  private static func syntheticMP3(frames: Int) -> [UInt8] {
    var data: [UInt8] = Array("ID3".utf8) + [3, 0, 0, 0, 0, 0, 20] + [UInt8](repeating: 0, count: 20)
    for frame in 0..<frames {
      data += [0xFF, 0xFB, 0x90, 0x00]
      data += (0..<413).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ frame) }
    }
    return data
  }

  private static func xmlBody() -> String {
    "<w:document>" + (0..<300).map { "<w:p>Absatz \($0) mit etwas Text.</w:p>" }.joined() + "</w:document>"
  }

  private static func officeArchive(named name: String, in directory: URL, entries: [String: String])
    throws -> URL
  {
    let staging = directory.appendingPathComponent("staging-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: staging) }
    for (path, content) in entries {
      let url = staging.appendingPathComponent(path)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(content.utf8).write(to: url)
    }
    let archive = directory.appendingPathComponent(name)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
    process.arguments = ["-q", "-r", "-X", archive.path, "."]
    process.currentDirectoryURL = staging
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw FixtureError.failed(name) }
    return archive
  }
}

/// A disk image created for one test. Never touches a real drive.
struct TestImage {
  let url: URL
  let volumeName: String

  struct Attachment {
    let device: String
    let mountPoint: String?
    /// Whole-disk identifier such as `disk21`.
    var identifier: String { RecoveryWriter.wholeDisk(device) }
  }

  /// Creates an image with the given file system directly on the device, no partition map.
  static func create(fileSystem: String, megabytes: Int = 48, in directory: URL) throws -> TestImage {
    let name = "MC" + UUID().uuidString.prefix(6).uppercased()
    let url = directory.appendingPathComponent("\(name).dmg")
    try hdiutil(
      "create", "-size", "\(megabytes)m", "-fs", fileSystem, "-volname", name,
      "-layout", "NONE", "-o", url.path)
    return TestImage(url: url, volumeName: name)
  }

  func attach() throws -> Attachment {
    let output = try hdiutil("attach", url.path, "-nobrowse", "-plist")
    let plist = try PropertyListSerialization.propertyList(from: Data(output.utf8), format: nil)
    let entities = (plist as? [String: Any])?["system-entities"] as? [[String: Any]] ?? []
    guard let device = entities.compactMap({ $0["dev-entry"] as? String }).min(by: { $0.count < $1.count })
    else { throw Fixtures.FixtureError.failed("attach") }
    let mountPoint = entities.compactMap { $0["mount-point"] as? String }.first
    return Attachment(device: device, mountPoint: mountPoint)
  }

  /// Detaches the image. A device can be busy for a moment right after use, so this retries
  /// until the system no longer lists it.
  static func detach(_ attachment: Attachment) {
    for attempt in 0..<8 {
      _ = try? hdiutil("detach", attachment.device, "-force")
      let attached = (try? hdiutil("info")) ?? ""
      if !attached.contains(attachment.device + "\t") && !attached.contains(attachment.device + "\n") {
        return
      }
      usleep(useconds_t(200_000 * (attempt + 1)))
    }
  }

  /// Mounts the image, lets `body` work on the volume, then unmounts it again.
  func withMounted<T>(_ body: (URL, Attachment) throws -> T) throws -> T {
    let attachment = try attach()
    defer { Self.detach(attachment) }
    guard let mountPoint = attachment.mountPoint else { throw Fixtures.FixtureError.failed("mount") }
    let result = try body(URL(fileURLWithPath: mountPoint), attachment)
    sync()
    return result
  }
}

/// Wraps a block source and counts how many bytes are read through it.
final class CountingBlockSource: BlockSource, @unchecked Sendable {
  private let base: any BlockSource
  private let counter = Locked<UInt64>(0)

  init(_ base: any BlockSource) { self.base = base }

  var size: UInt64 { base.size }
  var identifier: String { base.identifier }
  var bytesRead: UInt64 { counter.withLock { $0 } }

  func read(offset: UInt64, length: Int) throws -> [UInt8] {
    let bytes = try base.read(offset: offset, length: length)
    counter.withLock { $0 += UInt64(bytes.count) }
    return bytes
  }
}
