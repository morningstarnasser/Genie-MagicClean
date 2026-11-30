import SwiftUI

struct RootView: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    @Bindable var model = model
    NavigationSplitView {
      List(AppSection.allCases, selection: $model.section) { section in
        Label(section.title, systemImage: section.symbol)
          .tag(section)
          .accessibilityIdentifier("section-\(section.rawValue)")
      }
      .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
      .safeAreaInset(edge: .bottom) { SidebarFooter() }
    } detail: {
      switch model.section ?? .recovery {
      case .recovery: RecoveryView(model: model.recovery)
      case .backup: BackupView(model: model.backup)
      case .cleanup: CleanupView(model: model.cleanup)
      case .health: HealthView(model: model.health)
      case .tools: ToolsView(model: model.tools)
      }
    }
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button("Aktualisieren", systemImage: "arrow.clockwise") {
          Task { await model.refreshDrives() }
        }
        .help("Laufwerke neu einlesen")
        .disabled(model.isLoadingDrives)
      }
    }
    .onGeometryChange(for: CGFloat.self) {
      $0.size.width
    } action: {
      model.windowWidth = $0
    }
    .closingDisabled(model.isBusy)
    .task { await model.refreshDrives() }
    .task { await model.watchVolumes() }
  }
}

/// Summarises what is attached, at the foot of the sidebar.
private struct SidebarFooter: View {
  @Environment(AppModel.self) private var model

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "externaldrive.connected.to.line.below")
        .accessibilityHidden(true)
      Text("^[\(model.drives.count) Laufwerk](inflect: true) erkannt")
    }
    .font(.footnote)
    .foregroundStyle(.secondary)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
  }
}

extension View {
  /// Keeps the window open while work is running that closing would throw away.
  @ViewBuilder fileprivate func closingDisabled(_ disabled: Bool) -> some View {
    if #available(macOS 15.0, *) {
      windowDismissBehavior(disabled ? .disabled : .automatic)
    } else {
      self
    }
  }
}
