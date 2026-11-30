import MagicCleanCore
import QuickLook
import SwiftUI

/// Step three: browse what was found, tick what to keep, restore it.
struct RecoveryResultsView: View {
  @Bindable var model: RecoveryModel
  @State private var highlighted: FoundFile.ID?
  @State private var quickLook: URL?
  @State private var isChoosingFolder = false
  @State private var showsDetails = true

  private var highlightedFile: FoundFile? { model.files.first { $0.id == highlighted } }

  var body: some View {
    VStack(spacing: 0) {
      if let message = model.errorMessage {
        Notice(level: .error, text: LocalizedStringKey(message)).padding([.horizontal, .top], 16)
      }
      if model.files.isEmpty {
        ContentUnavailableView {
          Label("Nichts gefunden", systemImage: "magnifyingglass")
        } description: {
          Text(
            "Auf diesem Laufwerk liegen keine wiederherstellbaren Dateien. Ein Tiefenscan findet mehr als ein Schnellscan."
          )
        } actions: {
          Button("Neuer Scan") { model.reset() }
        }
      } else {
        if model.phase == .scanning {
          ScanBanner(model: model)
          Divider()
        } else if model.scanStoppedEarly {
          Notice(
            level: .info,
            text:
              "Der Scan wurde vorzeitig beendet. Gezeigt wird, was bis dahin gefunden wurde (\(model.bytesScanned.byteCount) von \(model.bytesToScan.byteCount) gelesen)."
          )
          .padding([.horizontal, .top], 16)
        }
        filterBar
        Divider()
        HStack(spacing: 0) {
          if !model.folderTree.isEmpty {
            FolderPane(model: model)
              .frame(width: 190)
            Divider()
          }
          table
        }
        Divider()
        footer
      }
    }
    .searchable(text: $model.searchText, prompt: "Dateiname")
    .quickLookPreview($quickLook)
    .onChange(of: highlighted) { model.showPreview(for: highlightedFile) }
    .inspector(isPresented: $showsDetails) {
      FileDetailsView(file: highlightedFile, model: model) { quickLook = $0 }
        .inspectorColumnWidth(min: 260, ideal: 300, max: 520)
    }
    .toolbar {
      ToolbarItemGroup(placement: .primaryAction) {
        Button("Gross ansehen", systemImage: "eye") {
          if case .ready(let url) = model.preview { quickLook = url }
        }
        .disabled(!isPreviewReady)
        .keyboardShortcut(.space, modifiers: [])
        .help("Vorschau der markierten Datei in voller Grösse öffnen")
        Toggle("Details", systemImage: "sidebar.trailing", isOn: $showsDetails)
          .help("Details zur markierten Datei")
      }
    }
    .fileImporter(isPresented: $isChoosingFolder, allowedContentTypes: [.folder]) { result in
      if case .success(let url) = result { model.recover(to: url) }
    }
  }

