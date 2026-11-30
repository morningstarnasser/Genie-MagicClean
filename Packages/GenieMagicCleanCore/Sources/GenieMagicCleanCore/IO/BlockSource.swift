import Foundation

/// Random-access, read-only bytes: a disk image file or a raw device.
public protocol BlockSource: Sendable {
  var size: UInt64 { get }
  var identifier: String { get }
  /// Reads up to `length` bytes at `offset`. Returns fewer bytes only at the end of the source.
  func read(offset: UInt64, length: Int) throws -> [UInt8]
}

public enum BlockSourceError: Error, Sendable {
  case cannotOpen(String, errno: Int32)
  case readFailed(offset: UInt64, errno: Int32)
}

/// A block source backed by a file descriptor.
///
/// Raw devices only accept reads aligned to their block size, so every read is widened to
/// block boundaries and trimmed afterwards.
public final class FileBlockSource: BlockSource {
  public let size: UInt64
  public let identifier: String
  private let descriptor: Int32
  private let blockSize: Int

  /// Opens a regular file, such as a disk image.
  public init(url: URL) throws {
    let descriptor = open(url.path, O_RDONLY)
    guard descriptor >= 0 else { throw BlockSourceError.cannotOpen(url.path, errno: errno) }
    var info = stat()
    guard fstat(descriptor, &info) == 0 else {
      let code = errno
      close(descriptor)
      throw BlockSourceError.cannotOpen(url.path, errno: code)
    }
    self.descriptor = descriptor
    self.size = UInt64(info.st_size)
    self.blockSize = 1
    self.identifier = url.path
  }

  /// Wraps an already open descriptor, such as a raw device. Takes ownership of it.
  public init(descriptor: Int32, size: UInt64, blockSize: Int, identifier: String) {
    self.descriptor = descriptor
    self.size = size
    self.blockSize = max(1, blockSize)
    self.identifier = identifier
  }

  deinit { close(descriptor) }

  public func read(offset: UInt64, length: Int) throws -> [UInt8] {
    guard offset < size, length > 0 else { return [] }
    let wanted = Int(min(UInt64(length), size - offset))
    let block = UInt64(blockSize)
    let start = offset - offset % block
    let end = min(size, (offset + UInt64(wanted) + block - 1) / block * block)
    let span = Int(end - start)

    var failure: Int32 = 0
    let buffer = [UInt8](unsafeUninitializedCapacity: span) { pointer, count in
      var done = 0
      while done < span {
        let result = pread(descriptor, pointer.baseAddress! + done, span - done, off_t(start) + off_t(done))
        if result < 0 {
          if errno == EINTR { continue }
          failure = errno
          break
        }
        if result == 0 { break }
        done += result
      }
      count = done
    }
    if failure != 0 { throw BlockSourceError.readFailed(offset: offset, errno: failure) }

    let skip = Int(offset - start)
    guard buffer.count > skip else { return [] }
    if skip == 0 && buffer.count == wanted { return buffer }
    return Array(buffer[skip..<min(buffer.count, skip + wanted)])
  }
}

/// Passes reads through and remembers the first one that failed.
///
/// Code that walks directory structures treats an unreadable cluster as empty and moves on,
/// which is right for damaged file systems. But "the drive stopped answering" or "the drive
/// was pulled" must not end up looking like "nothing there". Whoever runs a scan checks this
/// afterwards.
final class RecordingSource: BlockSource, @unchecked Sendable {
  private let base: any BlockSource
  private let lock = NSLock()
  private var firstFailure: Error?

  init(_ base: any BlockSource) { self.base = base }

  var size: UInt64 { base.size }
  var identifier: String { base.identifier }

  var failure: Error? {
    lock.lock()
    defer { lock.unlock() }
    return firstFailure
  }

  func read(offset: UInt64, length: Int) throws -> [UInt8] {
    do {
      return try base.read(offset: offset, length: length)
    } catch {
      lock.lock()
      if firstFailure == nil { firstFailure = error }
      lock.unlock()
      throw error
    }
  }
}

/// A sliding read window over a block source, so format parsers can ask for a few bytes at a
/// time without a system call for each.
struct ByteReader {
  let source: any BlockSource
  private var window: [UInt8] = []
  private var windowStart: UInt64 = 0
  private let windowSize: Int

