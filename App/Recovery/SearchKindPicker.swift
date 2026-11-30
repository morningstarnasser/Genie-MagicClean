import GenieMagicCleanCore
import SwiftUI

/// "What are you looking for?" Tiles for everything and for each category, chosen before
/// the scan starts.
struct SearchKindPicker: View {
  @Bindable var model: RecoveryModel

  private let columns = [GridItem(.adaptive(minimum: 215), spacing: 10)]

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Wonach suchst du?").font(.headline)
      LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
        SearchKindTile(
          title: "Alles", examples: "Jede Datei", symbol: "square.grid.2x2",
          isSelected: model.searchesEverything
        ) {
          model.searchEverything()
        }
        .accessibilityIdentifier("search-all")

        ForEach(FileKind.allCases, id: \.self) { kind in
          SearchKindTile(
            title: kind.title, examples: kind.examples, symbol: kind.symbol,
            isSelected: !model.searchesEverything && model.kinds.contains(kind)
          ) {
            model.toggleSearch(for: kind)
          }
          .accessibilityIdentifier("search-\(kind.rawValue)")
        }
      }
      Text(hint)
        .font(.callout)
        .foregroundStyle(.secondary)
    }
  }

  private var hint: LocalizedStringKey {
    model.searchesEverything
      ? "Tippe auf eine Kategorie, um nur danach zu suchen. Mehrere lassen sich kombinieren."
      : "Andere Dateien werden weder geprüft noch aufgelistet. Das macht den Scan schneller."
  }
}

private struct SearchKindTile: View {
  let title: LocalizedStringKey
  let examples: LocalizedStringKey
  let symbol: String
  let isSelected: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 10) {
        Image(systemName: symbol)
          .font(.title3)
          .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
          .frame(width: 26)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 1) {
          Text(title).font(.body.weight(.medium)).lineLimit(1)
          Text(examples)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Spacer(minLength: 0)
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
          .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
          .accessibilityHidden(true)
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        isSelected
          ? AnyShapeStyle(.tint.opacity(0.12)) : AnyShapeStyle(Color(nsColor: .controlBackgroundColor)),
        in: .rect(cornerRadius: 10)
      )
      .overlay {
        RoundedRectangle(cornerRadius: 10)
          .strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator.opacity(0.6)))
      }
      .contentShape(.rect(cornerRadius: 10))
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityValue(isSelected ? Text("ausgewählt") : Text("nicht ausgewählt"))
  }
}

extension FileKind {
  /// A few formats a person recognises, shown under the category name.
  var examples: LocalizedStringKey {
    switch self {
    case .image: "JPG, PNG, HEIC, RAW"
    case .video: "MP4, MOV, AVI"
    case .audio: "MP3, WAV, M4A"
    case .document: "PDF, Word, Excel"
    case .archive: "ZIP, RAR, 7Z"
    case .other: "Alles Übrige"
    }
  }
}
