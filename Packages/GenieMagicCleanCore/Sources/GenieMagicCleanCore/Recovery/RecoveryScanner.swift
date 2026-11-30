import Foundation

/// Finds recoverable files on a block source without writing anything.
public struct RecoveryScanner: Sendable {
  private let source: any BlockSource
  private static let chunkSize = 4 << 20
  private static let sectorSize: UInt64 = 512

  public init(source: any BlockSource) {
    self.source = source
  }

  /// Scans the source. Runs synchronously; call it off the main actor.
  ///
  /// Throws `CancellationError` when the surrounding task is cancelled.
  ///
  /// - Parameter kinds: The categories to look for. Files of other kinds are not listed and,
  ///   more to the point, not checked: on a drive with thousands of deleted entries, a search
  ///   for documents alone skips the spot reads for every photo.
  public func scan(
    mode: ScanMode, scope: ScanScope = .freeSpace, kinds: Set<FileKind> = FileKind.all,
    progress: @Sendable (ScanProgress) -> Void = { _ in }
  ) throws -> [FoundFile] {
    // Every read of this scan goes through the recorder, so a failing drive is noticed even
    // where an unreadable cluster is deliberately treated as empty.
    let source = RecordingSource(self.source)
    var reader = ByteReader(source: source)
    // Deleted entries point all over the drive. Checking each one should cost a small read,
    // not a megabyte, or a card with thousands of entries spends hours on spot checks.
    var spotReader = ByteReader(source: source, windowSize: 64 << 10)
    var files: [FoundFile] = []
    let volumes = recognisedVolumes(in: source)

    // The directory phase can take minutes on a full drive. It reports as it goes, so the
    // interface can show that work is happening and list files as they are checked.
    var directoriesRead = 0
    // The walk keeps the callback in its state, which the compiler treats as escaping,
    // although nothing outlives this call.
    let entries = withoutActuallyEscaping(progress) { progress in
      deletedEntries(in: volumes) { directories, _ in
        directoriesRead = directories
        progress(
          ScanProgress(
            phase: .directories, bytesScanned: 0, totalBytes: 0, newFiles: [], filesFound: 0,
            directoriesRead: directories))
      }
    }
    try Task.checkCancellation()
    var reported = 0
    for entry in entries where kinds.contains(FileKind(fileExtension: entry.fileExtension)) {
      try Task.checkCancellation()
      // Once the drive has failed there is nothing left to check. The entries read so far
      // are still worth listing, without a verdict on their chances.
      var metadata = FileMetadata()
      var verdict = RecoveryChance.medium
      if source.failure == nil {
        metadata = MetadataReader.read(
          &spotReader, offset: entry.offset, size: entry.size, fileExtension: entry.fileExtension)
        verdict = chance(for: entry, &spotReader)
        if source.failure != nil {
          metadata = FileMetadata()
          verdict = .medium
        }
      }
      metadata.created = entry.created
      metadata.modified = entry.modified
      files.append(
        FoundFile(
          id: files.count, name: entry.name, folder: entry.folder, offset: entry.offset,
          size: entry.size, origin: .directoryEntry, chance: verdict, metadata: metadata))
      if files.count - reported >= 20 {
        progress(
          ScanProgress(
            phase: .directories, bytesScanned: 0, totalBytes: 0,
            newFiles: Array(files[reported...]), filesFound: files.count,
            directoriesRead: directoriesRead))
        reported = files.count
      }
    }

    if let failure = source.failure {
      // Hand over what was found, then say that the drive failed.
      progress(
        ScanProgress(
          phase: .directories, bytesScanned: 0, totalBytes: 0, newFiles: Array(files[reported...]),
          filesFound: files.count, directoriesRead: directoriesRead))
      try Task.checkCancellation()
      throw failure
    }

    let ranges = Self.merged(regions(for: scope, volumes: volumes))
    let total = ranges.reduce(UInt64(0)) { $0 + UInt64($1.count) }
    progress(
      ScanProgress(
        phase: mode == .deep ? .signatures : .directories, bytesScanned: 0, totalBytes: total,
        newFiles: Array(files[reported...]), filesFound: files.count,
        directoriesRead: directoriesRead))
    guard mode == .deep else { return files }

    // Every deleted entry counts as known, also those of kinds nobody asked for: the
    // signature search must not bring them back under a generated name.
    let known = Set(entries.map(\.offset))
    var counters: [FileKind: Int] = [:]
    var scanned: UInt64 = 0
    // A file found in one region can reach into the next; never report its inside again.
    var resume: UInt64 = 0

    for range in ranges {
      var position = max(range.lowerBound, resume)
      position = (position + Self.sectorSize - 1) / Self.sectorSize * Self.sectorSize
      scanned += min(position, range.upperBound) - range.lowerBound

      while position < range.upperBound {
        try Task.checkCancellation()
        let want = Int(min(UInt64(Self.chunkSize), range.upperBound - position))
        let chunk = try source.read(offset: position, length: want)
        guard !chunk.isEmpty else { break }
        var fresh: [FoundFile] = []
        var jump: UInt64?

        var index = 0
        while index + 16 <= chunk.count {
          let candidate = chunk.withUnsafeBufferPointer {
            FormatParser.looksLikeStart($0.baseAddress! + index)
          }
          let offset = position + UInt64(index)
          // Parse out of the chunk already in memory instead of asking the device again.
          if candidate { reader.adopt(chunk, at: position) }
          guard candidate, let hit = FormatParser.detect(&reader, at: offset) else {
            index += Int(Self.sectorSize)
            continue
          }
          let kind = FileKind(fileExtension: hit.fileExtension)
          // An unwanted file is still stepped over as a whole, so nothing inside it is
          // mistaken for the start of another file.
          if !known.contains(offset), kinds.contains(kind) {
            counters[kind, default: 0] += 1
            reader.adopt(chunk, at: position)
            fresh.append(
              FoundFile(
                id: files.count + fresh.count,
                name: Self.generatedName(kind, counters[kind]!, hit.fileExtension),
                folder: "", offset: offset, size: hit.size, origin: .signature, chance: .high,
                metadata: MetadataReader.read(
                  &reader, offset: offset, size: hit.size, fileExtension: hit.fileExtension)))
          }
          // Continue at the first sector after the file, which may lie beyond this chunk.
          let next = (offset + hit.size + Self.sectorSize - 1) / Self.sectorSize * Self.sectorSize
          if next >= position + UInt64(chunk.count) {
            jump = next
            break
          }
          index = Int(next - position)
        }

        files += fresh
        let advanced = min(jump ?? position + UInt64(chunk.count), range.upperBound)
        scanned += advanced - position
        position = jump ?? position + UInt64(chunk.count)
        progress(
          ScanProgress(
            phase: .signatures, bytesScanned: min(scanned, total), totalBytes: total,
            newFiles: fresh, filesFound: files.count))
      }
      resume = max(resume, position)
    }
    return files
  }

