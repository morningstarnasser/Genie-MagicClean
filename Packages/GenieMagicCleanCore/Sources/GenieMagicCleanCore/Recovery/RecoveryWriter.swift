import CryptoKit
import Foundation

public struct RecoveredItem: Sendable, Hashable {
  public let file: FoundFile
  public let url: URL
  public let sha256: String
}

/// How restored files are arranged in the destination folder.
public enum RecoveryLayout: String, Sendable, CaseIterable, Hashable {
  /// `Bilder/2024/2024-07/foto.jpg`
  case byKindAndDate
  /// `Bilder/foto.jpg`
  case byKind
  /// Everything directly in the destination folder.
  case flat
}

public enum RecoveryError: Error, Equatable, Sendable {
  /// Writing recovered files onto the drive being scanned would overwrite what is left of them.
  case destinationOnSource
  case destinationNotWritable
}

/// Copies found files out of a block source into a folder.
public struct RecoveryWriter: Sendable {
  private let source: any BlockSource
  private static let chunkSize = 1 << 20

  public init(source: any BlockSource) {
    self.source = source
  }

  /// Restores `files` into `directory`.
  ///
  /// Files are sorted into folders according to `layout`, get their original timestamps back,
  /// and are listed with every known detail in a CSV and an HTML report.
  ///
  /// - Parameter sourceDrive: BSD identifier of the whole disk being recovered from, for
  ///   example `disk4`. The destination must not live on it.
  public func recover(
    _ files: [FoundFile], to directory: URL, sourceDrive: String?,
    layout: RecoveryLayout = .byKindAndDate, writeReport: Bool = true,
    progress: @Sendable (_ done: Int, _ total: Int) -> Void = { _, _ in }
  ) throws -> [RecoveredItem] {
    if let sourceDrive, Self.device(of: directory).map({ Self.wholeDisk($0) == sourceDrive }) == true {
      throw RecoveryError.destinationOnSource
    }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    guard FileManager.default.isWritableFile(atPath: directory.path) else {
      throw RecoveryError.destinationNotWritable
    }

    var items: [RecoveredItem] = []
    for (index, file) in files.enumerated() {
      try Task.checkCancellation()
      let subfolder = Self.subfolder(for: file, layout: layout)
      let folder = subfolder.isEmpty ? directory : directory.appendingPathComponent(subfolder)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let url = Self.freeURL(for: file.name, in: folder)
      let hash = try copy(file, to: url)

      // Give the file its own dates back, so it sorts correctly in Finder and Photos.
      var attributes: [FileAttributeKey: Any] = [:]
      if let created = file.metadata.created ?? file.metadata.contentDate {
        attributes[.creationDate] = created
      }
      if let modified = file.metadata.modified ?? file.metadata.bestDate {
        attributes[.modificationDate] = modified
      }
      if !attributes.isEmpty { try? FileManager.default.setAttributes(attributes, ofItemAtPath: url.path) }

      items.append(RecoveredItem(file: file, url: url, sha256: hash))
      progress(index + 1, files.count)
    }
    if writeReport, !items.isEmpty {
      try RecoveryReport.write(items, to: directory, source: source.identifier)
    }
    return items
  }

  private func copy(_ file: FoundFile, to url: URL) throws -> String {
    guard FileManager.default.createFile(atPath: url.path, contents: nil),
      let handle = try? FileHandle(forWritingTo: url)
    else { throw RecoveryError.destinationNotWritable }
    defer { try? handle.close() }

    var hasher = SHA256()
    var copied: UInt64 = 0
    while copied < file.size {
      // A large file on a slow card takes a while; stopping must not wait for it to finish.
      try Task.checkCancellation()
      let want = Int(min(UInt64(Self.chunkSize), file.size - copied))
      let chunk = try source.read(offset: file.offset + copied, length: want)
      guard !chunk.isEmpty else { break }
      hasher.update(data: chunk)
      try handle.write(contentsOf: chunk)
      copied += UInt64(chunk.count)
    }
    return hasher.finalize().hexString
  }

  /// Relative folder for a file: category, then year and month of its best known date.
  static func subfolder(for file: FoundFile, layout: RecoveryLayout) -> String {
    switch layout {
    case .flat: return ""
    case .byKind: return file.kind.folderName
    case .byKindAndDate:
      guard let date = file.metadata.bestDate else { return "\(file.kind.folderName)/Ohne Datum" }
      let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: date)
      let year = String(format: "%04d", parts.year ?? 0)
      return "\(file.kind.folderName)/\(year)/\(year)-\(String(format: "%02d", parts.month ?? 0))"
    }
  }

  /// The device node backing the file system that holds `url`, such as `/dev/disk4s1`.
  static func device(of url: URL) -> String? {
    var probe = url.standardizedFileURL
    while !FileManager.default.fileExists(atPath: probe.path), probe.path != "/" {
      probe.deleteLastPathComponent()
    }
    var info = statfs()
    guard statfs(probe.path, &info) == 0 else { return nil }
    return withUnsafeBytes(of: &info.f_mntfromname) { raw in
      String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
    }
  }

  /// `/dev/disk4s1` becomes `disk4`.
  static func wholeDisk(_ device: String) -> String {
    let name = device.replacingOccurrences(of: "/dev/", with: "")
    guard name.hasPrefix("disk") else { return name }
    let digits = name.dropFirst(4).prefix { $0.isNumber }
    return "disk" + digits
  }

  static func freeURL(for name: String, in directory: URL) -> URL {
    let safe = name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
    var url = directory.appendingPathComponent(safe)
    let ext = url.pathExtension
    let stem = url.deletingPathExtension().lastPathComponent
    var counter = 2
    while FileManager.default.fileExists(atPath: url.path) {
      let candidate = ext.isEmpty ? "\(stem) \(counter)" : "\(stem) \(counter).\(ext)"
      url = directory.appendingPathComponent(candidate)
      counter += 1
    }
    return url
  }
}
