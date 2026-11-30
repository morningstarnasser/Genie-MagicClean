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
