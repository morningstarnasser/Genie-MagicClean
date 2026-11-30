import GenieMagicCleanCore
import SwiftUI
import UniformTypeIdentifiers

/// The list of drives and disk images to pick a source from.
struct TargetPicker: View {
  @Environment(AppModel.self) private var model
  @Binding var selection: ScanTarget?
  @State private var isImporting = false

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let error = model.driveError {
        Notice(level: .error, text: LocalizedStringKey(error))
      }
      if model.drivesAreSlow {
        Notice(
          level: .warning,
          text:
            "macOS antwortet beim Abfragen der Laufwerke nicht. Meist blockiert ein angeschlossener Datenträger das System. Zieh ihn ab und steck ihn neu ein."
        )
        .accessibilityIdentifier("drives-slow")
      } else if model.isLoadingDrives, model.drives.isEmpty {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Laufwerke werden gelesen …").foregroundStyle(.secondary)
        }
      }
      ForEach(model.targets) { target in
        TargetRow(target: target, isSelected: selection?.id == target.id) {
          selection = target
        }
      }
      Button("Disk-Image öffnen …", systemImage: "plus") { isImporting = true }
        .buttonStyle(.link)
        .padding(.top, 2)
        .accessibilityIdentifier("open-image")
    }
    .fileImporter(isPresented: $isImporting, allowedContentTypes: [.diskImage, .data]) { result in
      guard case .success(let url) = result else { return }
      model.addImage(url)
      selection = .image(url)
    }
    .onChange(of: model.targets) { _, targets in
      // A drive that was unplugged can no longer be the selection.
      if let current = selection, !targets.contains(where: { $0.id == current.id }) {
        selection = nil
      }
    }
  }
}

private struct TargetRow: View {
  let target: ScanTarget
  let isSelected: Bool
  let select: () -> Void

  var body: some View {
    Button(action: select) {
      HStack(spacing: 14) {
        Image(systemName: target.symbol)
          .font(.title)
          .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
          .frame(width: 40)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 5) {
          HStack(spacing: 8) {
            Text(target.title).font(.headline).lineLimit(1)
            badge
          }
          Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
          if let fraction = usedFraction { UsageBar(fraction: fraction) }
        }
        Spacer(minLength: 0)
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
          .font(.title3)
          .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
          .accessibilityHidden(true)
      }
      .padding(14)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color(nsColor: .controlBackgroundColor), in: .rect(cornerRadius: 12))
      .overlay {
        RoundedRectangle(cornerRadius: 12)
          .strokeBorder(
            isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator.opacity(0.6)),
            lineWidth: isSelected ? 2 : 1)
      }
      .contentShape(.rect(cornerRadius: 12))
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("target-\(target.id)")
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  @ViewBuilder private var badge: some View {
    switch target {
    case .image: Badge(text: "Image-Datei", color: .accentColor)
    case .drive(let drive):
      if drive.isDiskImage {
        Badge(text: "Disk-Image", color: .accentColor)
      } else if drive.isFixedInternal {
        Badge(text: "Intern")
      } else if drive.isRemovable {
        Badge(text: "Wechselmedium", color: .accentColor)
      } else {
        Badge(text: "Extern", color: .accentColor)
      }
    }
  }

  private var detail: String {
    switch target {
    case .image(let url):
      "\(target.size.byteCount) · \(url.deletingLastPathComponent().path)"
    case .drive(let drive):
      [
        drive.size.byteCount,
        drive.volumes.first?.fileSystem,
        drive.mediaName.isEmpty ? nil : drive.mediaName,
      ]
      .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
  }

  private var usedFraction: Double? {
    guard case .drive(let drive) = target, let free = drive.freeSpace, drive.size > 0 else { return nil }
    return 1 - Double(min(free, drive.size)) / Double(drive.size)
  }
}
