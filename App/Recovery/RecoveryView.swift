import GenieMagicCleanCore
import SwiftUI

struct RecoveryView: View {
  @Bindable var model: RecoveryModel

  var body: some View {
    Group {
      switch model.phase {
      case .setup: RecoverySetupView(model: model)
      case .scanning where model.files.isEmpty: ScanProgressView(model: model)
      case .scanning, .results, .recovering: RecoveryResultsView(model: model)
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
      subtitle: "Wähle, wonach du suchst und wo. Beim Scan wird nichts verändert."
    ) {
      if let message = model.errorMessage {
        Notice(level: .error, text: LocalizedStringKey(message))
      }
      // Above the drive list on purpose: the list arrives after launch, and anything below
      // it would jump under the pointer.
      SearchKindPicker(model: model)
      TargetPicker(selection: $model.target)

      if case .drive(let drive) = model.target, drive.isFixedInternal, drive.isSolidState {
        Notice(
          level: .warning,
          text:
            "Auf internen SSDs gibt macOS gelöschte Bereiche sofort frei (TRIM) und verschlüsselt sie. Dort ist nach dem Löschen meist nichts mehr zu retten. Gute Chancen haben USB-Sticks, SD-Karten und externe Festplatten."
        )
      }
    }
    // The scan controls sit in a bar that never moves. Inside the scrolling page they would
    // jump when the drive list loads, and a click could land on a drive instead.
    .safeAreaInset(edge: .bottom, spacing: 0) {
      ScanControlBar(model: model)
    }
  }
}

/// Scan depth, scan area and the start button, pinned to the bottom of the window.
private struct ScanControlBar: View {
  @Bindable var model: RecoveryModel

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      // One row when it fits, otherwise the button moves below. Nothing is ever pushed
      // off the edge of a narrow window.
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 12) {
          modePicker
          scopePicker
          Spacer(minLength: 12)
          startButton
        }
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 12) {
            modePicker
            scopePicker
          }
          startButton.frame(maxWidth: .infinity, alignment: .trailing)
        }
        VStack(alignment: .leading, spacing: 8) {
          modePicker
          scopePicker
          startButton.frame(maxWidth: .infinity, alignment: .trailing)
        }
      }
      Text(explanation)
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineLimit(2, reservesSpace: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 28)
    .padding(.vertical, 12)
    .background(.bar)
    .overlay(alignment: .top) { Divider() }
  }

  private var modePicker: some View {
    Picker("Scan-Tiefe", selection: $model.mode) {
      Text("Schnellscan").tag(ScanMode.quick)
      Text("Tiefenscan").tag(ScanMode.deep)
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .fixedSize()
    .accessibilityIdentifier("scan-mode")
  }

  private var scopePicker: some View {
    Picker("Bereich", selection: $model.scope) {
      Text("Nur freier Speicher").tag(ScanScope.freeSpace)
      Text("Ganzes Laufwerk").tag(ScanScope.wholeDrive)
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .fixedSize()
    .disabled(model.mode == .quick)
    .accessibilityIdentifier("scan-scope")
  }

  private var startButton: some View {
    Button("Scan starten", systemImage: "magnifyingglass") { model.startScan() }
      .buttonStyle(.borderedProminent)
      .controlSize(.large)
      .keyboardShortcut(.defaultAction)
      .disabled(model.target == nil)
      .accessibilityIdentifier("scan-start")
  }

  private var explanation: LocalizedStringKey {
    switch (model.mode, model.scope) {
    case (.quick, _):
      "Schnellscan: liest gelöschte Einträge aus dem Dateisystem. Dauert Sekunden und behält Namen und Datum. Funktioniert auf FAT32 und exFAT."
    case (.deep, .freeSpace):
      "Tiefenscan im freien Speicher: sucht dort nach Dateisignaturen, wo gelöschte Dateien liegen. Auf einer fast vollen Karte ist das ein Bruchteil. Ohne erkanntes Dateisystem wird alles gelesen."
    case (.deep, .wholeDrive):
      "Tiefenscan über jeden Sektor: nötig nach einer Formatierung oder bei beschädigtem Dateisystem. Dauert so lange, wie die Karte zum Auslesen braucht."
    }
  }
}

/// Says so when the drive has not delivered anything for a while. Failing media can take
/// minutes over a single read; without this a stuck scan looks like a frozen app.
struct StallNotice: View {
  let model: RecoveryModel
  private static let patience: TimeInterval = 8

  var body: some View {
    TimelineView(.periodic(from: .now, by: 1)) { context in
      let silence = context.date.timeIntervalSince(model.lastProgress)
      if silence >= Self.patience {
        Label(
          "Das Laufwerk antwortet seit \(Int(silence)) Sekunden nicht. Bei beschädigten Datenträgern kann ein Lesezugriff Minuten dauern. Du kannst den Scan jederzeit beenden.",
          systemImage: "exclamationmark.triangle.fill"
        )
        .font(.callout)
        .foregroundStyle(.orange)
        .lineLimit(3)
        .accessibilityIdentifier("scan-stalled")
      }
    }
  }
}

/// "Gesucht: Bilder, Videos". Shown whenever the search was narrowed, so an empty or short
/// list is not mistaken for "there is nothing else on this drive".
struct SearchedKindsLabel: View {
  let model: RecoveryModel

  var body: some View {
    let names = model.searchedKinds.map { Text($0.title) }
    let list = names.dropFirst().reduce(names.first ?? Text(verbatim: "")) {
      $0 + Text(verbatim: ", ") + $1
    }
    (Text("Gesucht: ") + list)
      .font(.callout)
      .foregroundStyle(.secondary)
      .lineLimit(1)
      .accessibilityIdentifier("searched-kinds")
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
        if !model.searchesEverything { SearchedKindsLabel(model: model) }
        Text(
          model.bytesToScan == 0
            ? "Lese Dateisystem … \(model.directoriesRead) Ordner geprüft"
            : "^[\(model.files.count) Datei](inflect: true) gefunden"
        )
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .contentTransition(.numericText())
        if model.bytesToScan > 0 {
          Text(model.scanSummary)
            .font(.callout)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .accessibilityIdentifier("scan-speed")
        }
        StallNotice(model: model)
          .frame(maxWidth: 460)
          .multilineTextAlignment(.center)
      }

      HStack(spacing: 10) {
        ForEach(FileKind.allCases.filter { model.count(of: $0) > 0 }, id: \.self) { kind in
          Label("\(model.count(of: kind))", systemImage: kind.symbol)
            .font(.callout)
            .monospacedDigit()
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.quaternary, in: .capsule)
            .fixedSize()
            .accessibilityLabel(kind.title)
            .accessibilityValue("\(model.count(of: kind))")
        }
      }
      .frame(minHeight: 30)

      Button("Abbrechen", role: .cancel) { model.cancel() }
        .controlSize(.large)
        .accessibilityIdentifier("scan-cancel")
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
