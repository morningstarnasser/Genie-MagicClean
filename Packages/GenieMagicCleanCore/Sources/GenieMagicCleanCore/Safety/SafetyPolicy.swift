import Foundation

/// The single gate in front of every operation that destroys data.
///
/// Formatting and erasing take a `Clearance`, and only this type can create one. A drive is
/// cleared only when it is external, removable media or a disk image, carries no volume the system is using,
/// is writable, and the person typed its name.
public enum SafetyPolicy {
  public enum Denial: Error, Equatable, Sendable {
    /// The drive is built into the Mac.
    case internalDrive
    /// A volume on the drive is mounted outside `/Volumes`, so the system depends on it.
    case systemVolume(String)
    case readOnly
    /// The typed name does not match the drive.
    case confirmationMismatch
    /// The drive behind the identifier is no longer the one that was cleared.
    case driveChanged
  }

  /// Proof that a drive passed the policy. Cannot be constructed outside this file.
  public struct Clearance: Sendable {
    public let drive: Drive
    fileprivate init(drive: Drive) { self.drive = drive }
  }

  /// Why the drive may not be modified, or `nil` when it may. Use this to gate the interface.
  public static func denial(for drive: Drive) -> Denial? {
    if drive.isFixedInternal { return .internalDrive }
    for volume in drive.volumes {
      guard let mountPoint = volume.mountPoint else { continue }
      if !mountPoint.hasPrefix("/Volumes/") { return .systemVolume(mountPoint) }
    }
    if !drive.isWritable { return .readOnly }
    return nil
  }

  /// Clears a drive for a destructive operation once the person has typed its name.
  public static func clear(_ drive: Drive, confirmation: String) throws(Denial) -> Clearance {
    if let denial = denial(for: drive) { throw denial }
    let typed = confirmation.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !typed.isEmpty, typed == drive.displayName else { throw .confirmationMismatch }
    return Clearance(drive: drive)
  }

  /// Re-checks a clearance against the live system right before acting.
  ///
  /// BSD identifiers are reused: `disk4` can be a different device a minute later. The drive
  /// must still exist under the same identifier with the same size and media, and must still
  /// pass the policy.
  static func revalidate(_ clearance: Clearance, against drives: [Drive]) throws(Denial) -> Drive {
    guard let live = drives.first(where: { $0.id == clearance.drive.id }),
      live.size == clearance.drive.size,
      live.mediaName == clearance.drive.mediaName,
      live.isDiskImage == clearance.drive.isDiskImage,
      live.isRemovable == clearance.drive.isRemovable
    else { throw .driveChanged }
    if let denial = denial(for: live) { throw denial }
    return live
  }
}
