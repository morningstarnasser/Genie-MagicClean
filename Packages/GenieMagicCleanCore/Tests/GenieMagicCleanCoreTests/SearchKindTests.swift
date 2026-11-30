import Foundation
import Testing

@testable import GenieMagicCleanCore

/// Counts reads, to show that a narrowed search does less work, not just lists less.
private final class CountingSource: BlockSource, @unchecked Sendable {
  private let base: any BlockSource
  private let reads = Locked(0)

  init(_ base: any BlockSource) { self.base = base }

  var size: UInt64 { base.size }
  var identifier: String { base.identifier }
  var readCount: Int { reads.withLock { $0 } }

  func read(offset: UInt64, length: Int) throws -> [UInt8] {
    reads.withLock { $0 += 1 }
    return try base.read(offset: offset, length: length)
  }
}

extension DiskImageSuites {
  @Suite struct SearchKindTests {
    /// An exFAT image whose fixture files were written and deleted.
    private func deletedImage(in scratch: Scratch) throws -> URL {
      let image = try TestImage.create(fileSystem: "ExFAT", in: scratch.url)
      let fixtures = try Fixtures.writeAll(to: scratch.url)
      try image.withMounted { volume, _ in
        var copies: [URL] = []
        for (name, url) in fixtures {
          let copy = volume.appendingPathComponent(name)
          try FileManager.default.copyItem(at: url, to: copy)
          copies.append(copy)
        }
        sync()
        for copy in copies { try FileManager.default.removeItem(at: copy) }
      }
      return image.url
    }

    @Test func `a quick scan lists only the kinds asked for`() throws {
      let scratch = try Scratch()
      let source = try FileBlockSource(url: try deletedImage(in: scratch))

      let everything = try RecoveryScanner(source: source).scan(mode: .quick)
      let pictures = try RecoveryScanner(source: source).scan(mode: .quick, kinds: [.image])
      let mixed = try RecoveryScanner(source: source).scan(mode: .quick, kinds: [.audio, .document])

      #expect(Set(everything.map(\.kind)).isSuperset(of: [.image, .audio, .document, .archive]))
      #expect(Set(pictures.map(\.name)) == ["foto.jpg", "grafik.png", "animation.gif", "scan.bmp"])
      #expect(Set(mixed.map(\.kind)) == [.audio, .document])
      // Narrowing loses nothing inside the chosen kinds.
      #expect(mixed.count == everything.count { $0.kind == .audio || $0.kind == .document })
      // Identifiers stay unique and dense, the table relies on them.
      #expect(pictures.map(\.id) == Array(0..<pictures.count))
    }

    @Test func `a deep scan does not bring unwanted files back by signature`() throws {
      let scratch = try Scratch()
      let source = try FileBlockSource(url: try deletedImage(in: scratch))

      let found = try RecoveryScanner(source: source).scan(
        mode: .deep, scope: .wholeDrive, kinds: [.document])

      #expect(!found.isEmpty)
      #expect(
        found.allSatisfy { $0.kind == .document }, "\(found.filter { $0.kind != .document }.map(\.name))")
      #expect(found.contains { $0.name == "vertrag.pdf" })
    }

    @Test func `a narrowed search reads less`() throws {
      let scratch = try Scratch()
      let url = try deletedImage(in: scratch)
      let all = CountingSource(try FileBlockSource(url: url))
      let few = CountingSource(try FileBlockSource(url: url))

      _ = try RecoveryScanner(source: all).scan(mode: .quick)
      _ = try RecoveryScanner(source: few).scan(mode: .quick, kinds: [.archive])

      #expect(few.readCount < all.readCount, "\(few.readCount) vs \(all.readCount)")
    }
  }
}

@Suite struct SignatureKindTests {
  @Test func `the signature search steps over unwanted files`() throws {
    let scratch = try Scratch()
    let fixtures = try Fixtures.writeAll(to: scratch.url)
    let photo = [UInt8](try Data(contentsOf: try #require(fixtures["foto.jpg"])))
    let pdf = [UInt8](try Data(contentsOf: try #require(fixtures["vertrag.pdf"])))
    func padded(_ bytes: [UInt8]) -> [UInt8] {
      bytes + [UInt8](repeating: 0, count: (512 - bytes.count % 512) % 512 + 1024)
    }
    let bytes = [UInt8](repeating: 0, count: 2048) + padded(photo) + padded(pdf) + padded(photo)

    let found = try RecoveryScanner(source: MemoryBlockSource(bytes: bytes)).scan(
      mode: .deep, kinds: [.document])

    #expect(found.count == 1)
    #expect(found.first?.size == UInt64(pdf.count))
    #expect(found.first?.kind == .document)
  }
}
