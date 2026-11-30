import Foundation
import Testing

@testable import GenieMagicCleanCore

private func drive(
  id: String = "disk9", internal isInternal: Bool = false, image: Bool = false,
  removable: Bool = false,
  writable: Bool = true, mountPoints: [String?] = ["/Volumes/STICK"], name: String = "STICK",
  size: UInt64 = 64 << 30
) -> Drive {
  Drive(
    id: id, mediaName: "USB Flash", size: size, isInternal: isInternal, isDiskImage: image,
    isSolidState: false, isWritable: writable, busProtocol: image ? "Disk Image" : "USB",
    smartStatus: "Not Supported", blockSize: 512,
    volumes: mountPoints.enumerated().map { index, mountPoint in
      Volume(
        id: "\(id)s\(index + 1)", name: name, fileSystem: "ExFAT", mountPoint: mountPoint,
        size: size, freeSpace: size / 2)
    }, isRemovable: removable)
}

@Suite struct SafetyPolicyTests {
  @Test func `allows an external drive when the name is typed`() throws {
    let clearance = try SafetyPolicy.clear(drive(), confirmation: "  STICK ")
    #expect(clearance.drive.id == "disk9")
  }

  @Test func `allows an attached disk image`() {
    #expect(SafetyPolicy.denial(for: drive(image: true)) == nil)
  }

  @Test func `allows a card in the built-in reader, which macOS calls internal`() throws {
    let card = drive(internal: true, removable: true)
    #expect(card.isInternal && !card.isFixedInternal)
    #expect(SafetyPolicy.denial(for: card) == nil)
    #expect(try SafetyPolicy.clear(card, confirmation: "STICK").drive.id == "disk9")
  }

  @Test func `a removable card still obeys every other rule`() {
    #expect(
      SafetyPolicy.denial(for: drive(internal: true, removable: true, writable: false)) == .readOnly)
    #expect(
      SafetyPolicy.denial(for: drive(internal: true, removable: true, mountPoints: ["/"]))
        == .systemVolume("/"))
    #expect(throws: SafetyPolicy.Denial.confirmationMismatch) {
      try SafetyPolicy.clear(drive(internal: true, removable: true), confirmation: "falsch")
    }
  }

  @Test func `revalidation fails when a card turned into a fixed drive`() throws {
    let clearance = try SafetyPolicy.clear(drive(internal: true, removable: true), confirmation: "STICK")
    #expect(throws: SafetyPolicy.Denial.driveChanged) {
      try SafetyPolicy.revalidate(clearance, against: [drive(internal: true, removable: false)])
    }
  }

  @Test func `denies the internal drive`() {
    #expect(SafetyPolicy.denial(for: drive(internal: true)) == .internalDrive)
    #expect(throws: SafetyPolicy.Denial.internalDrive) {
      try SafetyPolicy.clear(drive(internal: true), confirmation: "STICK")
    }
  }

  @Test(arguments: ["/", "/System/Volumes/Data", "/Library/Developer/CoreSimulator/Volumes/iOS_22B81"])
  func `denies any drive carrying a volume the system uses`(mountPoint: String) {
    let target = drive(image: true, mountPoints: ["/Volumes/STICK", mountPoint])
    #expect(SafetyPolicy.denial(for: target) == .systemVolume(mountPoint))
  }

  @Test func `denies read-only media`() {
    #expect(SafetyPolicy.denial(for: drive(writable: false)) == .readOnly)
  }

  @Test(arguments: ["", "stick", "STICK2", "disk9"])
  func `denies a wrong confirmation`(typed: String) {
    #expect(throws: SafetyPolicy.Denial.confirmationMismatch) {
      try SafetyPolicy.clear(drive(), confirmation: typed)
    }
  }

  @Test func `allows a drive whose volumes are not mounted`() {
    #expect(SafetyPolicy.denial(for: drive(mountPoints: [nil])) == nil)
  }

  @Test func `revalidation fails when the identifier now names another device`() throws {
    let clearance = try SafetyPolicy.clear(drive(), confirmation: "STICK")
    #expect(throws: SafetyPolicy.Denial.driveChanged) {
      try SafetyPolicy.revalidate(clearance, against: [drive(size: 128 << 30)])
    }
    #expect(throws: SafetyPolicy.Denial.driveChanged) {
      try SafetyPolicy.revalidate(clearance, against: [drive(id: "disk10")])
    }
    #expect(throws: SafetyPolicy.Denial.driveChanged) {
      try SafetyPolicy.revalidate(clearance, against: [])
    }
  }

  @Test func `revalidation fails when the drive became protected`() throws {
    let clearance = try SafetyPolicy.clear(drive(), confirmation: "STICK")
    #expect(throws: SafetyPolicy.Denial.systemVolume("/")) {
      try SafetyPolicy.revalidate(clearance, against: [drive(mountPoints: ["/"])])
    }
    #expect(try SafetyPolicy.revalidate(clearance, against: [drive()]).id == "disk9")
  }
}

