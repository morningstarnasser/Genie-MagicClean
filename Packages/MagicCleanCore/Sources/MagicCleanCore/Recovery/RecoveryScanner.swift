import Foundation

/// Finds recoverable files on a block source without writing anything.
public struct RecoveryScanner: Sendable {
  private let source: any BlockSource
  private static let chunkSize = 4 << 20
  private static let sectorSize = 512

  public init(source: any BlockSource) {
    self.source = source
  }

  /// Scans the source. Runs synchronously; call it off the main actor.
  ///
  /// Throws `CancellationError` when the surrounding task is cancelled.
  public func scan(
    mode: ScanMode, progress: @Sendable (ScanProgress) -> Void = { _ in }
  ) throws -> [FoundFile] {
    var reader = ByteReader(source: source)
    var files: [FoundFile] = []

    for entry in deletedEntries() {
      try Task.checkCancellation()
      let ext = entry.name.split(separator: ".").last.map { $0.lowercased() } ?? ""
      var metadata = MetadataReader.read(
        &reader, offset: entry.offset, size: entry.size, fileExtension: ext)
      metadata.created = entry.created
      metadata.modified = entry.modified
      files.append(
        FoundFile(
          id: files.count, name: entry.name, folder: entry.folder, offset: entry.offset,
          size: entry.size, origin: .directoryEntry,
          chance: chance(for: entry, &reader), metadata: metadata))
    }
    progress(
      ScanProgress(
        phase: .directories, bytesScanned: 0, totalBytes: source.size, newFiles: files,
        filesFound: files.count))
    guard mode == .deep else { return files }

    let known = Set(files.map(\.offset))
    var counters: [FileKind: Int] = [:]
    var position: UInt64 = 0
    while position < source.size {
      try Task.checkCancellation()
      let chunk = try source.read(offset: position, length: Self.chunkSize)
      guard !chunk.isEmpty else { break }
      var fresh: [FoundFile] = []
      var jump: UInt64?

      var index = 0
      while index + 16 <= chunk.count {
        let candidate = chunk.withUnsafeBufferPointer {
          FormatParser.looksLikeStart($0.baseAddress! + index)
        }
        let offset = position + UInt64(index)
        guard candidate, let hit = FormatParser.detect(&reader, at: offset) else {
          index += Self.sectorSize
          continue
        }
        if !known.contains(offset) {
          let kind = FileKind(fileExtension: hit.fileExtension)
          counters[kind, default: 0] += 1
          fresh.append(
            FoundFile(
              id: files.count + fresh.count,
              name: Self.generatedName(kind, counters[kind]!, hit.fileExtension),
              folder: "", offset: offset, size: hit.size, origin: .signature, chance: .high,
              metadata: MetadataReader.read(
                &reader, offset: offset, size: hit.size, fileExtension: hit.fileExtension)))
        }
        // Continue at the first sector after the file, which may lie beyond this chunk.
        let sector = UInt64(Self.sectorSize)
        let next = (offset + hit.size + sector - 1) / sector * sector
        if next >= position + UInt64(chunk.count) {
          jump = next
          break
        }
        index = Int(next - position)
      }

      files += fresh
      position = jump ?? position + UInt64(chunk.count)
      progress(
        ScanProgress(
          phase: .signatures, bytesScanned: min(position, source.size), totalBytes: source.size,
          newFiles: fresh, filesFound: files.count))
    }
    return files
  }

  private func deletedEntries() -> [DeletedEntry] {
    VolumeLocator.volumeOffsets(in: source).flatMap { base -> [DeletedEntry] in
      if let fat = FATScanner(source: source, base: base) { return fat.deletedEntries() }
      if let exfat = ExFATScanner(source: source, base: base) { return exfat.deletedEntries() }
      return []
    }
    // macOS scatters AppleDouble companions (`._name`) on FAT volumes; they are not user files.
    .filter { !$0.name.hasPrefix("._") && !$0.name.hasPrefix(".") }
  }

  /// A directory entry only says where a file used to start. Check what is there now.
  private func chance(for entry: DeletedEntry, _ reader: inout ByteReader) -> RecoveryChance {
    guard let head = reader.bytes(entry.offset, Int(min(512, entry.size))) else { return .low }
    if head.allSatisfy({ $0 == 0 }) { return .low }
    let expected = entry.name.split(separator: ".").last.map { $0.lowercased() } ?? ""
    guard FileKind(fileExtension: expected) != .other,
      !["txt", "csv", "md", "rtf"].contains(expected)
    else { return .medium }
    guard let hit = FormatParser.detect(&reader, at: entry.offset) else { return .low }
    return FileKind(fileExtension: hit.fileExtension) == FileKind(fileExtension: expected)
      ? .high : .low
  }

  private static func generatedName(_ kind: FileKind, _ number: Int, _ ext: String) -> String {
    let stem =
      switch kind {
      case .image: "Bild"
      case .video: "Video"
      case .audio: "Audio"
      case .document: "Dokument"
      case .archive: "Archiv"
      case .other: "Datei"
      }
    return "\(stem)_\(String(format: "%04d", number)).\(ext)"
  }
}
