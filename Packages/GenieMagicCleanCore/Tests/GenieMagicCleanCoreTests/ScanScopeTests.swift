import Foundation
import Testing

@testable import GenieMagicCleanCore

extension DiskImageSuites {
  /// A deep scan of free space only must find the same deleted files as a scan of the whole
  /// drive, while reading far less of it.
  @Suite struct ScanScopeTests {
    struct Prepared {
      let scratch: Scratch
      let image: TestImage
      /// SHA-256 of the files that were deleted, by name.
      let deleted: [String: String]
      /// SHA-256 of a large file that still exists on the volume.
      let kept: String
    }

    /// A volume that is mostly full of live data, with a few deleted files.
    private func prepare(fileSystem: String) throws -> Prepared {
      let scratch = try Scratch()
      let originals = scratch.file("originale")
      try FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
      let files = try Fixtures.writeAll(to: originals).filter { Fixtures.carvable.contains($0.key) }
      let deleted = try files.mapValues { try FileHash.sha256(of: $0) }

      // A live photo, repeated to fill most of the volume. It must not show up as "recovered".
      let keeper = scratch.file("bleibt.jpg")
      try Fixtures.photoWithEXIF(to: keeper)
      let kept = try FileHash.sha256(of: keeper)

      let image = try TestImage.create(fileSystem: fileSystem, megabytes: 64, in: scratch.url)
      try image.withMounted { volume, _ in
        var copies: [URL] = []
        for (name, url) in files {
          let target = volume.appendingPathComponent(name)
          try FileManager.default.copyItem(at: url, to: target)
          copies.append(target)
        }
        try FileManager.default.copyItem(at: keeper, to: volume.appendingPathComponent("bleibt.jpg"))
        try Data(repeating: 0x5A, count: 40 << 20).write(to: volume.appendingPathComponent("gross.bin"))
        sync()
        for copy in copies { try FileManager.default.removeItem(at: copy) }
      }
      return Prepared(scratch: scratch, image: image, deleted: deleted, kept: kept)
    }

    private func restoredHashes(_ files: [FoundFile], from source: any BlockSource, in scratch: Scratch)
      throws -> Set<String>
    {
      let output = scratch.file("out-\(UUID().uuidString)")
      let items = try RecoveryWriter(source: source).recover(files, to: output, sourceDrive: nil)
      return Set(items.map(\.sha256))
    }

    @Test(arguments: ["MS-DOS FAT32", "ExFAT"])
    func `free-space scan finds every deleted file and skips live data`(fileSystem: String) throws {
      let prepared = try prepare(fileSystem: fileSystem)
      let whole = CountingBlockSource(try FileBlockSource(url: prepared.image.url))
      let free = CountingBlockSource(try FileBlockSource(url: prepared.image.url))

      let everything = try RecoveryScanner(source: whole).scan(mode: .deep, scope: .wholeDrive)
      let onlyFree = try RecoveryScanner(source: free).scan(mode: .deep, scope: .freeSpace)

      let fromFree = try restoredHashes(onlyFree, from: free, in: prepared.scratch)
      let fromWhole = try restoredHashes(everything, from: whole, in: prepared.scratch)
      for (name, hash) in prepared.deleted {
        #expect(fromFree.contains(hash), "\(name) missing from free-space scan on \(fileSystem)")
        #expect(fromWhole.contains(hash), "\(name) missing from whole-drive scan on \(fileSystem)")
      }

      // The file that still exists is found by reading everything, but is not "lost".
      #expect(fromWhole.contains(prepared.kept))
      #expect(!fromFree.contains(prepared.kept))
    }

