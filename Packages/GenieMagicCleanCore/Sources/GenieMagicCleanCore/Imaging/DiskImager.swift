import CryptoKit
import Foundation

public struct ImagingResult: Sendable, Hashable {
  public let bytesCopied: UInt64
  /// Bytes that could not be read and were written as zeros instead.
  public let unreadableBytes: UInt64
  public let sha256: String
}

/// Makes a byte-for-byte copy of a block source into an image file.
///
/// Unreadable blocks are replaced with zeros so a failing drive still yields a full-size image
/// that can be scanned instead of the drive itself.
public struct DiskImager: Sendable {
  private let source: any BlockSource
  private static let chunkSize = 1 << 20
  private static let retryBlock = 4096

  public init(source: any BlockSource) {
    self.source = source
  }

  public func writeImage(
    to url: URL, progress: @Sendable (_ copied: UInt64, _ total: UInt64) -> Void = { _, _ in }
  ) throws -> ImagingResult {
    guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
      throw RecoveryError.destinationNotWritable
    }
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }

    var hasher = SHA256()
    var position: UInt64 = 0
    var unreadable: UInt64 = 0
    while position < source.size {
      try Task.checkCancellation()
      let want = Int(min(UInt64(Self.chunkSize), source.size - position))
      var chunk: [UInt8]
      do {
        chunk = try source.read(offset: position, length: want)
        if chunk.count < want { chunk += [UInt8](repeating: 0, count: want - chunk.count) }
      } catch {
        (chunk, unreadable) = salvage(at: position, length: want, unreadable)
      }
      hasher.update(data: chunk)
      try handle.write(contentsOf: chunk)
      position += UInt64(want)
      progress(position, source.size)
    }
    try handle.synchronize()
    return ImagingResult(
      bytesCopied: position, unreadableBytes: unreadable, sha256: hasher.finalize().hexString)
  }

  /// Re-reads a failed chunk in small blocks, keeping what works and zero-filling the rest.
  private func salvage(at position: UInt64, length: Int, _ unreadable: UInt64) -> ([UInt8], UInt64) {
    var chunk: [UInt8] = []
    var lost = unreadable
    chunk.reserveCapacity(length)
    var done = 0
    while done < length {
      let want = min(Self.retryBlock, length - done)
      if let block = try? source.read(offset: position + UInt64(done), length: want),
        block.count == want
      {
        chunk += block
      } else {
        chunk += [UInt8](repeating: 0, count: want)
        lost += UInt64(want)
      }
      done += want
    }
    return (chunk, lost)
  }
}

public enum FileHash {
  /// SHA-256 of a file's content as lowercase hex, read in chunks.
  public static func sha256(of url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while let data = try handle.read(upToCount: 1 << 20), !data.isEmpty {
      hasher.update(data: data)
    }
    return hasher.finalize().hexString
  }
}

extension Sequence where Element == UInt8 {
  var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
