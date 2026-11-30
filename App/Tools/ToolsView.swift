import GenieMagicCleanCore
import SwiftUI

struct ToolsView: View {
  @Bindable var model: ToolsModel
  @Environment(AppModel.self) private var app

  var body: some View {
    Page(
      title: "Formatieren & Löschen",
      subtitle:
        "Nur für externe Laufwerke und Disk-Images. Interne Laufwerke und alles, was das System verwendet, bleiben gesperrt."
    ) {
      if let message = model.successMessage {
        Notice(level: .info, text: LocalizedStringKey(message))
          .accessibilityIdentifier("tools-success")
      }
      ForEach(app.drives) { drive in
        ToolsDriveRow(drive: drive, model: model)
      }
      if app.drives.isEmpty {
        ContentUnavailableView("Kein Laufwerk", systemImage: "externaldrive.badge.questionmark")
      }
    }
    .navigationTitle("Formatieren & Löschen")
    .sheet(item: $model.request) { request in
      ConfirmSheet(model: model, request: request)
    }
  }
}

private struct ToolsDriveRow: View {
  let drive: Drive
  let model: ToolsModel

  private var denial: SafetyPolicy.Denial? { SafetyPolicy.denial(for: drive) }

  var body: some View {
    HStack(spacing: 14) {
      Image(systemName: denial == nil ? "externaldrive" : "lock.fill")
        .font(.title2)
        .foregroundStyle(denial == nil ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        .frame(width: 36)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 8) {
          Text(drive.displayName).font(.headline)
          if denial != nil { Badge(text: "Gesperrt") }
        }
        Text(
          denial.map(ToolsModel.message)
            ?? "\(drive.size.byteCount) · \(drive.volumes.first?.fileSystem ?? String(localized: "kein Dateisystem"))"
        )
        .font(.callout)
        .foregroundStyle(.secondary)
      }
      Spacer()
      Button("Formatieren …") { model.begin(.format, on: drive) }
        .disabled(denial != nil)
        .accessibilityIdentifier("format-\(drive.id)")
      Button("Sicher löschen …", role: .destructive) { model.begin(.erase, on: drive) }
        .disabled(denial != nil)
        .accessibilityIdentifier("erase-\(drive.id)")
    }
    .card(padding: 14)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("tools-drive-\(drive.id)")
  }
}

/// Asks for the settings and for the drive's name, typed, before anything is destroyed.
private struct ConfirmSheet: View {
  @Bindable var model: ToolsModel
  let request: ToolsModel.Request
  @Environment(AppModel.self) private var app
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Label(
        request.action == .format ? "Laufwerk formatieren" : "Laufwerk sicher löschen",
        systemImage: "exclamationmark.triangle.fill"
      )
      .font(.title2.bold())
      .symbolRenderingMode(.multicolor)

      Text(
        "Alle Daten auf **\(request.drive.displayName)** (\(request.drive.size.byteCount)) gehen verloren. Das lässt sich nicht rückgängig machen."
      )
      .fixedSize(horizontal: false, vertical: true)

      Form {
        if request.action == .format {
          Picker("Dateisystem", selection: $model.fileSystem) {
            Text("exFAT (Mac und Windows)").tag(FormatFileSystem.exFAT)
            Text("FAT32 (Kameras, ältere Geräte)").tag(FormatFileSystem.fat32)
            Text("APFS (nur Mac)").tag(FormatFileSystem.apfs)
            Text("Mac OS Extended").tag(FormatFileSystem.hfsPlus)
          }
          TextField("Name", text: $model.volumeName)
            .accessibilityIdentifier("volume-name")
        } else {
          Picker("Verfahren", selection: $model.eraseLevel) {
            Text("Einmal mit Nullen").tag(EraseLevel.zeros)
            Text("Einmal mit Zufallsdaten").tag(EraseLevel.random)
            Text("Dreimal").tag(EraseLevel.threePass)
            Text("Siebenmal").tag(EraseLevel.sevenPass)
          }
          if request.drive.isSolidState {
            Text("Auf SSDs und Flash-Speicher erreicht Überschreiben nicht garantiert jede Speicherzelle.")
              .font(.callout)
              .foregroundStyle(.secondary)
          }
        }
        TextField(
          "Zur Bestätigung den Namen eintippen", text: $model.confirmation,
          prompt: Text(request.drive.displayName)
        )
        .accessibilityIdentifier("confirm-name")
      }
      .formStyle(.grouped)
      .scrollDisabled(true)

      if let message = model.errorMessage {
        Notice(level: .error, text: LocalizedStringKey(message))
      }

      HStack {
        if model.isRunning { ProgressView().controlSize(.small) }
        Spacer()
        Button("Abbrechen", role: .cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
          .disabled(model.isRunning)
        Button(request.action == .format ? "Formatieren" : "Löschen", role: .destructive) {
          model.perform { await app.refreshDrives() }
        }
        .buttonStyle(.borderedProminent)
        .tint(.red)
        .disabled(!model.isConfirmed(for: request.drive) || model.isRunning)
        .accessibilityIdentifier("confirm-destroy")
      }
    }
    .padding(22)
    .frame(width: 480)
    .interactiveDismissDisabled(model.isRunning)
  }
}
