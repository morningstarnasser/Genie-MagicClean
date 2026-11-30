import Foundation
import GenieMagicCleanCore

/// Something that can be read block by block: a drive, or a disk image file.
nonisolated enum ScanTarget: Identifiable, Hashable {
  case drive(Drive)
  case image(URL)

  var id: String {
    switch self {
    case .drive(let drive): "drive:" + drive.id
    case .image(let url): "image:" + url.path
    }
  }

  var title: String {
    switch self {
    case .drive(let drive): drive.displayName
    case .image(let url): url.lastPathComponent
    }
  }

  var size: UInt64 {
    switch self {
    case .drive(let drive): drive.size
    case .image(let url):
      UInt64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
  }

  var symbol: String {
    switch self {
    case .image: "doc.zipper"
    case .drive(let drive):
      if drive.isDiskImage {
        "opticaldiscdrive"
      } else if drive.isFixedInternal {
        "internaldrive"
      } else {
        "externaldrive"
      }
    }
  }

  /// Whole-disk identifier, used to keep recovered files off the drive being scanned.
  var driveIdentifier: String? {
    if case .drive(let drive) = self { drive.id } else { nil }
  }

  /// Opens the target for reading. A drive asks for an administrator password.
  func open() throws -> any BlockSource {
    let source: any BlockSource =
      switch self {
      // Device reads happen in a helper process. A drive that stops answering then
      // blocks the helper, not the app.
      case .drive(let drive): try RawDevice.open(drive, helper: Bundle.main.executableURL)
      case .image(let url): try FileBlockSource(url: url)
      }
    // UI tests slow reads down to watch a scan in progress, like a slow card would.
    let delay = UserDefaults.standard.double(forKey: "uiTestReadDelay")
    return delay > 0 ? SlowBlockSource(base: source, delay: delay) : source
  }
}

/// Delays large reads. Only used by UI tests, through a launch argument.
nonisolated struct SlowBlockSource: BlockSource {
  let base: any BlockSource
  /// Seconds each large read takes. A big value imitates a drive that stopped answering.
  let delay: Double

  var size: UInt64 { base.size }
  var identifier: String { base.identifier }

  func read(offset: UInt64, length: Int) throws -> [UInt8] {
    if length >= 1 << 20 { Thread.sleep(forTimeInterval: delay) }
    return try base.read(offset: offset, length: length)
  }
}
