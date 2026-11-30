import CryptoKit
import Foundation

/// Something that takes up space and could be removed.
public struct CleanupItem: Sendable, Hashable, Identifiable {
  public enum Category: String, Sendable, CaseIterable, Hashable {
    case largeFile, cache, log, developerData, duplicate
  }

  public let url: URL
  public let size: UInt64
  public let category: Category

  public var id: URL { url }
}

/// Files with identical content. Keeping any one of them loses nothing.
public struct DuplicateGroup: Sendable, Hashable, Identifiable {
  public let sha256: String
  public let size: UInt64
  public let files: [URL]

  public init(sha256: String, size: UInt64, files: [URL]) {
    self.sha256 = sha256
    self.size = size
    self.files = files
  }

  public var id: String { sha256 }
  /// Space freed by keeping a single copy.
  public var reclaimable: UInt64 { size * UInt64(max(0, files.count - 1)) }
}

public enum CleanupScanner {
  /// The largest regular files below `root`, biggest first.
  public static func largeFiles(
    in root: URL, minimumSize: UInt64 = 100 << 20, limit: Int = 200
  ) throws -> [CleanupItem] {
    var items: [CleanupItem] = []
    for (url, size) in regularFiles(in: root) where size >= minimumSize {
      try Task.checkCancellation()
      items.append(CleanupItem(url: url, size: size, category: .largeFile))
    }
    return Array(items.sorted { $0.size > $1.size }.prefix(limit))
  }

  /// Caches, logs and build products under a home folder, one item per top-level entry.
  public static func caches(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws
    -> [CleanupItem]
  {
    let locations: [(String, CleanupItem.Category)] = [
      ("Library/Caches", .cache),
      ("Library/Logs", .log),
      ("Library/Developer/Xcode/DerivedData", .developerData),
    ]
    var items: [CleanupItem] = []
    for (path, category) in locations {
      let folder = home.appendingPathComponent(path)
      let entries =
        (try? FileManager.default.contentsOfDirectory(
          at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
      for entry in entries {
        try Task.checkCancellation()
        let size = totalSize(of: entry)
        if size > 0 { items.append(CleanupItem(url: entry, size: size, category: category)) }
      }
    }
    return items.sorted { $0.size > $1.size }
  }

  /// Groups of files below `root` whose content is byte-identical.
  ///
  /// Compares sizes first, then the first 64 KB, and hashes whole files only when both match.
  public static func duplicates(in root: URL, minimumSize: UInt64 = 1 << 20) throws
    -> [DuplicateGroup]
  {
    var bySize: [UInt64: [URL]] = [:]
    for (url, size) in regularFiles(in: root) where size >= minimumSize {
      bySize[size, default: []].append(url)
    }

    var groups: [DuplicateGroup] = []
    for (size, sameSize) in bySize where sameSize.count > 1 {
      var byHead: [String: [URL]] = [:]
      for url in sameSize {
        try Task.checkCancellation()
        if let head = headHash(of: url) { byHead[head, default: []].append(url) }
      }
      for sameHead in byHead.values where sameHead.count > 1 {
        var byContent: [String: [URL]] = [:]
        for url in sameHead {
          try Task.checkCancellation()
          if let hash = try? FileHash.sha256(of: url) { byContent[hash, default: []].append(url) }
        }
        for (hash, files) in byContent where files.count > 1 {
          groups.append(
            DuplicateGroup(sha256: hash, size: size, files: files.sorted { $0.path < $1.path }))
        }
      }
    }
    return groups.sorted { $0.reclaimable > $1.reclaimable }
  }

  /// Moves an item to the Trash, where it can still be put back. Returns its new location.
  @discardableResult
  public static func moveToTrash(_ url: URL) throws -> URL? {
    var result: NSURL?
    try FileManager.default.trashItem(at: url, resultingItemURL: &result)
    return result as URL?
  }

  private static func regularFiles(in root: URL) -> [(URL, UInt64)] {
    let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
    guard
      let enumerator = FileManager.default.enumerator(
        at: root, includingPropertiesForKeys: keys, options: [.skipsPackageDescendants],
        errorHandler: { _, _ in true })
    else { return [] }
    var files: [(URL, UInt64)] = []
    while let url = enumerator.nextObject() as? URL {
      guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
        let size = values.fileSize
      else { continue }
      files.append((url, UInt64(size)))
    }
    return files
  }

  private static func totalSize(of url: URL) -> UInt64 {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
    if !isDirectory.boolValue {
      return UInt64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
    return regularFiles(in: url).reduce(0) { $0 + $1.1 }
  }

  private static func headHash(of url: URL) -> String? {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: 64 << 10) else { return nil }
    return SHA256.hash(data: data).hexString
  }
}