@Suite struct DriveInventoryTests {
  @Test func `folds APFS container volumes into their physical drive`() {
    let list: [String: Any] = [
      "AllDisksAndPartitions": [
        [
          "DeviceIdentifier": "disk0", "Size": 1000,
          "Partitions": [["DeviceIdentifier": "disk0s1"], ["DeviceIdentifier": "disk0s2"]],
        ],
        [
          "DeviceIdentifier": "disk3",
          "APFSPhysicalStores": [["DeviceIdentifier": "disk0s2"]],
          "APFSVolumes": [
            ["DeviceIdentifier": "disk3s1", "VolumeName": "Macintosh HD", "MountPoint": "/", "Size": 900],
            ["DeviceIdentifier": "disk3s5", "VolumeName": "Data", "Size": 900],
          ],
        ],
        ["DeviceIdentifier": "disk7", "Size": 64],
        ["DeviceIdentifier": "disk4", "Size": 128],
      ]
    ]
    let details: [String: [String: Any]] = [
      "disk0": [
        "MediaName": "APPLE SSD", "Internal": true, "SolidState": true, "WritableMedia": true, "Size": 1000,
      ],
      "disk0s1": ["Size": 100],
      "disk4": [
        "MediaName": "Built In SDXC Reader", "Internal": true, "RemovableMedia": true,
        "WritableMedia": true, "Size": 128, "FilesystemName": "ExFAT", "VolumeName": "KAMERA",
        "MountPoint": "/Volumes/KAMERA",
      ],
      "disk7": [
        "MediaName": "Disk Image", "Internal": false, "BusProtocol": "Disk Image",
        "WritableMedia": true, "Size": 64, "FilesystemName": "ExFAT", "VolumeName": "KARTE",
        "FreeSpace": 30, "WritableVolume": true,
        "MountPoint": "/Volumes/KARTE",
      ],
    ]

    let drives = DriveInventory.drives(list: list) { details[$0] }

    #expect(drives.map(\.id) == ["disk0", "disk7", "disk4"])
    // A card in the built-in reader: internal by location, but removable media.
    #expect(drives[2].isInternal && drives[2].isRemovable && !drives[2].isFixedInternal)
    #expect(drives[0].isFixedInternal)
    #expect(SafetyPolicy.denial(for: drives[0]) == .internalDrive)
    #expect(drives[0].volumes.map(\.id) == ["disk3s1", "disk3s5"])
    #expect(drives[0].displayName == "Macintosh HD")
    #expect(drives[0].isInternal && !drives[0].isDiskImage)
    #expect(drives[1].isDiskImage)
    #expect(drives[1].displayName == "KARTE")
    #expect(drives[1].volumes.first?.fileSystem == "ExFAT")
    // Free space and writability of an external volume come from `diskutil`, never from a
    // file system call into the volume.
    #expect(drives[1].volumes.first?.freeSpace == 30)
    #expect(drives[1].volumes.first?.isWritable == true)
  }
}

@Suite struct ShellTests {
  @Test func `returns the output of a tool`() throws {
    let data = try Shell.run("/bin/echo", ["hallo"])
    #expect(String(decoding: data, as: UTF8.self) == "hallo\n")
  }

  @Test func `gives up on a tool that does not answer`() {
    let started = Date()
    #expect {
      try Shell.run("/bin/sleep", ["30"], timeout: 1)
    } throws: { error in
      (error as? ShellError)?.status == ShellError.timedOut
    }
    // Back well before the tool would have finished on its own.
    #expect(Date().timeIntervalSince(started) < 6)
  }

  @Test func `reads output larger than a pipe buffer`() throws {
    let data = try Shell.run("/bin/dd", ["if=/dev/zero", "bs=1024", "count=512", "status=none"])
    #expect(data.count == 512 * 1024)
  }

  @Test func `reports a failing tool with its status`() {
    #expect {
      try Shell.run("/bin/ls", ["/gibt/es/nicht"])
    } throws: { error in
      guard let error = error as? ShellError else { return false }
      return error.status != 0 && error.status != ShellError.timedOut
    }
  }
}

