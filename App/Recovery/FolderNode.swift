import Foundation

/// Which original folder the result list is narrowed to.
nonisolated enum FolderFilter: Hashable {
  case all
  /// Files whose original folder is unknown or that sat in the root.
  case none
  /// A folder path as stored in the file system, ending in a slash, with everything below it.
  case path(String)
}

/// One original folder of the scanned volume, with the files found in and below it.
nonisolated struct FolderNode: Identifiable, Hashable {
  /// Full path ending in a slash, such as `DCIM/100CANON/`.
  let path: String
  let name: String
  let count: Int
  /// `nil` for a folder without subfolders, so the outline shows no disclosure arrow.
  let children: [FolderNode]?

  var id: String { path }

  /// Builds the folder tree from the folder path of every found file.
  static func tree(from folders: [String]) -> [FolderNode] {
    // Count each file once for its own folder and once for every folder above it.
    var counts: [String: Int] = [:]
    for folder in folders where !folder.isEmpty {
      var path = ""
      for part in folder.split(separator: "/") {
        path += part + "/"
        counts[path, default: 0] += 1
      }
    }
    return nodes(below: "", in: counts)
  }

  private static func nodes(below parent: String, in counts: [String: Int]) -> [FolderNode] {
    let depth = parent.split(separator: "/").count + 1
    return counts.keys
      .filter { $0.hasPrefix(parent) && $0.split(separator: "/").count == depth }
      .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
      .map { path in
        let children = nodes(below: path, in: counts)
        return FolderNode(
          path: path, name: String(path.split(separator: "/").last ?? ""), count: counts[path] ?? 0,
          children: children.isEmpty ? nil : children)
      }
  }
}
