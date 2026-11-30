import AppKit
import GenieMagicCleanCore
import Observation

/// App-wide state: the drive list and which area is showing.
@Observable
final class AppModel {
  var drives: [Drive] = []
  var images: [URL] = []
  var section: AppSection? = .recovery
  var isLoadingDrives = false
  var driveError: String?
  /// Width of the window's content. Views use it to decide what fits.
  var windowWidth: CGFloat = 1280
  /// The drive list has been loading for a while. macOS is not answering.
  var drivesAreSlow = false

  /// Work is running that closing the window would throw away.
  var isBusy: Bool {
    recovery.phase == .scanning || recovery.phase == .recovering || backup.isRunning
      || health.isTesting || tools.isRunning
  }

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
    // `diskutil` normally answers in well under a second.
    let watchdog = Task {
      try? await Task.sleep(for: .seconds(4))
      if !Task.isCancelled { drivesAreSlow = true }
    }
    defer {
      watchdog.cancel()
      drivesAreSlow = false
      isLoadingDrives = false
    }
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
