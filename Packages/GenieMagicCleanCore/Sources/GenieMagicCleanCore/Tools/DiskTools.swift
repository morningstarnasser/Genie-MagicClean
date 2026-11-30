import Foundation

public enum FormatFileSystem: String, Sendable, CaseIterable, Hashable {
  case exFAT, fat32, apfs, hfsPlus

  var diskutilName: String {
    switch self {
    case .exFAT: "ExFAT"
    case .fat32: "MS-DOS FAT32"
    case .apfs: "APFS"
    case .hfsPlus: "JHFS+"
    }
  }

  /// Windows-readable file systems get an MBR so cameras and PCs accept the drive.
  var partitionScheme: String {
    switch self {
    case .exFAT, .fat32: "MBR"
    case .apfs, .hfsPlus: "GPT"
    }
  }
}

public enum EraseLevel: Int, Sendable, CaseIterable, Hashable {
  /// One pass of zeros.
  case zeros = 0
  /// One pass of random data.
  case random = 1
  /// Three passes (US DoE algorithm).
  case threePass = 4
  /// Seven passes (US DoD 5220-22 M).
  case sevenPass = 2
}

public enum DiskToolError: Error, Equatable, Sendable {
  case invalidVolumeName
}

/// Operations that destroy data. Each one needs a `SafetyPolicy.Clearance` and re-checks it
/// against the live system immediately before acting.
public enum DiskTools {
  /// Formatting and overwriting a large drive legitimately takes hours.
  private static let longOperation: TimeInterval = 48 * 60 * 60

  /// Erases the whole drive and creates one volume on it.
  public static func format(
    _ clearance: SafetyPolicy.Clearance, as fileSystem: FormatFileSystem, name: String
  ) throws {
    let volumeName = try validated(name, for: fileSystem)
    let drive = try SafetyPolicy.revalidate(clearance, against: DriveInventory.current())
    try Shell.run(
      Shell.diskutil,
      ["eraseDisk", fileSystem.diskutilName, volumeName, fileSystem.partitionScheme, drive.id],
      timeout: Self.longOperation)
  }

  /// Overwrites every sector of the drive. Leaves it without a file system.
  public static func secureErase(_ clearance: SafetyPolicy.Clearance, level: EraseLevel) throws {
    let drive = try SafetyPolicy.revalidate(clearance, against: DriveInventory.current())
    try Shell.run(
      Shell.diskutil, ["secureErase", String(level.rawValue), drive.id], timeout: Self.longOperation)
  }

  static func validated(_ name: String, for fileSystem: FormatFileSystem) throws -> String {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.hasPrefix("-"),
      !trimmed.contains(where: { "/:\\\"*?<>|\n".contains($0) })
    else { throw DiskToolError.invalidVolumeName }
    switch fileSystem {
    case .fat32:
      let upper = trimmed.uppercased()
      guard upper.utf8.count <= 11,
        upper.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == " ") })
      else { throw DiskToolError.invalidVolumeName }
      return upper
    case .exFAT:
      guard trimmed.utf16.count <= 11 else { throw DiskToolError.invalidVolumeName }
      return trimmed
    case .apfs, .hfsPlus:
      guard trimmed.utf16.count <= 63 else { throw DiskToolError.invalidVolumeName }
      return trimmed
    }
  }
}
