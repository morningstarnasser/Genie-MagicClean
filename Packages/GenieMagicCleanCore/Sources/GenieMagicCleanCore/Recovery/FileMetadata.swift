import Foundation
import ImageIO

/// Everything known about a found file beyond its name and size.
public struct FileMetadata: Sendable, Hashable {
  /// Creation time recorded by the file system.
  public var created: Date?
  /// Last change recorded by the file system.
  public var modified: Date?
  /// A date stored inside the file: when a photo was taken, a PDF or video was created.
  public var contentDate: Date?
  /// Pixel size of an image, such as "4032 × 3024".
  public var dimensions: String?
  /// Camera make and model from EXIF.
  public var camera: String?
  /// Where a photo was taken, as "latitude, longitude".
  public var location: String?
  /// Document title.
  public var title: String?
  /// Playing time of audio or video, in seconds.
  public var duration: Double?

  public init() {}

  /// The most meaningful date for sorting a file into a time period.
  public var bestDate: Date? { contentDate ?? modified ?? created }
}

/// Decodes the packed date and time that FAT, exFAT and ZIP share.
enum DOSTime {
  /// - Parameter quarterHoursFromUTC: exFAT's time zone field. `nil` means local time.
  static func date(date: Int, time: Int, quarterHoursFromUTC: Int? = nil) -> Date? {
    let year = 1980 + (date >> 9)
    let month = (date >> 5) & 0x0F
    let day = date & 0x1F
    guard date != 0, (1...12).contains(month), (1...31).contains(day) else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = quarterHoursFromUTC.flatMap { TimeZone(secondsFromGMT: $0 * 900) } ?? .current
    return calendar.date(
      from: DateComponents(
        year: year, month: month, day: day, hour: time >> 11, minute: (time >> 5) & 0x3F,
        second: (time & 0x1F) * 2))
  }

  /// exFAT stores the offset as a signed 7-bit count of quarter hours, valid when bit 7 is set.
  static func quarterHours(fromExFAT byte: UInt8) -> Int? {
    guard byte & 0x80 != 0 else { return nil }
    let value = Int(byte & 0x7F)
    return value >= 64 ? value - 128 : value
  }
}

/// Reads what a file says about itself: EXIF, PDF info, movie headers.
enum MetadataReader {
  /// EXIF, PDF info and movie headers sit near the start or end of a file.
  private static let headLength = 128 << 10

  static func read(_ reader: inout ByteReader, offset: UInt64, size: UInt64, fileExtension: String)
    -> FileMetadata
  {
    var metadata = FileMetadata()
    let headCount = Int(min(UInt64(headLength), size))
    guard let head = reader.bytes(offset, headCount) else { return metadata }

    switch fileExtension {
    case "jpg", "jpeg", "png", "gif", "bmp", "heic", "avif", "webp", "tif", "tiff":
      image(head, &metadata)
    case "pdf":
      let tailStart = size > UInt64(headLength) ? offset + size - UInt64(headLength) : offset
      let tail = size > UInt64(headLength) ? reader.bytes(tailStart, headLength) ?? [] : []
      // ISO 8859-1 maps every byte to a character, so binary data can be searched as text.
      pdf(String(bytes: head + tail, encoding: .isoLatin1) ?? "", &metadata)
    case "mp4", "mov", "m4v", "m4a", "3gp":
      let tail =
        size > UInt64(headLength) ? reader.bytes(offset + size - UInt64(headLength), headLength) ?? [] : []
      if !movie(head, &metadata) { _ = movie(tail, &metadata) }
    case "zip", "docx", "xlsx", "pptx", "epub", "odt":
      if head.count >= 30 {
        metadata.contentDate = DOSTime.date(date: head.le16(12), time: head.le16(10))
      }
    case "wav":
      if head.count >= 44, head.le32(28) > 0 {
        metadata.duration = Double(size - 44) / Double(head.le32(28))
      }
    default:
      break
    }
    return metadata
  }

  private static func image(_ head: [UInt8], _ metadata: inout FileMetadata) {
    guard let source = CGImageSourceCreateWithData(Data(head) as CFData, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    else { return }
    if let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int
    {
      metadata.dimensions = "\(width) × \(height)"
    }
    let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
    let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
    let stamp =
      exif?[kCGImagePropertyExifDateTimeOriginal] as? String
      ?? exif?[kCGImagePropertyExifDateTimeDigitized] as? String
      ?? tiff?[kCGImagePropertyTIFFDateTime] as? String
    if let stamp {
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
      metadata.contentDate = formatter.date(from: stamp)
    }
    let camera = [tiff?[kCGImagePropertyTIFFMake], tiff?[kCGImagePropertyTIFFModel]]
      .compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    if !camera.isEmpty { metadata.camera = camera.joined(separator: " ") }

    if let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any],
      let latitude = gps[kCGImagePropertyGPSLatitude] as? Double,
      let longitude = gps[kCGImagePropertyGPSLongitude] as? Double
    {
      let south = (gps[kCGImagePropertyGPSLatitudeRef] as? String) == "S"
      let west = (gps[kCGImagePropertyGPSLongitudeRef] as? String) == "W"
      metadata.location = String(
        format: "%.5f, %.5f", south ? -latitude : latitude, west ? -longitude : longitude)
    }
  }

  private static func pdf(_ text: String, _ metadata: inout FileMetadata) {
    if let match = text.firstMatch(of: /\/CreationDate\s*\(D:(\d{4})(\d{2})(\d{2})(\d{2})?(\d{2})?(\d{2})?/) {
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = .current
      metadata.contentDate = calendar.date(
        from: DateComponents(
          year: Int(match.1), month: Int(match.2), day: Int(match.3),
          hour: match.4.flatMap { Int($0) } ?? 0, minute: match.5.flatMap { Int($0) } ?? 0,
          second: match.6.flatMap { Int($0) } ?? 0))
    }
    if let match = text.firstMatch(of: /\/Title\s*\(([^)\\]{1,200})\)/) {
      let title = String(match.1).trimmingCharacters(in: .whitespaces)
      if !title.isEmpty { metadata.title = title }
    }
  }

  /// Reads creation time and duration from a movie header box. Returns whether one was found.
  private static func movie(_ bytes: [UInt8], _ metadata: inout FileMetadata) -> Bool {
    let pattern = Array("mvhd".utf8)
    guard bytes.count > 40,
      let index = bytes.indices.dropLast(36).first(where: {
        bytes[$0] == pattern[0] && bytes.hasPrefix("mvhd", at: $0)
      })
    else { return false }
    let version = bytes[index + 4]
    let created: UInt64
    let timescale: UInt64
    let duration: UInt64
    if version == 1 {
      guard index + 36 <= bytes.count else { return false }
      created = bytes.be64(index + 8)
      timescale = bytes.be32(index + 24)
      duration = bytes.be64(index + 28)
    } else {
      created = bytes.be32(index + 8)
      timescale = bytes.be32(index + 16)
      duration = bytes.be32(index + 20)
    }
    // Movie times count seconds from 1904-01-01.
    let epochOffset: UInt64 = 2_082_844_800
    if created > epochOffset {
      metadata.contentDate = Date(timeIntervalSince1970: Double(created - epochOffset))
    }
    if timescale > 0, duration > 0 { metadata.duration = Double(duration) / Double(timescale) }
    return true
  }
}
