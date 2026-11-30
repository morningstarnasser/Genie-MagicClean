import Foundation

/// Reads the drives the system knows about through `diskutil`.
public enum DriveInventory {
  /// The current drives, physical disks and attached images, with their volumes.
  public static func current() throws -> [Drive] {
    let list = try Shell.plist(Shell.diskutil, ["list", "-plist"], timeout: 20)
    return drives(list: list) { identifier in
      // While disks are being attached or erased, `diskutil info` can fail for a moment.
      // Dropping the drive from the list because of that would make it vanish from the app.
      for attempt in 0..<4 {
        do {
          let details = try Shell.plist(Shell.diskutil, ["info", "-plist", identifier], timeout: 8)
          if details["DeviceIdentifier"] != nil { return details }
        } catch let error as ShellError where error.status == ShellError.timedOut {
          // The volume's driver is stuck. Asking again would only wait again.
          return nil
        } catch {}
        usleep(useconds_t(120_000 * (attempt + 1)))
      }
      return nil
    }
  }

  /// Builds the drive list from `diskutil list -plist` output.
  ///
  /// `info` supplies `diskutil info -plist` for one identifier; passing it in keeps this pure
  /// and testable without touching the system.
  static func drives(list: [String: Any], info: (String) -> [String: Any]?) -> [Drive] {
    let entries = list["AllDisksAndPartitions"] as? [[String: Any]] ?? []

    // APFS containers are listed as separate synthesized disks. Fold their volumes back
    // into the physical partition that stores them.
    var containerVolumes: [String: [[String: Any]]] = [:]
    for entry in entries {
      guard let stores = entry["APFSPhysicalStores"] as? [[String: Any]] else { continue }
      let volumes = entry["APFSVolumes"] as? [[String: Any]] ?? []
      for store in stores {
        if let identifier = store["DeviceIdentifier"] as? String {
          containerVolumes[identifier, default: []] += volumes
        }
      }
    }

    return entries.compactMap { entry -> Drive? in
      guard entry["APFSPhysicalStores"] == nil,
        let identifier = entry["DeviceIdentifier"] as? String,
        let details = info(identifier)
      else { return nil }

      let partitions = entry["Partitions"] as? [[String: Any]] ?? []
      var volumes: [Volume] = []
      if partitions.isEmpty {
        // A disk without a partition scheme can carry a file system directly.
        if let volume = volume(identifier: identifier, details: details) { volumes.append(volume) }
      }
      for partition in partitions {
        guard let partitionID = partition["DeviceIdentifier"] as? String else { continue }
        if let apfs = containerVolumes[partitionID] {
          volumes += apfs.compactMap { apfsVolume($0, info: info) }
        } else if let partitionDetails = info(partitionID),
          let volume = volume(identifier: partitionID, details: partitionDetails)
        {
          volumes.append(volume)
        }
      }

      let bus = details["BusProtocol"] as? String ?? ""
      let isImage = bus == "Disk Image" || (details["VirtualOrPhysical"] as? String) == "Virtual"
      return Drive(
        id: identifier,
        mediaName: details["MediaName"] as? String ?? "",
        size: unsigned(details["Size"]) ?? unsigned(entry["Size"]) ?? 0,
        isInternal: details["Internal"] as? Bool ?? true,
        isDiskImage: isImage,
        isSolidState: details["SolidState"] as? Bool ?? false,
        isWritable: details["WritableMedia"] as? Bool ?? false,
        busProtocol: bus,
        smartStatus: details["SMARTStatus"] as? String ?? "",
        blockSize: Int(unsigned(details["DeviceBlockSize"]) ?? 512),
        volumes: volumes,
        isRemovable: details["RemovableMedia"] as? Bool ?? false
      )
    }
  }

  private static func volume(identifier: String, details: [String: Any]) -> Volume? {
    let fileSystem = details["FilesystemName"] as? String ?? ""
    let mountPoint = nonEmpty(details["MountPoint"] as? String)
    guard !fileSystem.isEmpty || mountPoint != nil else { return nil }
    return Volume(
      id: identifier,
      name: details["VolumeName"] as? String ?? "",
      fileSystem: fileSystem,
      mountPoint: mountPoint,
      size: unsigned(details["Size"]) ?? 0,
      freeSpace: freeSpace(mountPoint: mountPoint, details: details),
      isWritable: isWritable(mountPoint: mountPoint, details: details)
    )
  }

  private static func apfsVolume(_ entry: [String: Any], info: (String) -> [String: Any]?) -> Volume? {
    guard let identifier = entry["DeviceIdentifier"] as? String else { return nil }
    let mountPoint = nonEmpty(entry["MountPoint"] as? String)
    // Volumes of the startup disk are asked directly. For anything else `diskutil` is asked,
    // see `isSystemPath`.
    let details = mountPoint.map(isSystemPath) == false ? info(identifier) ?? [:] : [:]
    return Volume(
      id: identifier,
      name: entry["VolumeName"] as? String ?? "",
      fileSystem: "APFS",
      mountPoint: mountPoint,
      size: unsigned(entry["Size"]) ?? 0,
      freeSpace: freeSpace(mountPoint: mountPoint, details: details),
      isWritable: isWritable(mountPoint: mountPoint, details: details)
    )
  }

  /// Whether a mount point belongs to the startup disk.
  ///
  /// Only those are touched with file system calls from this process. A call into the volume
  /// of an external drive blocks without limit when its driver hangs, and a process blocked
  /// there cannot be quit, not even with SIGKILL. External volumes are described by
  /// `diskutil`, which runs as a child that can be abandoned.
  private static func isSystemPath(_ mountPoint: String) -> Bool {
    mountPoint == "/" || mountPoint.hasPrefix("/System/")
  }

  private static func freeSpace(mountPoint: String?, details: [String: Any]) -> UInt64? {
    guard let mountPoint else { return nil }
    guard isSystemPath(mountPoint) else {
      return unsigned(details["FreeSpace"]) ?? unsigned(details["APFSContainerFree"])
    }
    guard let attributes = try? FileManager.default.attributesOfFileSystem(forPath: mountPoint),
      let free = attributes[.systemFreeSize] as? NSNumber
    else { return nil }
    return free.uint64Value
  }

  private static func isWritable(mountPoint: String?, details: [String: Any]) -> Bool {
    guard let mountPoint else { return false }
    guard isSystemPath(mountPoint) else { return details["WritableVolume"] as? Bool ?? false }
    // The startup volume itself is sealed; the home folder on it is what a person can write to.
    let path = mountPoint == "/" ? FileManager.default.homeDirectoryForCurrentUser.path : mountPoint
    return FileManager.default.isWritableFile(atPath: path)
  }

  private static func nonEmpty(_ string: String?) -> String? {
    guard let string, !string.isEmpty else { return nil }
    return string
  }

  private static func unsigned(_ value: Any?) -> UInt64? {
    (value as? NSNumber)?.uint64Value
  }
}
