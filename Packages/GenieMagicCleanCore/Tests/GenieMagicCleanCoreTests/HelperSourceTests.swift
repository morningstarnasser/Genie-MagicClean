import Foundation
import Testing

@testable import GenieMagicCleanCore

/// Reads through a helper process, so a read that never returns cannot take the caller down.
@Suite struct HelperBlockSourceTests {
  /// The `genie-scan` tool doubles as block reader. It is built next to the test bundle.
  private static let helper: URL = {
    var folder = URL(fileURLWithPath: #filePath)
    while folder.path != "/",
      !FileManager.default.fileExists(atPath: folder.appendingPathComponent("Package.swift").path)
    {
      folder.deleteLastPathComponent()
    }
    let candidates = ["debug", "release", "out/Products/Debug", "arm64-apple-macosx/debug"].map {
      folder.appendingPathComponent(".build/\($0)/genie-scan")
    }
    return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) } ?? candidates[0]
  }()

  private func source(over file: URL, size: Int, stallFrom: UInt64? = nil) throws -> HelperBlockSource {
    if let stallFrom {
      setenv("GENIE_READER_STALL_FROM", String(stallFrom), 1)
    } else {
      unsetenv("GENIE_READER_STALL_FROM")
    }
    defer { unsetenv("GENIE_READER_STALL_FROM") }
    let descriptor = open(file.path, O_RDONLY)
    try #require(descriptor >= 0)
    return try HelperBlockSource(
      descriptor: descriptor, size: UInt64(size), blockSize: 512, identifier: "test",
      executable: Self.helper)
  }

  private func patterned(_ count: Int) -> [UInt8] {
    (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 251) }
  }

  @Test func `returns the same bytes as a direct read`() throws {
    let scratch = try Scratch()
    let bytes = patterned(3 << 20)
    let file = scratch.file("quelle.bin")
    try Data(bytes).write(to: file)
    let source = try source(over: file, size: bytes.count)

    #expect(try source.read(offset: 0, length: 4096) == Array(bytes[0..<4096]))
    // Not aligned to the block size, and larger than one socket buffer.
    #expect(try source.read(offset: 700, length: 1_500_000) == Array(bytes[700..<1_500_700]))
    #expect(try source.read(offset: UInt64(bytes.count) - 100, length: 4096) == Array(bytes.suffix(100)))
    #expect(try source.read(offset: UInt64(bytes.count), length: 10).isEmpty)
  }

  @Test func `a scan finds the same files through the helper`() throws {
    let scratch = try Scratch()
    let photo = scratch.file("foto.jpg")
    try Fixtures.photoWithEXIF(to: photo)
    let content = [UInt8](try Data(contentsOf: photo))
    let bytes = [UInt8](repeating: 0, count: 8192) + content + [UInt8](repeating: 0, count: 8192)
    let file = scratch.file("bild.img")
    try Data(bytes).write(to: file)

    let found = try RecoveryScanner(source: try source(over: file, size: bytes.count)).scan(mode: .deep)

    #expect(found.count == 1)
    #expect(found.first?.size == UInt64(content.count))
    #expect(found.first?.metadata.camera == "Canon EOS R5")
  }

  @Test func `a read that never returns can be cancelled`() async throws {
    let scratch = try Scratch()
    let file = scratch.file("quelle.bin")
    try Data(patterned(1 << 20)).write(to: file)
    let source = try source(over: file, size: 1 << 20, stallFrom: 4096)
    #expect(try source.read(offset: 0, length: 512).count == 512)

    let started = Date()
    let stalled = Task.detached { try source.read(offset: 8192, length: 512) }
    try await Task.sleep(for: .milliseconds(600))
    stalled.cancel()
    await #expect(throws: CancellationError.self) { try await stalled.value }

    // Back promptly, and this process is not stuck in the read.
    #expect(Date().timeIntervalSince(started) < 4)
    // The exchange was cut off, so the source refuses further use instead of mixing answers.
    #expect(throws: BlockSourceError.self) { try source.read(offset: 0, length: 512) }
  }

  @Test func `reports the drive as failed when the helper is gone`() throws {
    let scratch = try Scratch()
    let file = scratch.file("quelle.bin")
    // A size no other test uses, so that only this test's helper is killed below.
    let size = (1 << 20) + 7 * 512
    try Data(patterned(size)).write(to: file)
    let source = try source(over: file, size: size)
    #expect(try source.read(offset: 0, length: 512).count == 512)

    // The helper exits when its device disappears; killing it stands in for a pulled drive.
    _ = try? run("/usr/bin/pkill", "-9", "-f", "genie-scan --block-reader \(size) ")
    usleep(300_000)

    #expect(throws: BlockSourceError.self) { try source.read(offset: 4096, length: 512) }
  }
}

@Suite struct FailingDriveTests {
  @Test func `a drive that fails mid-scan is reported, with the files found so far`() throws {
    let scratch = try Scratch()
    // A real FAT32 image with deleted files; reads fail from the data area onwards, the
    // way a drive behaves that is pulled after its directory was read.
    let image = try TestImage.create(fileSystem: "MS-DOS FAT32", megabytes: 48, in: scratch.url)
    try image.withMounted { volume, _ in
      var files: [URL] = []
      for number in 0..<30 {
        let file = volume.appendingPathComponent("Bild \(number).txt")
        try Data(String(repeating: "x", count: 5000).utf8).write(to: file)
        files.append(file)
      }
      sync()
      for file in files { try FileManager.default.removeItem(at: file) }
    }
    let bytes = [UInt8](try Data(contentsOf: image.url))
    let healthy = try RecoveryScanner(source: MemoryBlockSource(bytes: bytes)).scan(mode: .quick)
    let firstData = try #require(healthy.map(\.offset).min())
    let failing = FailingBlockSource(bytes: bytes, bad: firstData..<UInt64(bytes.count))
    let handedOver = Locked<[FoundFile]>([])

    #expect(throws: BlockSourceError.self) {
      try RecoveryScanner(source: failing).scan(mode: .quick) { update in
        handedOver.withLock { $0 += update.newFiles }
      }
    }

    // Whatever the directory still gave up is handed over before the error. Part of the
    // directory lies in the unreadable area too, so it is fewer than on a healthy drive.
    let files = handedOver.withLock { $0 }
    #expect(!files.isEmpty)
    #expect(Set(files.map(\.name)).isSubset(of: Set(healthy.map(\.name))))
    // And none of them is rated "low" just because the drive could no longer be read.
    #expect(files.allSatisfy { $0.chance == .medium })
  }

  @Test func `camera raw files count as pictures`() {
    for name in ["IMG_0001.CR3", "foto.cr2", "DSC1.NEF", "a.arw", "b.dng"] {
      let file = FoundFile(
        id: 0, name: name, folder: "", offset: 0, size: 1, origin: .directoryEntry, chance: .high)
      #expect(file.kind == .image, "\(name)")
    }
  }
}
