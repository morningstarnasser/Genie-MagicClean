import AppKit
import GenieMagicCleanCore
import SwiftUI

struct BackupView: View {
  @Bindable var model: BackupModel
  @Environment(AppModel.self) private var app

  var body: some View {
    Page(
      title: "Byte-genaues Backup",
      subtitle:
        "Sichert ein Laufwerk Sektor für Sektor in eine Image-Datei. Bei einem defekten Datenträger scannst du danach das Image statt des Laufwerks."
    ) {
      if let message = model.errorMessage {
        Notice(level: .error, text: LocalizedStringKey(message))
      }

      if model.isRunning {
        VStack(alignment: .leading, spacing: 12) {
          Text("Sichere \(model.target?.title ?? "")").font(.headline)
          ProgressView(value: model.fraction)
          HStack {
            Text("\(model.copied.byteCount) von \(model.total.byteCount)")
              .monospacedDigit()
              .foregroundStyle(.secondary)
            Spacer()
            Button("Abbrechen", role: .cancel) { model.cancel() }
          }
        }
        .card()
      } else {
        TargetPicker(selection: $model.target)
        HStack {
          Spacer()
          Button("Backup erstellen …", systemImage: "externaldrive.badge.plus") { chooseOutput() }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(model.target == nil)
            .accessibilityIdentifier("backup-start")
        }
      }

      if let result = model.result, let output = model.output {
        BackupResultView(result: result, output: output) {
          app.addImage(output)
          app.recovery.target = .image(output)
          app.section = .recovery
        }
      }
    }
    .navigationTitle("Backup")
  }

  private func chooseOutput() {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "\(model.target?.title ?? "Laufwerk").img"
    panel.canCreateDirectories = true
    panel.message = String(localized: "Das Image wird so gross wie das Laufwerk.")
    guard panel.runModal() == .OK, let url = panel.url else { return }
    model.start(writingTo: url)
  }
}

private struct BackupResultView: View {
  let result: ImagingResult
  let output: URL
  let scan: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("Backup fertig", systemImage: "checkmark.circle.fill")
        .font(.headline)
        .symbolRenderingMode(.multicolor)
      if result.unreadableBytes > 0 {
        Notice(
          level: .warning,
          text:
            "\(result.unreadableBytes.byteCount) waren nicht lesbar und stehen im Image als Nullen. Das Laufwerk hat defekte Bereiche."
        )
      }
      LabeledContent("Datei", value: output.path(percentEncoded: false))
      LabeledContent("Grösse", value: result.bytesCopied.byteCount)
      LabeledContent("SHA-256") {
        Text(result.sha256).font(.caption.monospaced()).textSelection(.enabled).lineLimit(1)
      }
      HStack {
        Button("Im Finder zeigen", systemImage: "folder") {
          NSWorkspace.shared.activateFileViewerSelecting([output])
        }
        Button("Dieses Image scannen", systemImage: "lifepreserver", action: scan)
      }
    }
    .card()
    .accessibilityIdentifier("backup-result")
  }
}
