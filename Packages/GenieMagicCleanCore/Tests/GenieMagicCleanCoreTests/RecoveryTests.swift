import Foundation
import Testing

@testable import GenieMagicCleanCore

@Suite struct FormatParserTests {
  /// Embeds a file at a sector boundary between random filler, the way it sits on a disk.
  private func embedded(_ content: [UInt8]) -> (source: MemoryBlockSource, offset: Int) {
    var generator = SystemRandomNumberGenerator()
    let offset = 512 * 37
    var bytes = (0..<offset).map { _ in UInt8.random(in: 0...255, using: &generator) }
    bytes += content
    bytes += [UInt8](repeating: 0, count: 512 - content.count % 512)
    bytes += (0..<512 * 20).map { _ in UInt8.random(in: 0...255, using: &generator) }
    return (MemoryBlockSource(bytes: bytes), offset)
  }

  @Test(arguments: Fixtures.carvable)
  func `finds the exact length of an embedded file`(name: String) throws {
    let scratch = try Scratch()
    let url = try #require(try Fixtures.writeAll(to: scratch.url)[name])
    let content = [UInt8](try Data(contentsOf: url))
    let (source, offset) = embedded(content)

    var reader = ByteReader(source: source)
    let hit = try #require(FormatParser.detect(&reader, at: UInt64(offset)))

    #expect(hit.size == UInt64(content.count))
    #expect(hit.fileExtension == url.pathExtension)
  }

  @Test func `rejects a truncated file`() throws {
    let scratch = try Scratch()
    let url = try #require(try Fixtures.writeAll(to: scratch.url)["grafik.png"])
    let content = [UInt8](try Data(contentsOf: url))
    let source = MemoryBlockSource(bytes: Array(content.prefix(content.count / 2)))

    var reader = ByteReader(source: source)
    #expect(FormatParser.detect(&reader, at: 0) == nil)
  }

  @Test func `finds nothing in random data`() throws {
    var generator = SystemRandomNumberGenerator()
    let bytes = (0..<4 << 20).map { _ in UInt8.random(in: 0...255, using: &generator) }
    let files = try RecoveryScanner(source: MemoryBlockSource(bytes: bytes)).scan(mode: .deep)
    #expect(files.isEmpty)
  }

  @Test func `deep scan reports progress up to the full size`() throws {
    let source = MemoryBlockSource(bytes: [UInt8](repeating: 0, count: 9 << 20))
    let fractions = Locked<[Double]>([])
    _ = try RecoveryScanner(source: source).scan(mode: .deep) { progress in
      fractions.withLock { $0.append(progress.fraction) }
    }
    let seen = fractions.withLock { $0 }
    #expect(seen.last == 1)
    #expect(seen == seen.sorted())
  }
}

/// End to end on real file systems: write files to a disk image, delete them, find and restore
/// them from the raw image, and compare checksums with the originals.
extension DiskImageSuites {
  @Suite struct RecoveryEndToEndTests {
    struct Prepared {
      let scratch: Scratch
      let image: TestImage
      let hashes: [String: String]
    }

    private func prepare(fileSystem: String) throws -> Prepared {
      let scratch = try Scratch()
      let originals = scratch.file("originale")
      try FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
      let files = try Fixtures.writeAll(to: originals)
      let hashes = try files.mapValues { try FileHash.sha256(of: $0) }

      let image = try TestImage.create(fileSystem: fileSystem, in: scratch.url)
      try image.withMounted { volume, _ in
        let folder = volume.appendingPathComponent("Ferien 2024")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var copies: [URL] = []
        for (name, url) in files {
          // Two files live in a subfolder to exercise directory traversal.
          let target = (name == "foto.jpg" || name == "vertrag.pdf" ? folder : volume)
            .appendingPathComponent(name)
          try FileManager.default.copyItem(at: url, to: target)
          copies.append(target)
        }
        sync()
        for copy in copies { try FileManager.default.removeItem(at: copy) }
      }
      return Prepared(scratch: scratch, image: image, hashes: hashes)
    }

