import AppKit
import GenieMagicCleanCore
import SwiftUI

/// Entry point. The same executable also serves as block reader: started with
/// `--block-reader` it only reads a device for the app and never shows a window.
@main
enum Launcher {
  static func main() {
    BlockReaderHelper.runIfRequested()
    GenieMagicCleanApp.main()
  }
}

struct GenieMagicCleanApp: App {
  @State private var model = AppModel()

  var body: some Scene {
    // One window, not a window group. Closing it quits the app, as people expect from a
    // utility. A window group left the app running without any window, and the Dock or
    // Launchpad then only activated that invisible app.
    Window("Genie MagicClean", id: "main") {
      RootView()
        .environment(model)
        // Small enough for any display. Views adapt to the width instead of demanding one;
        // a window that is smaller than its content gets clipped, not resized.
        .frame(minWidth: 900, minHeight: 560)
        .task { applyTestWindowSize() }
        // UI tests can force dark appearance to capture both looks.
        .preferredColorScheme(UserDefaults.standard.bool(forKey: "uiTestDark") ? .dark : nil)
    }
    .defaultSize(width: 1280, height: 800)
    .windowResizability(.contentMinSize)
    .commands {
      CommandGroup(after: .toolbar) {
        Button("Laufwerke aktualisieren", systemImage: "arrow.clockwise") {
          Task { await model.refreshDrives() }
        }
        .keyboardShortcut("r")
      }
    }
  }
}

/// Brings the window to a usable size.
///
/// macOS restores the last window frame and does not grow it when the app's minimum size has
/// gone up since, which leaves content cut off. UI tests can also ask for a specific size.
private func applyTestWindowSize() {
  guard let window = NSApplication.shared.windows.first else { return }
  let minimum = NSSize(width: 900, height: 560)
  window.contentMinSize = minimum

  let width = UserDefaults.standard.double(forKey: "uiTestWindowWidth")
  let height = UserDefaults.standard.double(forKey: "uiTestWindowHeight")
  if width > 0, height > 0 {
    window.setContentSize(NSSize(width: max(width, minimum.width), height: max(height, minimum.height)))
    return
  }
  let current = window.contentLayoutRect.size
  if current.width < minimum.width || current.height < minimum.height {
    window.setContentSize(
      NSSize(width: max(current.width, minimum.width), height: max(current.height, minimum.height)))
  }
}
