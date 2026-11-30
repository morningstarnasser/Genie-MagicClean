import MagicCleanCore
import QuickLook
import SwiftUI

/// Step three: browse what was found, tick what to keep, restore it.
struct RecoveryResultsView: View {
  @Bindable var model: RecoveryModel
  @State private var highlighted: FoundFile.ID?
  @State private var preview: URL?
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
        filterBar
        Divider()
        table
        Divider()
        footer
      }
    }
    .searchable(text: $model.searchText, prompt: "Dateiname")
    .quickLookPreview($preview)
    .inspector(isPresented: $showsDetails) {
      FileDetailsView(file: highlightedFile)
        .inspectorColumnWidth(min: 220, ideal: 250, max: 340)
    }
    .toolbar {
      ToolbarItemGroup(placement: .primaryAction) {
        Button("Vorschau", systemImage: "eye") { showPreview() }
          .disabled(highlighted == nil)
          .keyboardShortcut(.space, modifiers: [])
          .help("Markierte Datei ansehen")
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
      .width(min: 160, ideal: 260)
      TableColumn("Typ", value: \.typeLabel) { file in
        Text(file.typeLabel).foregroundStyle(.secondary)
      }
      .width(min: 40, ideal: 52)
      TableColumn("Datum", value: \.sortDate) { file in
        if let date = file.metadata.bestDate {
          Text(date, format: .dateTime.day().month().year().hour().minute())
            .monospacedDigit()
            .foregroundStyle(.secondary)
        } else {
          Text("–").foregroundStyle(.tertiary)
        }
      }
      .width(min: 110, ideal: 140)
      TableColumn("Grösse", value: \.size) { file in
        Text(file.size.byteCount).monospacedDigit().foregroundStyle(.secondary)
      }
      .width(min: 64, ideal: 80)
      TableColumn("Rettungschance", value: \.chance) { file in
        ChanceBadge(chance: file.chance)
      }
      .width(min: 96, ideal: 110)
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
        .disabled(model.phase == .recovering)
      Button("Wiederherstellen …", systemImage: "arrow.down.doc") { chooseDestination() }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(model.checked.isEmpty || model.phase == .recovering)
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

  private func showPreview() {
    guard let file = highlightedFile else { return }
    Task { preview = await model.previewURL(for: file) }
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