    @Test(arguments: ["MS-DOS FAT32", "ExFAT"])
    func `quick scan restores deleted files under their original names`(fileSystem: String) throws {
      let prepared = try prepare(fileSystem: fileSystem)
      let source = try FileBlockSource(url: prepared.image.url)

      let found = try RecoveryScanner(source: source).scan(mode: .quick)
      // FAT overwrites the first character of a short (8.3) name on delete. exFAT keeps it.
      func nameOnDisk(_ name: String) -> String {
        let parts = name.split(separator: ".")
        let short = fileSystem == "MS-DOS FAT32" && parts[0].count <= 8 && parts[1].count <= 3
        return short ? "_" + name.dropFirst() : name
      }
      let expected = Dictionary(uniqueKeysWithValues: prepared.hashes.map { (nameOnDisk($0), $1) })

      let names = Set(found.map(\.name))
      #expect(names.isSuperset(of: expected.keys), "missing: \(Set(expected.keys).subtracting(names))")
      #expect(found.first { $0.name == nameOnDisk("foto.jpg") }?.folder == "Ferien 2024/")
      #expect(found.allSatisfy { $0.origin == .directoryEntry })
      #expect(found.first { $0.name == nameOnDisk("grafik.png") }?.chance == .high)
      #expect(found.first { $0.name == "bericht.docx" } != nil)

      let wanted = found.filter { expected[$0.name] != nil }
      let output = prepared.scratch.file("gerettet")
      let items = try RecoveryWriter(source: source).recover(wanted, to: output, sourceDrive: nil)

      #expect(items.count == expected.count)
      for item in items {
        #expect(try FileHash.sha256(of: item.url) == expected[item.file.name], "\(item.file.name)")
        #expect(item.sha256 == expected[item.file.name])
      }

      // The file system's own timestamps survive deletion and come back with the file.
      let picture = try #require(items.first { $0.file.name == nameOnDisk("grafik.png") })
      let modified = try #require(picture.file.metadata.modified)
      #expect(abs(modified.timeIntervalSinceNow) < 600, "modified \(modified)")
      #expect(picture.file.metadata.created != nil)
      #expect(picture.file.metadata.dimensions == "320 × 240")
      let month = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: modified)
      let folder = String(format: "Bilder/%04d/%04d-%02d", month.year!, month.year!, month.month!)
      #expect(picture.url.deletingLastPathComponent().path == output.appendingPathComponent(folder).path)
      let restoredDate = try #require(
        try FileManager.default.attributesOfItem(atPath: picture.url.path)[.modificationDate] as? Date)
      #expect(abs(restoredDate.timeIntervalSince(modified)) < 1)
    }

    @Test(arguments: ["MS-DOS FAT32", "ExFAT"])
    func `deep scan restores files by signature alone`(fileSystem: String) throws {
      let prepared = try prepare(fileSystem: fileSystem)
      let source = try FileBlockSource(url: prepared.image.url)

      // Only signature hits, so this proves carving without help from directory entries.
      let carved = try RecoveryScanner(source: source).scan(mode: .deep).filter { $0.origin == .signature }
      let named = try RecoveryScanner(source: source).scan(mode: .deep).filter {
        $0.origin == .directoryEntry
      }
      #expect(!named.isEmpty)

      // Named and carved hits at the same offset are reported once, under the real name.
      #expect(Set(carved.map(\.offset)).isDisjoint(with: named.map(\.offset)))

      // Run the carver with no directory knowledge by wiping the boot sector in a copy.
      var bytes = [UInt8](try Data(contentsOf: prepared.image.url))
      for index in 0..<512 { bytes[index] = 0 }
      let blind = MemoryBlockSource(bytes: bytes)
      let hits = try RecoveryScanner(source: blind).scan(mode: .deep)
      #expect(hits.allSatisfy { $0.origin == .signature })

      let output = prepared.scratch.file("gerettet")
      let items = try RecoveryWriter(source: blind).recover(hits, to: output, sourceDrive: nil)
      let restored = Set(try items.map { try FileHash.sha256(of: $0.url) })
      for name in Fixtures.carvable {
        let expected = try #require(prepared.hashes[name])
        #expect(restored.contains(expected), "\(name) not restored intact on \(fileSystem)")
      }
    }

    @Test func `refuses to restore onto the drive being scanned`() throws {
      let prepared = try prepare(fileSystem: "ExFAT")
      let source = try FileBlockSource(url: prepared.image.url)
      let found = try RecoveryScanner(source: source).scan(mode: .quick)

      try prepared.image.withMounted { volume, attachment in
        #expect(throws: RecoveryError.destinationOnSource) {
          try RecoveryWriter(source: source).recover(
            found, to: volume.appendingPathComponent("gerettet"), sourceDrive: attachment.identifier)
        }
        #expect(!FileManager.default.fileExists(atPath: volume.appendingPathComponent("gerettet").path))
      }
    }

    @Test func `scan stops when the task is cancelled`() async throws {
      let source = MemoryBlockSource(bytes: [UInt8](repeating: 0, count: 64 << 20))
      let task = Task.detached { try RecoveryScanner(source: source).scan(mode: .deep) }
      task.cancel()
      await #expect(throws: CancellationError.self) { try await task.value }
    }
  }

}

/// A mutex-protected box for collecting values from a `@Sendable` callback.
final class Locked<Value>: @unchecked Sendable {
  private var value: Value
  private let lock = NSLock()

  init(_ value: Value) { self.value = value }

  func withLock<T>(_ body: (inout Value) -> T) -> T {
    lock.lock()
    defer { lock.unlock() }
    return body(&value)
  }
}