  /// How many bytes a deep scan with this scope has to read.
  public func bytesToScan(scope: ScanScope) -> UInt64 {
    Self.merged(regions(for: scope, volumes: recognisedVolumes(in: source)))
      .reduce(UInt64(0)) { $0 + UInt64($1.count) }
  }

  private enum RecognisedVolume {
    case fat(FATScanner)
    case exfat(ExFATScanner)
  }

  private func recognisedVolumes(in source: any BlockSource) -> [RecognisedVolume] {
    VolumeLocator.volumeOffsets(in: source).compactMap { base in
      if let fat = FATScanner(source: source, base: base) { return .fat(fat) }
      if let exfat = ExFATScanner(source: source, base: base) { return .exfat(exfat) }
      return nil
    }
  }

  private func regions(for scope: ScanScope, volumes: [RecognisedVolume]) -> [Range<UInt64>] {
    let everything = [0..<source.size]
    guard scope == .freeSpace, !volumes.isEmpty else { return everything }
    let free = volumes.flatMap { volume -> [Range<UInt64>] in
      switch volume {
      case .fat(let scanner): scanner.freeRanges()
      case .exfat(let scanner): scanner.freeRanges()
      }
    }
    .map { $0.lowerBound..<min($0.upperBound, source.size) }
    .filter { !$0.isEmpty }
    // No readable allocation data means we cannot tell what is free; read it all.
    return free.isEmpty && volumes.isEmpty ? everything : free
  }

  /// Sorts ranges and joins the ones that touch or overlap.
  static func merged(_ ranges: [Range<UInt64>]) -> [Range<UInt64>] {
    var result: [Range<UInt64>] = []
    for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
      if let last = result.last, range.lowerBound <= last.upperBound {
        result[result.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
      } else {
        result.append(range)
      }
    }
    return result
  }

  private func deletedEntries(
    in volumes: [RecognisedVolume], report: @escaping (Int, Int) -> Void
  ) -> [DeletedEntry] {
    volumes.flatMap { volume -> [DeletedEntry] in
      switch volume {
      case .fat(let scanner): scanner.deletedEntries(report: report)
      case .exfat(let scanner): scanner.deletedEntries(report: report)
      }
    }
    // macOS scatters AppleDouble companions (`._name`) on FAT volumes; they are not user files.
    .filter { !$0.name.hasPrefix(".") }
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
