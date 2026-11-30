import AppKit
import SwiftUI

@main
struct GenieMagicCleanApp: App {
  @State private var model = AppModel()

  var body: some Scene {
    WindowGroup {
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
      CommandGroup(replacing: .newItem) {}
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