  private var filterBar: some View {
    HStack(spacing: 8) {
      Picker("Kategorie", selection: $model.kindFilter) {
        Text("Alle (\(model.files.count))").tag(FileKind?.none)
        ForEach(FileKind.allCases.filter { model.count(of: $0) > 0 }, id: \.self) { kind in
          Label {
            Text(kind.title) + Text(verbatim: " (\(model.count(of: kind)))")
          } icon: {
            Image(systemName: kind.symbol)
          }
          .tag(FileKind?.some(kind))
        }
      }
      .fixedSize()
      .accessibilityIdentifier("kind-filter")

      if !model.years.isEmpty {
        Picker("Jahr", selection: $model.yearFilter) {
          Text("Alle Jahre").tag(Int?.none)
          ForEach(model.years, id: \.self) { year in
            Text(verbatim: String(year)).tag(Int?.some(year))
          }
        }
        .fixedSize()
        .accessibilityIdentifier("year-filter")
      }

      Spacer()
      Button("Alle auswählen") { model.checkVisible(true) }
        .accessibilityIdentifier("select-all")
      Button("Keine") { model.checkVisible(false) }
        .accessibilityIdentifier("select-none")
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
  }

  private var table: some View {
    Table(model.visibleFiles, selection: $highlighted, sortOrder: $model.sortOrder) {
      TableColumn("") { file in
        CheckButton(isOn: model.checked.contains(file.id), name: file.name) { model.toggle(file.id) }
      }
      .width(22)
      TableColumn("Name", value: \.name, comparator: .localizedStandard) { file in
        Label(file.name, systemImage: file.kind.symbol).lineLimit(1)
      }
      .width(min: 140, ideal: 190)
      TableColumn("Typ", value: \.typeLabel) { file in
        Text(file.typeLabel).foregroundStyle(.secondary)
      }
      .width(min: 40, ideal: 52)
      TableColumn("Datum", value: \.sortDate) { file in
        if let date = file.metadata.bestDate {
          Text(date, format: .dateTime.day().month().year())
            .monospacedDigit()
            .foregroundStyle(.secondary)
        } else {
          Text("–").foregroundStyle(.tertiary)
        }
      }
      .width(min: 96, ideal: 110)
      TableColumn("Grösse", value: \.size) { file in
        Text(file.size.byteCount).monospacedDigit().foregroundStyle(.secondary)
      }
      .width(min: 60, ideal: 72)
      TableColumn("Rettungschance", value: \.chance) { file in
        ChanceBadge(chance: file.chance)
      }
      .width(min: 84, ideal: 100)
    }
    .accessibilityIdentifier("results-table")
  }

  private var footer: some View {
    HStack(spacing: 14) {
      if model.phase == .recovering {
        ProgressView(value: Double(model.recoveredCount), total: Double(max(1, model.recoverTotal)))
          .frame(maxWidth: 220)
        Text("\(model.recoveredCount) von \(model.recoverTotal) wiederhergestellt")
          .font(.callout)
          .monospacedDigit()
          .foregroundStyle(.secondary)
      } else {
        Text("^[\(model.checked.count) Datei](inflect: true) ausgewählt · \(model.checkedSize.byteCount)")
          .font(.callout)
          .monospacedDigit()
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .accessibilityIdentifier("selection-summary")
      }
      Spacer()
      Picker("Ablage", selection: $model.layout) {
        Text("Nach Kategorie und Datum").tag(RecoveryLayout.byKindAndDate)
        Text("Nach Kategorie").tag(RecoveryLayout.byKind)
        Text("Alles in einen Ordner").tag(RecoveryLayout.flat)
      }
      .labelsHidden()
      .fixedSize()
      .disabled(model.phase == .recovering)
      .help("Wie die Dateien im Zielordner sortiert werden")
      .accessibilityIdentifier("layout-picker")
      Button("Neuer Scan") { model.reset() }
        .disabled(model.phase != .results)
      Button("Wiederherstellen …", systemImage: "arrow.down.doc") { chooseDestination() }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(model.checked.isEmpty || model.phase != .results)
        .help(
          model.phase == .scanning
            ? "Wiederherstellen geht nach dem Scan. «Scan beenden» behält die bisherigen Treffer."
            : "Ausgewählte Dateien in einen Ordner schreiben"
        )
        .accessibilityIdentifier("recover-button")
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 12)
    .background(.bar)
  }

  private func chooseDestination() {
    // UI tests pass the folder in, so they do not have to drive a system file panel.
    if let path = UserDefaults.standard.string(forKey: "uiTestOutput") {
      model.recover(to: URL(fileURLWithPath: path))
    } else {
      isChoosingFolder = true
    }
  }

  private var isPreviewReady: Bool {
    if case .ready = model.preview { true } else { false }
  }
}

/// A checkbox that does not steal the table's row selection.
private struct CheckButton: View {
  let isOn: Bool
  let name: String
  let toggle: () -> Void

  var body: some View {
    Button(action: toggle) {
      Image(systemName: isOn ? "checkmark.square.fill" : "square")
        .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        .font(.body)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(name)
    .accessibilityValue(isOn ? "ausgewählt" : "nicht ausgewählt")
    .accessibilityAddTraits(.isToggle)
  }
}

struct ChanceBadge: View {
  let chance: RecoveryChance

  var body: some View {
    switch chance {
    case .high: Badge(text: "Hoch", color: .green)
    case .medium: Badge(text: "Mittel", color: .orange)
    case .low: Badge(text: "Gering", color: .red)
    }
  }
}

/// Progress of a running scan, shown above the results so they can be browsed meanwhile.
private struct ScanBanner: View {
  @Bindable var model: RecoveryModel

  var body: some View {
    HStack(spacing: 14) {
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 8) {
          Text("Scan läuft").font(.headline)
          Text(model.progress, format: .percent.precision(.fractionLength(0)))
            .font(.headline)
            .monospacedDigit()
            .contentTransition(.numericText())
          Text("^[\(model.files.count) Datei](inflect: true) bisher")
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        ProgressView(value: model.progress)
          .accessibilityIdentifier("scan-banner")
        Text(model.scanSummary)
          .font(.callout)
          .foregroundStyle(.secondary)
          .monospacedDigit()
          .lineLimit(1)
          .accessibilityIdentifier("scan-speed")
      }
      Button("Scan beenden") { model.cancel() }
        .help("Beendet den Scan und behält alle bisherigen Treffer")
        .accessibilityIdentifier("scan-stop")
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .background(.bar)
  }
}

/// The original folders of the found files. Picking one narrows the list to it.
private struct FolderPane: View {
  @Bindable var model: RecoveryModel

  var body: some View {
    List(selection: $model.folderFilter) {
      Label("Alle Dateien", systemImage: "tray.full")
        .badge(model.files.count)
        .tag(FolderFilter.all)
        .accessibilityIdentifier("folder-all")
      Section("Ordner") {
        OutlineGroup(model.folderTree, children: \.children) { node in
          Label(node.name, systemImage: "folder")
            .badge(node.count)
            .tag(FolderFilter.path(node.path))
            .accessibilityIdentifier("folder-\(node.path)")
        }
      }
      if model.filesWithoutFolder > 0 {
        Label("Ohne Ordner", systemImage: "questionmark.folder")
          .badge(model.filesWithoutFolder)
          .tag(FolderFilter.none)
          .help(
            "Dateien aus dem Hauptverzeichnis und Funde per Signatur, deren Ordner nicht mehr bekannt ist"
          )
          .accessibilityIdentifier("folder-none")
      }
    }
    .listStyle(.sidebar)
    .scrollContentBackground(.hidden)
  }
}
