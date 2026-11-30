import Foundation
import GenieMagicCleanCore
import Observation

/// Finds what takes up space and moves chosen items to the Trash.
@Observable
final class CleanupModel {
  enum Mode: String, CaseIterable, Identifiable {
    case caches, largeFiles, duplicates
    var id: String { rawValue }
  }

  var mode = Mode.caches
  var folder = FileManager.default.homeDirectoryForCurrentUser
  var items: [CleanupItem] = []
  var groups: [DuplicateGroup] = []
  var checked: Set<URL> = []
  var isScanning = false
  var hasScanned = false
  var freed: UInt64 = 0
  var errorMessage: String?

  private var task: Task<Void, Never>?

  var checkedSize: UInt64 {
    let sizes = Dictionary(
      items.map { ($0.url, $0.size) } + groups.flatMap { group in group.files.map { ($0, group.size) } },
      uniquingKeysWith: { first, _ in first })
    return checked.reduce(0) { $0 + (sizes[$1] ?? 0) }
  }

  func scan() {
    let mode = mode
    let folder = folder
    isScanning = true
    items = []
    groups = []
    checked = []
    errorMessage = nil

    task = Task {
      defer {
        isScanning = false
        hasScanned = true
      }
      do {
        switch mode {
        case .caches:
          items = try await Background.run { try CleanupScanner.caches() }
        case .largeFiles:
          items = try await Background.run { try CleanupScanner.largeFiles(in: folder) }
        case .duplicates:
          groups = try await Background.run { try CleanupScanner.duplicates(in: folder) }
        }
      } catch is CancellationError {
      } catch {
        errorMessage = String(localized: "Der Ordner konnte nicht durchsucht werden.")
      }
    }
  }

  func cancel() {
    task?.cancel()
  }

  func toggle(_ url: URL) {
    if checked.contains(url) { checked.remove(url) } else { checked.insert(url) }
  }

  /// Ticks every copy except the first of each group, so one always stays.
  func checkSurplusDuplicates() {
    checked = Set(groups.flatMap { $0.files.dropFirst() })
  }

  func moveCheckedToTrash() {
    let urls = checked
    let sizeBefore = checkedSize
    var failed = 0
    for url in urls {
      do {
        try CleanupScanner.moveToTrash(url)
        checked.remove(url)
      } catch {
        failed += 1
      }
    }
    freed += sizeBefore - checkedSize
    items.removeAll { urls.contains($0.url) && !checked.contains($0.url) }
    groups = groups.compactMap { group in
      let remaining = group.files.filter { !urls.contains($0) || checked.contains($0) }
      return remaining.count > 1
        ? DuplicateGroup(sha256: group.sha256, size: group.size, files: remaining) : nil
    }
    errorMessage =
      failed == 0
      ? nil
      : String(
        localized:
          "\(failed) Objekte konnten nicht in den Papierkorb gelegt werden. Für geschützte Ordner braucht Genie MagicClean Festplattenvollzugriff."
      )
  }
}