    @Test(arguments: ["MS-DOS FAT32", "ExFAT"])
    func `free-space scan reads a fraction of a mostly full volume`(fileSystem: String) throws {
      let prepared = try prepare(fileSystem: fileSystem)
      let source = CountingBlockSource(try FileBlockSource(url: prepared.image.url))
      let scanner = RecoveryScanner(source: source)

      let toScan = scanner.bytesToScan(scope: .freeSpace)
      #expect(toScan < source.size / 2, "free space \(toScan) of \(source.size)")
      #expect(scanner.bytesToScan(scope: .wholeDrive) == source.size)

      let before = source.bytesRead
      _ = try scanner.scan(mode: .quick, scope: .freeSpace)
      let quick = source.bytesRead - before
      // Ten deleted entries: a spot check each, not a megabyte each.
      #expect(quick < 3 << 20, "quick scan read \(quick)")

      let middle = source.bytesRead
      _ = try scanner.scan(mode: .deep, scope: .freeSpace)
      let deep = source.bytesRead - middle
      // The free space itself, plus files and metadata that reach past a region's end.
      #expect(deep < toScan * 3 / 2, "deep scan read \(deep) for \(toScan) of free space")
      #expect(deep < source.size * 6 / 10)
    }

    @Test func `whole-drive scan does not read the device twice`() throws {
      let prepared = try prepare(fileSystem: "ExFAT")
      let source = CountingBlockSource(try FileBlockSource(url: prepared.image.url))

      _ = try RecoveryScanner(source: source).scan(mode: .deep, scope: .wholeDrive)

      // Parsing candidates used to re-read their megabyte from the device. Allow a small margin
      // for directory reads and for files that straddle a chunk boundary.
      #expect(source.bytesRead < source.size * 115 / 100, "read \(source.bytesRead) of \(source.size)")
    }

    @Test func `falls back to the whole source when no file system is recognised`() throws {
      let scratch = try Scratch()
      let photo = scratch.file("foto.jpg")
      try Fixtures.photoWithEXIF(to: photo)
      let content = [UInt8](try Data(contentsOf: photo))
      let source = MemoryBlockSource(
        bytes: [UInt8](repeating: 0, count: 8192) + content + [UInt8](repeating: 0, count: 8192))

      let scanner = RecoveryScanner(source: source)
      #expect(scanner.bytesToScan(scope: .freeSpace) == source.size)
      #expect(try scanner.scan(mode: .deep, scope: .freeSpace).count == 1)
    }

    @Test func `progress reaches the end when only part of the drive is scanned`() throws {
      let prepared = try prepare(fileSystem: "ExFAT")
      let source = try FileBlockSource(url: prepared.image.url)
      let seen = Locked<[ScanProgress]>([])

      _ = try RecoveryScanner(source: source).scan(mode: .deep, scope: .freeSpace) { update in
        seen.withLock { $0.append(update) }
      }

      let updates = seen.withLock { $0 }
      #expect(updates.last?.fraction == 1)
      #expect(updates.map(\.fraction) == updates.map(\.fraction).sorted())
      #expect(updates.allSatisfy { $0.totalBytes < source.size })
    }

    @Test func `joins ranges that touch or overlap`() {
      #expect(RecoveryScanner.merged([10..<20, 0..<5, 20..<30, 4..<6]) == [0..<6, 10..<30])
      #expect(RecoveryScanner.merged([]) == [])
    }
  }
}

extension DiskImageSuites {
  /// The first phase of a scan reads the directory tree. On a full drive that takes minutes,
  /// so it has to report progress, and it must not wander off into overwritten folders.
  @Suite struct DirectoryPhaseTests {
    /// A volume with several folders full of deleted files.
    private func imageWithManyDeletedFiles(fileSystem: String, in scratch: Scratch) throws -> TestImage {
      let image = try TestImage.create(fileSystem: fileSystem, megabytes: 48, in: scratch.url)
      try image.withMounted { volume, _ in
        var files: [URL] = []
        for folder in 0..<6 {
          let directory = volume.appendingPathComponent("Ordner \(folder)")
          try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
          for number in 0..<25 {
            let file = directory.appendingPathComponent("Notiz \(folder)-\(number).txt")
            try Data("Inhalt \(folder)-\(number)\n".utf8).write(to: file)
            files.append(file)
          }
        }
        sync()
        for file in files { try FileManager.default.removeItem(at: file) }
      }
      return image
    }