@Suite struct VolumeNameTests {
  @Test func `uppercases FAT32 names`() throws {
    #expect(try DiskTools.validated(" ferien ", for: .fat32) == "FERIEN")
  }

  @Test(arguments: ["", "-rf", "a/b", "ZWÖLFZEICHEN", "NAME\nX"])
  func `rejects names diskutil could misread`(name: String) {
    #expect(throws: DiskToolError.invalidVolumeName) {
      try DiskTools.validated(name, for: .fat32)
    }
  }
}

extension DiskImageSuites {
  /// Formatting and erasing for real, on a disk image made for the test.
  @Suite struct DiskToolsEndToEndTests {
    private func attachedDrive(_ attachment: TestImage.Attachment) throws -> Drive {
      try #require(try DriveInventory.current().first { $0.id == attachment.identifier })
    }

    @Test func `formats a disk image and the new volume reads back`() throws {
      let scratch = try Scratch()
      let image = try TestImage.create(fileSystem: "MS-DOS FAT32", in: scratch.url)
      let attachment = try image.attach()
      defer { TestImage.detach(attachment) }

      let before = try attachedDrive(attachment)
      #expect(before.isDiskImage)
      #expect(before.displayName == image.volumeName)

      let clearance = try SafetyPolicy.clear(before, confirmation: image.volumeName)
      try DiskTools.format(clearance, as: .exFAT, name: "NEU")

      let after = try attachedDrive(attachment)
      let volume = try #require(after.volumes.first)
      #expect(volume.name == "NEU")
      #expect(volume.fileSystem == "ExFAT")
      #expect(volume.mountPoint == "/Volumes/NEU")
    }

    @Test func `secure erase leaves nothing to recover`() throws {
      let scratch = try Scratch()
      let image = try TestImage.create(fileSystem: "ExFAT", in: scratch.url)
      try image.withMounted { volume, _ in
        for (name, url) in try Fixtures.writeAll(to: scratch.url) {
          try FileManager.default.copyItem(at: url, to: volume.appendingPathComponent(name))
        }
      }
      let source = try FileBlockSource(url: image.url)
      #expect(
        try RecoveryScanner(source: source).scan(mode: .deep, scope: .wholeDrive).count
          >= Fixtures.carvable.count)

      let attachment = try image.attach()
      let target = try attachedDrive(attachment)
      let clearance = try SafetyPolicy.clear(target, confirmation: image.volumeName)
      try DiskTools.secureErase(clearance, level: .zeros)
      TestImage.detach(attachment)

      #expect(try RecoveryScanner(source: source).scan(mode: .deep, scope: .wholeDrive).isEmpty)
      let bytes = try Data(contentsOf: image.url)
      #expect(bytes.allSatisfy { $0 == 0 })
    }

    @Test func `a stale clearance cannot erase a different drive`() throws {
      let scratch = try Scratch()
      let image = try TestImage.create(fileSystem: "ExFAT", in: scratch.url)
      let attachment = try image.attach()
      let clearance = try SafetyPolicy.clear(try attachedDrive(attachment), confirmation: image.volumeName)
      TestImage.detach(attachment)

      // The identifier is free again; whatever claims it next must not be touched.
      #expect(throws: SafetyPolicy.Denial.self) {
        try DiskTools.secureErase(clearance, level: .zeros)
      }
    }
  }
}

extension DiskImageSuites {
  /// Reads the real drive list. Kept with the disk image suites, because `diskutil` answers
  /// incompletely while other tests attach and erase images.
  @Suite struct LiveInventoryTests {
    @Test func `this Mac's startup drive is denied`() throws {
      let drives = try DriveInventory.current()
      let startup = try #require(drives.first { $0.volumes.contains { $0.mountPoint == "/" } })
      #expect(SafetyPolicy.denial(for: startup) != nil)
      #expect(throws: SafetyPolicy.Denial.self) {
        try SafetyPolicy.clear(startup, confirmation: startup.displayName)
      }
      // Nothing built into this Mac may ever be cleared.
      for drive in drives where drive.isFixedInternal {
        #expect(SafetyPolicy.denial(for: drive) != nil, "\(drive.id)")
      }
    }

    @Test func `reads this Mac's drives`() throws {
      let drives = try DriveInventory.current()
      #expect(drives.contains { $0.isInternal && $0.size > 0 })
      #expect(Set(drives.map(\.id)).count == drives.count)
    }
  }
}
