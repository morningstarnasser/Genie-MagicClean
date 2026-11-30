import GenieMagicCleanCore
import SwiftUI

struct CleanupView: View {
  @Bindable var model: CleanupModel
  @State private var isChoosingFolder = false
  @State private var isConfirming = false

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      content
      Divider()
      footer
    }
    .navigationTitle("Aufräumen")
    .fileImporter(isPresented: $isChoosingFolder, allowedContentTypes: [.folder]) { result in
      if case .success(let url) = result { model.folder = url }
    }
    .confirmationDialog(
      "^[\(model.checked.count) Objekt](inflect: true) in den Papierkorb legen?",
      isPresented: $isConfirming
    ) {
      Button("In den Papierkorb legen", role: .destructive) { model.moveCheckedToTrash() }
    } message: {
      Text("Es wird nichts endgültig gelöscht. Im Papierkorb lässt sich alles zurücklegen.")
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 12) {
      Picker("Bereich", selection: $model.mode) {
        Text("Caches & Logs").tag(CleanupModel.Mode.caches)
        Text("Grosse Dateien").tag(CleanupModel.Mode.largeFiles)
        Text("Duplikate").tag(CleanupModel.Mode.duplicates)
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .frame(maxWidth: 420)
      .accessibilityIdentifier("cleanup-mode")

      HStack(spacing: 10) {
        if model.mode != .caches {
          Label(model.folder.path(percentEncoded: false), systemImage: "folder")
            .lineLimit(1)
            .truncationMode(.middle)
            .foregroundStyle(.secondary)
          Button("Ordner wählen …") { isChoosingFolder = true }
        } else {
          Text("Zwischenspeicher, Protokolle und Xcode-Build-Daten in deinem Benutzerordner.")
            .foregroundStyle(.secondary)
        }
        Spacer()
        if model.isScanning {
          ProgressView().controlSize(.small)
          Button("Abbrechen", role: .cancel) { model.cancel() }
        } else {
          Button("Suchen", systemImage: "magnifyingglass") { model.scan() }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("cleanup-scan")
        }
      }
      if let message = model.errorMessage {
        Notice(level: .warning, text: LocalizedStringKey(message))
      }
    }
    .padding(16)
    .onChange(of: model.mode) {
      model.items = []
      model.groups = []
      model.checked = []
      model.hasScanned = false
    }
  }

  @ViewBuilder private var content: some View {
    if model.items.isEmpty && model.groups.isEmpty {
      ContentUnavailableView {
        Label(
          model.hasScanned ? "Nichts gefunden" : "Noch nicht gesucht",
          systemImage: model.hasScanned ? "checkmark.circle" : "sparkles")
      } description: {
        Text(
          model.hasScanned
            ? "Hier gibt es nichts aufzuräumen."
            : "Starte die Suche. Es wird erst etwas entfernt, wenn du es auswählst und bestätigst.")
      }
    } else if model.mode == .duplicates {
      List {
        ForEach(model.groups) { group in
          Section {
            ForEach(group.files, id: \.self) { url in
              CleanupRow(url: url, size: group.size, isOn: model.checked.contains(url)) {
                model.toggle(url)
              }
            }
          } header: {
            Text("^[\(group.files.count) Kopie](inflect: true) · \(group.reclaimable.byteCount) frei")
          }
        }
      }
    } else {
      List(model.items) { item in
        CleanupRow(url: item.url, size: item.size, isOn: model.checked.contains(item.url)) {
          model.toggle(item.url)
        }
      }
      .accessibilityIdentifier("cleanup-list")
    }
  }

  private var footer: some View {
    HStack(spacing: 14) {
      Text("^[\(model.checked.count) Objekt](inflect: true) ausgewählt · \(model.checkedSize.byteCount)")
        .font(.callout)
        .monospacedDigit()
        .foregroundStyle(.secondary)
      if model.freed > 0 {
        Label("\(model.freed.byteCount) freigegeben", systemImage: "checkmark.circle.fill")
          .font(.callout)
          .symbolRenderingMode(.multicolor)
      }
      Spacer()
      if model.mode == .duplicates, !model.groups.isEmpty {
        Button("Überzählige auswählen") { model.checkSurplusDuplicates() }
          .help("Wählt alle Kopien ausser der ersten jeder Gruppe")
      }
      Button("In den Papierkorb …", systemImage: "trash") { isConfirming = true }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(model.checked.isEmpty)
        .accessibilityIdentifier("cleanup-trash")
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
    .background(.bar)
  }
}

private struct CleanupRow: View {
  let url: URL
  let size: UInt64
  let isOn: Bool
  let toggle: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      Button(action: toggle) {
        Image(systemName: isOn ? "checkmark.square.fill" : "square")
          .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
      }
      .buttonStyle(.plain)
      .accessibilityLabel(url.lastPathComponent)
      .accessibilityValue(isOn ? "ausgewählt" : "nicht ausgewählt")
      .accessibilityAddTraits(.isToggle)

      VStack(alignment: .leading, spacing: 1) {
        Text(url.lastPathComponent).lineLimit(1)
        Text(url.deletingLastPathComponent().path(percentEncoded: false))
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      }
      Spacer()
      Text(size.byteCount).monospacedDigit().foregroundStyle(.secondary)
      Button("Im Finder zeigen", systemImage: "arrow.up.forward.app") {
        NSWorkspace.shared.activateFileViewerSelecting([url])
      }
      .labelStyle(.iconOnly)
      .buttonStyle(.borderless)
    }
    .padding(.vertical, 2)
  }
}