    @Test(arguments: ["MS-DOS FAT32", "ExFAT"])
    func `reports progress and hands over files while reading directories`(fileSystem: String) throws {
      let scratch = try Scratch()
      let image = try imageWithManyDeletedFiles(fileSystem: fileSystem, in: scratch)
      let source = try FileBlockSource(url: image.url)
      let seen = Locked<[ScanProgress]>([])

      let files = try RecoveryScanner(source: source).scan(mode: .quick) { update in
        seen.withLock { $0.append(update) }
      }

      #expect(files.count == 150)
      let updates = seen.withLock { $0 }
      // Several reports, not one at the very end.
      #expect(updates.count >= 5, "only \(updates.count) progress reports")
      // Every file is handed over exactly once, in batches.
      let handedOver = updates.flatMap(\.newFiles)
      #expect(handedOver.count == files.count)
      #expect(Set(handedOver.map(\.id)).count == files.count)
      #expect(updates.filter { !$0.newFiles.isEmpty }.count >= 5)
      #expect((updates.map(\.directoriesRead).max() ?? 0) >= 6)
      // No byte progress is claimed before sectors are read.
      #expect(updates.allSatisfy { $0.phase == .signatures || $0.fraction == 0 })
    }

    @Test(arguments: ["MS-DOS FAT32", "ExFAT"])
    func `does not follow a deleted folder whose space was reused`(fileSystem: String) throws {
      let scratch = try Scratch()
      let image = try TestImage.create(fileSystem: fileSystem, megabytes: 48, in: scratch.url)
      try image.withMounted { volume, _ in
        // A folder tree that is deleted, folders included.
        for folder in 0..<8 {
          let directory = volume.appendingPathComponent("Alt \(folder)/Unter")
          try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
          try Data("alt\n".utf8).write(to: directory.appendingPathComponent("datei.txt"))
        }
        sync()
        for folder in 0..<8 {
          try FileManager.default.removeItem(at: volume.appendingPathComponent("Alt \(folder)"))
        }
        sync()
        // New data takes over the freed clusters, including those of the old folders.
        var generator = SystemRandomNumberGenerator()
        let noise = Data((0..<(6 << 20)).map { _ in UInt8.random(in: 0...255, using: &generator) })
        try noise.write(to: volume.appendingPathComponent("neu.bin"))
      }
      let source = CountingBlockSource(try FileBlockSource(url: image.url))

      let files = try RecoveryScanner(source: source).scan(mode: .quick)

      // Random bytes read as directory entries would produce names full of junk and a flood
      // of entries. Only names that were really written may come back.
      let allowed: Set<String> = ["datei.txt", "_ATEI.TXT", "_atei.txt"]
      let junk = files.filter { !allowed.contains($0.name) }
      #expect(junk.isEmpty, "bogus entries: \(junk.prefix(5).map(\.name))")
      #expect(files.count <= 8)
      // And the walk stays where the directories are instead of reading the drive.
      #expect(source.bytesRead < 4 << 20, "read \(source.bytesRead) bytes for a directory walk")
    }

    @Test func `recognises real directory clusters and rejects file content`() {
      var directory = [UInt8](repeating: 0, count: 512)
      directory.replaceSubrange(0..<11, with: Array(".          ".utf8))
      directory[11] = 0x10
      directory.replaceSubrange(32..<43, with: Array("..         ".utf8))
      directory[43] = 0x10
      #expect(FATScanner.looksLikeDirectory(directory))
      #expect(!FATScanner.looksLikeDirectory([UInt8](repeating: 0xA7, count: 512)))
      #expect(
        !FATScanner.looksLikeDirectory(
          Array("%PDF-1.7 und so weiter".utf8) + [UInt8](repeating: 0, count: 100)))

      var exfat = [UInt8](repeating: 0, count: 512)
      exfat[0] = 0x05
      exfat[32] = 0x40
      exfat[64] = 0x41
      #expect(ExFATScanner.looksLikeDirectory(exfat))
      #expect(!ExFATScanner.looksLikeDirectory([UInt8](repeating: 0xA7, count: 512)))
      #expect(!ExFATScanner.looksLikeDirectory([UInt8](repeating: 0, count: 512)))
    }
  }
}
