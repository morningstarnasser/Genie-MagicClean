import Foundation

/// A mounted or unmounted file system on a drive.
public struct Volume: Sendable, Hashable, Identifiable {
  /// BSD identifier, for example `disk4s1`.
  public let id: String
  public let name: String
  public let fileSystem: String
  public let mountPoint: String?
  public let size: UInt64
  public let freeSpace: UInt64?
  /// Whether files can be created on the mounted volume. Checked when the drive list is
  /// read, so the interface never has to ask a possibly unresponsive device.
  public let isWritable: Bool

  public init(
    id: String, name: String, fileSystem: String, mountPoint: String?, size: UInt64,
    freeSpace: UInt64?, isWritable: Bool = false
  ) {
    self.id = id
    self.name = name
    self.fileSystem = fileSystem
    self.mountPoint = mountPoint
    self.size = size
    self.freeSpace = freeSpace
    self.isWritable = isWritable
  }

  public var usedSpace: UInt64? {
    freeSpace.map { size > $0 ? size - $0 : 0 }
  }
}

/// A whole disk: a physical device or an attached disk image.
public struct Drive: Sendable, Hashable, Identifiable {
  /// BSD identifier of the whole disk, for example `disk4`.
  public let id: String
  public let mediaName: String
  public let size: UInt64
  public let isInternal: Bool
  public let isDiskImage: Bool
  public let isSolidState: Bool
  public let isWritable: Bool
  /// Media that can be taken out: SD cards, USB sticks. A card in a Mac's built-in reader
  /// is reported as internal and removable at the same time.
  public let isRemovable: Bool
  public let busProtocol: String
  public let smartStatus: String
  public let blockSize: Int
  public let volumes: [Volume]

  public init(
    id: String, mediaName: String, size: UInt64, isInternal: Bool, isDiskImage: Bool,
    isSolidState: Bool, isWritable: Bool, busProtocol: String, smartStatus: String,
    blockSize: Int, volumes: [Volume], isRemovable: Bool = false
  ) {
    self.id = id
    self.mediaName = mediaName
    self.size = size
    self.isInternal = isInternal
    self.isDiskImage = isDiskImage
    self.isSolidState = isSolidState
    self.isWritable = isWritable
    self.busProtocol = busProtocol
    self.smartStatus = smartStatus
    self.blockSize = blockSize
    self.volumes = volumes
    self.isRemovable = isRemovable
  }

  /// Built into the Mac and not removable: the drives that must never be modified.
  public var isFixedInternal: Bool { isInternal && !isRemovable && !isDiskImage }

  /// The name a person recognises the drive by: its first user-visible volume, else the media name.
  public var displayName: String {
    let userVolume = volumes.first { $0.mountPoint?.hasPrefix("/Volumes/") == true && !$0.name.isEmpty }
    if let userVolume { return userVolume.name }
    if let named = volumes.first(where: { $0.mountPoint == "/" }) { return named.name }
    return mediaName.isEmpty ? id : mediaName
  }

  /// A disk image the system mounted for its own use, such as a simulator runtime.
  /// These live outside `/Volumes` and are not the person's to scan or modify.
  public var isSystemManagedImage: Bool {
    isDiskImage
      && volumes.contains { $0.mountPoint.map { !$0.hasPrefix("/Volumes/") } ?? false }
  }

  /// Raw character device used for block-level reads.
  public var rawDevicePath: String { "/dev/r\(id)" }

  public var freeSpace: UInt64? {
    let known = volumes.compactMap(\.freeSpace)
    return known.isEmpty ? nil : known.reduce(0, +)
  }
}
