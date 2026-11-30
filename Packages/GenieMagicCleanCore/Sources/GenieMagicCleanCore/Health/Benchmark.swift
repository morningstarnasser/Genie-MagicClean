import Foundation

public struct BenchmarkResult: Sendable, Hashable {
  /// Megabytes per second, sequential.
  public let writeSpeed: Double
  public let readSpeed: Double
  public let bytesTested: UInt64
}

public enum BenchmarkError: Error, Sendable {
  case cannotCreateTestFile(errno: Int32)
  case ioFailed(errno: Int32)
  case notEnoughSpace
}

/// Measures real sequential write and read speed with a temporary file on the volume.
///
/// The system cache is bypassed so the numbers describe the drive, not memory. The test file
/// is removed afterwards, also when the run fails or is cancelled.
public enum Benchmark {
  private static let blockSize = 4 << 20

  public static func run(
    in directory: URL, bytes: UInt64 = 512 << 20,
    progress: @Sendable (Double) -> Void = { _ in }
  ) throws -> BenchmarkResult {
    let attributes = try FileManager.default.attributesOfFileSystem(forPath: directory.path)
    let free = (attributes[.systemFreeSize] as? NSNumber)?.uint64Value ?? 0
    guard free > bytes + (64 << 20) else { throw BenchmarkError.notEnoughSpace }

    let url = directory.appendingPathComponent(".genie-magicclean-benchmark-\(UUID().uuidString).tmp")
    let descriptor = open(url.path, O_RDWR | O_CREAT | O_EXCL, 0o600)
    guard descriptor >= 0 else { throw BenchmarkError.cannotCreateTestFile(errno: errno) }
    defer {
      close(descriptor)
      unlink(url.path)
    }
    _ = fcntl(descriptor, F_NOCACHE, 1)

    let blocks = max(1, Int(bytes) / blockSize)
    let total = UInt64(blocks * blockSize)
    // Incompressible data, so drives that compress do not look faster than they are.
    var generator = SystemRandomNumberGenerator()
    let buffer = UnsafeMutableRawPointer.allocate(byteCount: blockSize, alignment: 16384)
    defer { buffer.deallocate() }
    let words = buffer.bindMemory(to: UInt64.self, capacity: blockSize / 8)
    for index in 0..<blockSize / 8 { words[index] = generator.next() }

    let clock = ContinuousClock()
    let writeStart = clock.now
    for block in 0..<blocks {
      try Task.checkCancellation()
      guard pwrite(descriptor, buffer, blockSize, off_t(block * blockSize)) == blockSize else {
        throw BenchmarkError.ioFailed(errno: errno)
      }
      progress(Double(block + 1) / Double(blocks) / 2)
    }
    guard fcntl(descriptor, F_FULLFSYNC) == 0 || fsync(descriptor) == 0 else {
      throw BenchmarkError.ioFailed(errno: errno)
    }
    let writeTime = clock.now - writeStart

    let readStart = clock.now
    for block in 0..<blocks {
      try Task.checkCancellation()
      guard pread(descriptor, buffer, blockSize, off_t(block * blockSize)) == blockSize else {
        throw BenchmarkError.ioFailed(errno: errno)
      }
      progress(0.5 + Double(block + 1) / Double(blocks) / 2)
    }
    let readTime = clock.now - readStart

    func speed(_ duration: Duration) -> Double {
      let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
      return seconds > 0 ? Double(total) / 1_048_576 / seconds : 0
    }
    return BenchmarkResult(writeSpeed: speed(writeTime), readSpeed: speed(readTime), bytesTested: total)
  }
}
