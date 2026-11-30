import MagicCleanCore
import SwiftUI

struct RecoveryView: View {
  @Bindable var model: RecoveryModel

  var body: some View {
    Group {
      switch model.phase {
      case .setup: RecoverySetupView(model: model)
      case .scanning: ScanProgressView(model: model)
      case .results, .recovering: RecoveryResultsView(model: model)
      case .finished: RecoveryFinishedView(model: model)
      }
    }
    .navigationTitle("Datenrettung")
  }
}

/// Step one: pick what to scan and how thoroughly.
struct RecoverySetupView: View {
  @Bindable var model: RecoveryModel

  var body: some View {
    Page(
      title: "Verlorene Dateien finden",
      subtitle: "Wähle ein Laufwerk oder ein Disk-Image. Beim Scan wird nichts verändert."
    ) {
      if let message = model.errorMessage {
        Notice(level: .error, text: LocalizedStringKey(message))
      }
      TargetPicker(selection: $model.target)

      if case .drive(let drive) = model.target, drive.isInternal, drive.isSolidState {
        Notice(
          level: .warning,
          text:
            "Auf internen SSDs gibt macOS gelöschte Bereiche sofort frei (TRIM) und verschlüsselt sie. Dort ist nach dem Löschen meist nichts mehr zu retten. Gute Chancen haben USB-Sticks, SD-Karten und externe Festplatten."
        )
      }

      VStack(alignment: .leading, spacing: 10) {
        Text("Scan-Tiefe").font(.headline)
        Picker("Scan-Tiefe", selection: $model.mode) {
          Text("Schnellscan").tag(ScanMode.quick)
          Text("Tiefenscan").tag(ScanMode.deep)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 320)
        .accessibilityIdentifier("scan-mode")
        Text(
          model.mode == .quick
            ? "Liest gelöschte Einträge aus dem Dateisystem. Dauert Sekunden und behält die Namen. Funktioniert auf FAT32 und exFAT."
            : "Schnellscan plus Suche nach Dateisignaturen in jedem Sektor. Findet auch Dateien nach einer Formatierung, dann aber ohne Originalnamen."
        )
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      }
      .card()

      HStack {
        Spacer()
        Button("Scan starten", systemImage: "magnifyingglass") { model.startScan() }
          .buttonStyle(.borderedProminent)
          .controlSize(.large)
          .keyboardShortcut(.defaultAction)
          .disabled(model.target == nil)
          .accessibilityIdentifier("scan-start")
      }
    }
  }
}

/// Step two: live progress while sectors are read.
struct ScanProgressView: View {
  @Bindable var model: RecoveryModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(spacing: 28) {
      ZStack {
        Circle().stroke(.quaternary, lineWidth: 10)
        Circle()
          .trim(from: 0, to: model.progress)
          .stroke(.tint, style: StrokeStyle(lineWidth: 10, lineCap: .round))
          .rotationEffect(.degrees(-90))
          .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: model.progress)
        VStack(spacing: 2) {
          Text(model.progress, format: .percent.precision(.fractionLength(0)))
            .font(.system(.largeTitle, design: .rounded, weight: .semibold))
            .monospacedDigit()
            .contentTransition(.numericText())
          Text("gescannt").font(.callout).foregroundStyle(.secondary)
        }
      }
      .frame(width: 190, height: 190)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Scan-Fortschritt")
      .accessibilityValue(Text(model.progress, format: .percent.precision(.fractionLength(0))))

      VStack(spacing: 6) {
        Text(model.target?.title ?? "").font(.title3.weight(.semibold))
        Text("^[\(model.files.count) Datei](inflect: true) gefunden")
          .foregroundStyle(.secondary)
          .monospacedDigit()
          .contentTransition(.numericText())
      }

      HStack(spacing: 10) {
        ForEach(FileKind.allCases.filter { model.count(of: $0) > 0 }, id: \.self) { kind in
          Label("\(model.count(of: kind))", systemImage: kind.symbol)
            .font(.callout)
            .monospacedDigit()
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.quaternary, in: .capsule)
            .accessibilityLabel(kind.title)
            .accessibilityValue("\(model.count(of: kind))")
        }
      }
      .frame(minHeight: 30)

      Button("Abbrechen", role: .cancel) { model.cancel() }
        .controlSize(.large)
        .keyboardShortcut(.cancelAction)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(40)
    .accessibilityIdentifier("scan-progress")
  }
}

/// Step four: what was restored, how it was sorted, and where.
struct RecoveryFinishedView: View {
  @Bindable var model: RecoveryModel

  var body: some View {
    ContentUnavailableView {
      Label(
        "^[\(model.recovered.count) Datei](inflect: true) wiederhergestellt",
        systemImage: "checkmark.circle.fill"
      )
      .symbolRenderingMode(.multicolor)
      .accessibilityIdentifier("recovery-finished")
    } description: {
      VStack(spacing: 12) {
        HStack(spacing: 8) {
          ForEach(model.recoveredByKind, id: \.kind) { entry in
            Label {
              Text(entry.kind.title) + Text(verbatim: " \(entry.count)")
            } icon: {
              Image(systemName: entry.kind.symbol)
            }
            .font(.callout)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.quaternary, in: .capsule)
          }
        }
        if let destination = model.destination {
          Text(destination.path(percentEncoded: false))
            .textSelection(.enabled)
            .accessibilityIdentifier("recovery-destination")
        }
        Text(
          "Jede Datei hat ihr ursprüngliches Datum zurück. Der Bericht listet Kategorie, Daten, Kamera, Grösse und Prüfsumme auf."
        )
        .font(.callout)
      }
    } actions: {
      if let destination = model.destination {
        Button("Im Finder zeigen", systemImage: "folder") {
          NSWorkspace.shared.activateFileViewerSelecting([destination])
        }
        .buttonStyle(.borderedProminent)
        Button("Bericht öffnen", systemImage: "doc.text.magnifyingglass") {
          NSWorkspace.shared.open(destination.appendingPathComponent(RecoveryReport.htmlName))
        }
        .accessibilityIdentifier("open-report")
      }
      Button("Zurück zu den Treffern") { model.phase = .results }
      Button("Neuer Scan") { model.reset() }
    }
  }
}