  /// - Parameter windowSize: How much to fetch per device read. Small windows suit spot
  ///   checks of many scattered files; large ones suit parsing a file from start to end.
  init(source: any BlockSource, windowSize: Int = 1 << 20) {
    self.source = source
    self.windowSize = windowSize
  }

  var size: UInt64 { source.size }

  /// The first error the source reported. A missing answer because of this is not the same
  /// as "nothing there": the drive failed or was removed.
  private(set) var failure: Error?

  /// Uses bytes the caller has already read as the current window, so parsing data that is
  /// in memory anyway costs no second read from a slow device.
  mutating func adopt(_ bytes: [UInt8], at offset: UInt64) {
    window = bytes
    windowStart = offset
  }

  /// Exactly `count` bytes at `offset`, or `nil` when they are not all available.
  mutating func bytes(_ offset: UInt64, _ count: Int) -> [UInt8]? {
    guard count >= 0, offset <= size, UInt64(count) <= size - offset else { return nil }
    guard load(offset, count) else { return nil }
    let lower = Int(offset - windowStart)
    return Array(window[lower..<lower + count])
  }

  mutating func byte(_ offset: UInt64) -> UInt8? {
    guard offset < size, load(offset, 1) else { return nil }
    return window[Int(offset - windowStart)]
  }

  /// The offset of the first occurrence of `pattern` in `[start, start + limit)`.
  mutating func find(_ pattern: [UInt8], from start: UInt64, limit: UInt64) -> UInt64? {
    guard let first = pattern.first, start < size else { return nil }
    let end = min(size, start &+ limit)
    var position = start
    while position + UInt64(pattern.count) <= end {
      let want = Int(min(UInt64(windowSize), end - position))
      guard load(position, want) else { return nil }
      let lower = Int(position - windowStart)
      let upper = lower + want
      let match = window.withUnsafeBufferPointer { buffer -> Int? in
        var index = lower
        let last = upper - pattern.count
        while index <= last {
          if buffer[index] == first {
            var matched = true
            for offset in 1..<pattern.count where buffer[index + offset] != pattern[offset] {
              matched = false
              break
            }
            if matched { return index }
          }
          index += 1
        }
        return nil
      }
      if let match { return windowStart + UInt64(match) }
      if want < pattern.count { return nil }
      position += UInt64(want - (pattern.count - 1))
    }
    return nil
  }

  private mutating func load(_ offset: UInt64, _ count: Int) -> Bool {
    if offset >= windowStart, offset + UInt64(count) <= windowStart + UInt64(window.count) {
      return true
    }
    let length = max(count, windowSize)
    let data: [UInt8]
    do {
      data = try source.read(offset: offset, length: length)
    } catch {
      if failure == nil { failure = error }
      return false
    }
    guard data.count >= count else { return false }
    window = data
    windowStart = offset
    return true
  }
}

extension Array where Element == UInt8 {
  func le16(_ offset: Int) -> Int { Int(self[offset]) | Int(self[offset + 1]) << 8 }

  func le32(_ offset: Int) -> UInt64 {
    UInt64(self[offset]) | UInt64(self[offset + 1]) << 8 | UInt64(self[offset + 2]) << 16
      | UInt64(self[offset + 3]) << 24
  }

  func le64(_ offset: Int) -> UInt64 { le32(offset) | le32(offset + 4) << 32 }

  func be16(_ offset: Int) -> Int { Int(self[offset]) << 8 | Int(self[offset + 1]) }

  func be32(_ offset: Int) -> UInt64 {
    UInt64(self[offset]) << 24 | UInt64(self[offset + 1]) << 16 | UInt64(self[offset + 2]) << 8
      | UInt64(self[offset + 3])
  }

  func be64(_ offset: Int) -> UInt64 { be32(offset) << 32 | be32(offset + 4) }

  func hasPrefix(_ text: String, at offset: Int = 0) -> Bool {
    let pattern = Array(text.utf8)
    guard offset + pattern.count <= count else { return false }
    return self[offset..<offset + pattern.count].elementsEqual(pattern)
  }
}
