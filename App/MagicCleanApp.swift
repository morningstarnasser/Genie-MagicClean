import SwiftUI

@main
struct MagicCleanApp: App {
  @State private var model = AppModel()

  var body: some Scene {
    WindowGroup {
      RootView()
        .environment(model)
        .frame(minWidth: 1220, minHeight: 640)
        // UI tests can force dark appearance to capture both looks.
        .preferredColorScheme(UserDefaults.standard.bool(forKey: "uiTestDark") ? .dark : nil)
    }
    .defaultSize(width: 1280, height: 800)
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
