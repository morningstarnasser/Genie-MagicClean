import CryptoKit
import Foundation
import Testing

@testable import GenieMagicCleanCore

extension DiskImageSuites {
  @Suite struct DiskImagerTests {
    @Test func `image is byte-identical to the source`() throws {
      let scratch = try Scratch()
      let image = try TestImage.create(fileSystem: "ExFAT", megabytes: 24, in: scratch.url)
      try image.withMounted { volume, _ in
        try Data(repeating: 0xA5, count: 3 << 20).write(to: volume.appendingPathComponent("daten.bin"))
      }

      let copy = scratch.file("backup.img")
      let result = try DiskImager(source: try FileBlockSource(url: image.url)).writeImage(to: copy)

      #expect(result.unreadableBytes == 0)
      #expect(result.bytesCopied == 24 << 20)
      #expect(result.sha256 == (try FileHash.sha256(of: image.url)))
      #expect(try FileHash.sha256(of: copy) == (try FileHash.sha256(of: image.url)))
    }

    @Test func `unreadable blocks become zeros and are counted`() throws {
      let scratch = try Scratch()
      let bytes = [UInt8](repeating: 0x7E, count: 3 << 20)
      let bad: Range<UInt64> = 1_048_576 + 8192..<1_048_576 + 16384
      let copy = scratch.file("defekt.img")

      let result = try DiskImager(source: FailingBlockSource(bytes: bytes, bad: bad)).writeImage(to: copy)

      #expect(result.unreadableBytes == 8192)
      let written = [UInt8](try Data(contentsOf: copy))
      #expect(written.count == bytes.count)
      #expect(written[Int(bad.lowerBound)..<Int(bad.upperBound)].allSatisfy { $0 == 0 })
      #expect(written[..<Int(bad.lowerBound)].allSatisfy { $0 == 0x7E })
      #expect(written[Int(bad.upperBound)...].allSatisfy { $0 == 0x7E })
    }
  }

}

@Suite struct CleanupTests {
  private func write(_ byte: UInt8, _ count: Int, to url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: byte, count: count).write(to: url)
  }

  @Test func `finds identical files and ignores same-size files with other content`() throws {
    let scratch = try Scratch()
    try write(1, 5000, to: scratch.file("a/foto.jpg"))
    try write(1, 5000, to: scratch.file("b/foto kopie.jpg"))
    try write(1, 5000, to: scratch.file("c/tief/nochmal.jpg"))
    try write(2, 5000, to: scratch.file("a/anders.jpg"))
    try write(1, 4000, to: scratch.file("a/kleiner.jpg"))

    let groups = try CleanupScanner.duplicates(in: scratch.url, minimumSize: 1)

    #expect(groups.count == 1)
    #expect(groups[0].files.count == 3)
    #expect(groups[0].reclaimable == 10000)
    #expect(
      groups[0].files.map(\.lastPathComponent).sorted() == ["foto kopie.jpg", "foto.jpg", "nochmal.jpg"])
  }

  @Test func `lists the largest files first`() throws {
    let scratch = try Scratch()
    try write(0, 300, to: scratch.file("klein.bin"))
    try write(0, 9000, to: scratch.file("x/gross.bin"))
    try write(0, 5000, to: scratch.file("mittel.bin"))

    let items = try CleanupScanner.largeFiles(in: scratch.url, minimumSize: 1000)

    #expect(items.map(\.url.lastPathComponent) == ["gross.bin", "mittel.bin"])
    #expect(items.map(\.size) == [9000, 5000])
  }

  @Test func `sizes caches, logs and build data per entry`() throws {
    let scratch = try Scratch()
    try write(0, 7000, to: scratch.file("Library/Caches/com.example.app/data/blob"))
    try write(0, 2000, to: scratch.file("Library/Logs/app.log"))
    try write(0, 4000, to: scratch.file("Library/Developer/Xcode/DerivedData/Projekt-abc/Build/o.o"))
    try write(0, 9999, to: scratch.file("Documents/wichtig.txt"))

    let items = try CleanupScanner.caches(home: scratch.url)

    #expect(items.map(\.size) == [7000, 4000, 2000])
    #expect(items.map(\.category) == [.cache, .developerData, .log])
    #expect(!items.contains { $0.url.path.contains("Documents") })
  }

  @Test func `moves a file to the Trash instead of deleting it`() throws {
    // The Trash only accepts items from a volume that has one, so work in the home folder.
    let folder = FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(".genie-magicclean-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("weg.bin")
    try write(9, 1234, to: file)
    let hash = try FileHash.sha256(of: file)

    let trashed = try #require(try CleanupScanner.moveToTrash(file))
    defer { try? FileManager.default.removeItem(at: trashed) }

    #expect(!FileManager.default.fileExists(atPath: file.path))
    #expect(trashed.path.contains("/.Trash/"))
    #expect(try FileHash.sha256(of: trashed) == hash)
  }
}

@Suite struct BenchmarkTests {
  @Test func `measures real speeds and removes its test file`() throws {
    let scratch = try Scratch()
    let fractions = Locked<[Double]>([])

    let result = try Benchmark.run(in: scratch.url, bytes: 32 << 20) { fraction in
      fractions.withLock { $0.append(fraction) }
    }

    #expect(result.bytesTested == 32 << 20)
    #expect(result.writeSpeed > 1)
    #expect(result.readSpeed > 1)
    #expect(fractions.withLock { $0.last } == 1)
    #expect(try FileManager.default.contentsOfDirectory(atPath: scratch.url.path).isEmpty)
  }
}

@Suite struct RawDeviceTests {
  @Test func `opens a readable file without asking for a password`() throws {
    let scratch = try Scratch()
    let file = scratch.file("lesbar.bin")
    try Data(repeating: 3, count: 4096).write(to: file)

    let descriptor = try RawDevice.openReadOnly(path: file.path)
    let source = FileBlockSource(descriptor: descriptor, size: 4096, blockSize: 512, identifier: "test")

    // Unaligned request against a block-aligned source.
    #expect(try source.read(offset: 700, length: 100) == [UInt8](repeating: 3, count: 100))
    #expect(try source.read(offset: 4000, length: 500).count == 96)
  }
}
