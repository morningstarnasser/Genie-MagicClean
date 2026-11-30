import AppKit
import MagicCleanCore
import Observation

/// App-wide state: the drive list and which area is showing.
@Observable
final class AppModel {
  var drives: [Drive] = []
  var images: [URL] = []
  var section: AppSection? = .recovery
  var isLoadingDrives = false
  var driveError: String?

  let recovery = RecoveryModel()
  let backup = BackupModel()
  let cleanup = CleanupModel()
  let health = HealthModel()
  let tools = ToolsModel()

  init() {
    // UI tests hand the app a disk image and an output folder instead of driving file panels.
    if let path = UserDefaults.standard.string(forKey: "uiTestImage") {
      let url = URL(fileURLWithPath: path)
      images = [url]
      recovery.target = .image(url)
    }
  }

  /// Every place a scan or backup can read from: attached drives first, then opened images.
  var targets: [ScanTarget] {
    drives.map(ScanTarget.drive) + images.map(ScanTarget.image)
  }

  func refreshDrives() async {
    isLoadingDrives = true
    defer { isLoadingDrives = false }
    do {
      drives = try await Background.run {
        try DriveInventory.current().filter { !$0.isSystemManagedImage }
      }
      driveError = nil
    } catch {
      driveError = String(localized: "Die Laufwerke konnten nicht gelesen werden.")
    }
  }

  func addImage(_ url: URL) {
    if !images.contains(url) { images.append(url) }
  }

  /// Keeps the drive list current while volumes come and go.
  func watchVolumes() async {
    let center = NSWorkspace.shared.notificationCenter
    await withTaskGroup(of: Void.self) { group in
      for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
        group.addTask {
          for await _ in center.notifications(named: name) {
            await self.refreshDrives()
          }
        }
      }
    }
  }
}
