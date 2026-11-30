import GenieMagicCleanCore
import SwiftUI

/// Everything known about the highlighted file, in the inspector.
struct FileDetailsView: View {
  let file: FoundFile?
  let model: RecoveryModel
  /// Opens a file in the full-size Quick Look panel.
  let enlarge: (URL) -> Void

  var body: some View {
    if let file {
      Form {
        Section {
          VStack(alignment: .leading, spacing: 8) {
            FilePreviewArea(file: file, model: model, enlarge: enlarge)
            Text(file.name).font(.headline).textSelection(.enabled)
            ChanceBadge(chance: file.chance)
          }
        }
        Section("Datei") {
          row("Kategorie", Text(file.kind.title))
          row("Typ", file.typeLabel)
          row("Grösse", file.size.byteCount)
          if !file.folder.isEmpty { row("Ursprünglicher Ordner", file.folder) }
          row("Gefunden über", Text(file.origin == .directoryEntry ? "Verzeichniseintrag" : "Dateisignatur"))
        }
        Section("Datum") {
          date("Aufnahme / Inhalt", file.metadata.contentDate)
          date("Geändert", file.metadata.modified)
          date("Erstellt", file.metadata.created)
          if file.metadata.bestDate == nil {
            Text("Zu dieser Datei ist kein Datum erhalten.").foregroundStyle(.secondary)
          }
        }
        if hasContentDetails(file) {
          Section("Inhalt") {
            if let value = file.metadata.dimensions { row("Abmessungen", value) }
            if let value = file.metadata.camera { row("Kamera", value) }
            if let value = file.metadata.location { row("Aufnahmeort", value) }
            if let value = file.metadata.title { row("Titel", value) }
            if let value = file.metadata.duration {
              row("Dauer", Duration.seconds(value).formatted(.time(pattern: .minuteSecond)))
            }
          }
        }
        Section("Datenträger") {
          row("Position", "Byte \(file.offset.formatted())")
        }
      }
      .formStyle(.grouped)
      .accessibilityIdentifier("file-details")
    } else {
      ContentUnavailableView(
        "Keine Datei markiert", systemImage: "doc.text.magnifyingglass",
        description: Text("Klicke eine Zeile an, um Datum, Kamera und weitere Angaben zu sehen."))
    }
  }

  private func hasContentDetails(_ file: FoundFile) -> Bool {
    let metadata = file.metadata
    return metadata.dimensions != nil || metadata.camera != nil || metadata.location != nil
      || metadata.title != nil || metadata.duration != nil
  }

  private func row(_ label: LocalizedStringKey, _ value: String) -> some View {
    LabeledContent(label) { Text(value).textSelection(.enabled) }
  }

  private func row(_ label: LocalizedStringKey, _ value: Text) -> some View {
    LabeledContent(label) { value }
  }

  @ViewBuilder private func date(_ label: LocalizedStringKey, _ value: Date?) -> some View {
    if let value {
      LabeledContent(label) {
        Text(value, format: .dateTime.day().month().year().hour().minute().second())
          .monospacedDigit()
          .textSelection(.enabled)
      }
    }
  }
}
