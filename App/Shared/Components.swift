import GenieMagicCleanCore
import SwiftUI

/// A page in the detail area: large title, one line of explanation, then content.
struct Page<Content: View>: View {
  let title: LocalizedStringKey
  let subtitle: LocalizedStringKey
  @ViewBuilder var content: Content

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        VStack(alignment: .leading, spacing: 4) {
          Text(title).font(.largeTitle.bold())
          Text(subtitle).foregroundStyle(.secondary)
        }
        content
      }
      .frame(maxWidth: 820, alignment: .leading)
      .padding(28)
      .frame(maxWidth: .infinity)
    }
  }
}

extension View {
  /// Hides the label of a control when there is no room for it. The label stays available
  /// to assistive technology either way.
  @ViewBuilder func labelsHidden(_ hidden: Bool) -> some View {
    if hidden { labelsHidden() } else { self }
  }

  /// A quiet raised surface for grouping related content.
  func card(padding: CGFloat = 16) -> some View {
    self.padding(padding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 12))
      .overlay {
        RoundedRectangle(cornerRadius: 12).strokeBorder(.separator.opacity(0.6))
      }
  }
}

/// How full something is, as a thin bar.
struct UsageBar: View {
  let fraction: Double

  var body: some View {
    Capsule()
      .fill(.quaternary)
      .frame(height: 5)
      .overlay(alignment: .leading) {
        GeometryReader { proxy in
          Capsule()
            .fill(fraction > 0.9 ? AnyShapeStyle(.orange) : AnyShapeStyle(.tint))
            .frame(width: max(5, proxy.size.width * min(1, max(0, fraction))))
        }
      }
      .accessibilityElement()
      .accessibilityLabel("Belegung")
      .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
  }
}

/// A small coloured label, such as "Extern" or "Gesperrt".
struct Badge: View {
  let text: LocalizedStringKey
  var color: Color = .secondary

  var body: some View {
    Text(text)
      .font(.caption.weight(.medium))
      .padding(.horizontal, 7)
      .padding(.vertical, 2)
      .foregroundStyle(color)
      .background(color.opacity(0.14), in: .capsule)
  }
}

/// An inline notice with an icon: information, warning or error.
struct Notice: View {
  enum Level { case info, warning, error }

  let level: Level
  let text: LocalizedStringKey

  var body: some View {
    Label {
      // No `fixedSize` here: a text that insists on its full height reports an enormous
      // minimum height when measured at a narrow width, and outside a scroll view that
      // pushes the whole window content out of the window.
      Text(text)
    } icon: {
      Image(systemName: symbol).foregroundStyle(color)
    }
    .font(.callout)
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(color.opacity(0.1), in: .rect(cornerRadius: 10))
  }

  private var symbol: String {
    switch level {
    case .info: "info.circle.fill"
    case .warning: "exclamationmark.triangle.fill"
    case .error: "xmark.octagon.fill"
    }
  }

  private var color: Color {
    switch level {
    case .info: .accentColor
    case .warning: .orange
    case .error: .red
    }
  }
}

/// A figure with a caption, for results and statistics.
struct StatTile: View {
  let value: String
  let label: LocalizedStringKey
  var symbol: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if let symbol {
        Image(systemName: symbol).foregroundStyle(.tint).accessibilityHidden(true)
      }
      Text(value)
        .font(.title2.weight(.semibold))
        .monospacedDigit()
        .contentTransition(.numericText())
      Text(label).font(.caption).foregroundStyle(.secondary)
    }
    .card(padding: 14)
    .accessibilityElement(children: .combine)
  }
}

extension FileKind {
  var symbol: String {
    switch self {
    case .image: "photo"
    case .video: "film"
    case .audio: "waveform"
    case .document: "doc.text"
    case .archive: "archivebox"
    case .other: "doc"
    }
  }

  var title: LocalizedStringKey {
    switch self {
    case .image: "Bilder"
    case .video: "Videos"
    case .audio: "Audio"
    case .document: "Dokumente"
    case .archive: "Archive"
    case .other: "Andere"
    }
  }
}
