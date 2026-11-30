import Foundation

public enum FileKind: String, Sendable, CaseIterable, Hashable {
  case image, video, audio, document, archive, other

  public init(fileExtension: String) {
    switch fileExtension.lowercased() {
    case "jpg", "jpeg", "png", "gif", "bmp", "heic", "avif", "webp", "tif", "tiff",
      // Camera raw formats.
      "cr2", "cr3", "nef", "arw", "dng", "raf", "orf", "rw2", "srw", "pef":
      self = .image
    case "mp4", "mov", "m4v", "avi", "3gp", "mkv": self = .video
    case "mp3", "wav", "m4a", "aac", "flac": self = .audio
    case "pdf", "docx", "xlsx", "pptx", "doc", "xls", "ppt", "txt", "rtf", "odt", "epub", "pages",
      "numbers", "key", "csv", "md":
      self = .document
    case "zip", "rar", "7z", "gz", "tar": self = .archive
    default: self = .other
    }
  }

  /// Every category, the default for a scan.
  public static let all = Set(allCases)

  /// Folder name used when restored files are sorted by category.
  public var folderName: String {
    switch self {
    case .image: "Bilder"
    case .video: "Videos"
    case .audio: "Audio"
    case .document: "Dokumente"
    case .archive: "Archive"
    case .other: "Andere"
    }
  }
}

/// How likely it is that a found file can be restored intact.
public enum RecoveryChance: Int, Sendable, Comparable, Hashable {
  case low, medium, high

  public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// A file located on a block source, not yet copied anywhere.
public struct FoundFile: Sendable, Hashable, Identifiable {
  public enum Origin: Sendable, Hashable {
    /// Found through a deleted directory entry; the original name is known.
    case directoryEntry
    /// Found by its content signature; the name is generated.
    case signature
  }

  public let id: Int
  public let name: String
  /// Folder the file lived in, when a directory entry told us. Empty otherwise.
  public let folder: String
  public let offset: UInt64
  public let size: UInt64
  public let origin: Origin
  public let chance: RecoveryChance
  public let metadata: FileMetadata

  public init(
    id: Int, name: String, folder: String, offset: UInt64, size: UInt64, origin: Origin,
    chance: RecoveryChance, metadata: FileMetadata = FileMetadata()
  ) {
    self.id = id
    self.name = name
    self.folder = folder
    self.offset = offset
    self.size = size
    self.origin = origin
    self.chance = chance
    self.metadata = metadata
  }

  public var fileExtension: String {
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
    return String(name[name.index(after: dot)...]).lowercased()
  }

  public var kind: FileKind { FileKind(fileExtension: fileExtension) }
}

public enum ScanMode: Sendable, Hashable {
  /// Reads deleted directory entries. Fast, keeps names, FAT and exFAT only.
  case quick
  /// Quick scan plus a signature search over every sector.
  case deep
}

/// Which part of the source a deep scan reads.
public enum ScanScope: Sendable, Hashable {
  /// Only clusters the file system marks as free. Deleted files live there, so this finds
  /// them while reading a fraction of the drive. Falls back to the whole drive when no
  /// FAT or exFAT file system is recognised.
  case freeSpace
  /// Every sector. Needed after a format or when the file system is damaged.
  case wholeDrive
}

public struct ScanProgress: Sendable {
  public enum Phase: Sendable {
    /// Reading the directory tree and checking deleted entries. No byte progress yet.
    case directories
    /// Searching sectors for file signatures.
    case signatures
  }

  public let phase: Phase
  public let bytesScanned: UInt64
  public let totalBytes: UInt64
  /// Files found since the previous progress report.
  public let newFiles: [FoundFile]
  public let filesFound: Int
  /// Directories read so far, while the file system is being walked.
  public let directoriesRead: Int

  public init(
    phase: Phase, bytesScanned: UInt64, totalBytes: UInt64, newFiles: [FoundFile], filesFound: Int,
    directoriesRead: Int = 0
  ) {
    self.phase = phase
    self.bytesScanned = bytesScanned
    self.totalBytes = totalBytes
    self.newFiles = newFiles
    self.filesFound = filesFound
    self.directoriesRead = directoriesRead
  }

  public var fraction: Double {
    guard phase == .signatures else { return 0 }
    return totalBytes == 0 ? 1 : min(1, Double(bytesScanned) / Double(totalBytes))
  }
}
