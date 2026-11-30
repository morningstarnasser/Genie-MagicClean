import Foundation
import GenieMagicCleanCore
import Observation

/// Drives the recovery flow: choose a source, scan, pick files, restore.
@Observable
final class RecoveryModel {
  enum Phase { case setup, scanning, results, recovering, finished }

  var phase = Phase.setup
  var target: ScanTarget?
  var mode = ScanMode.deep
  var scope = ScanScope.freeSpace
  /// What to look for. Chosen before the scan; other kinds are neither checked nor listed.
  var kinds = FileKind.all
  var files: [FoundFile] = []
  var checked: Set<FoundFile.ID> = []
  var progress = 0.0
  /// Bytes read so far and bytes this scan has to read in total.
  var bytesScanned: UInt64 = 0
  var bytesToScan: UInt64 = 0
  /// Folders read so far, while the file system is still being walked.
  var directoriesRead = 0
  private var scanStarted = Date.now
  /// Counts scans, so results of an abandoned one can be told apart and dropped.
  private var scanGeneration = 0
  /// When the running scan last reported anything. A long gap means the drive is not answering.
  var lastProgress = Date.now
  private var scanElapsed: TimeInterval = 0
  var recoveredCount = 0
  var recoverTotal = 0
  var recovered: [RecoveredItem] = []
  var destination: URL?
  var errorMessage: String?
  var kindFilter: FileKind?
  var yearFilter: Int?
  var searchText = ""
  /// Which original folder the list is narrowed to. `nil` shows everything.
  var folderFilter: FolderFilter? = .all
  /// The last scan was stopped before it reached the end.
  var scanStoppedEarly = false
  var sortOrder = [KeyPathComparator(\FoundFile.name, comparator: .localizedStandard)]
  var layout = RecoveryLayout.byKindAndDate

  /// What the inspector shows for the highlighted file.
  enum Preview: Equatable {
    case none, loading, tooLarge, failed
    case ready(URL)
  }

  var preview = Preview.none
  private var previewedFile: FoundFile.ID?
  private var previewTask: Task<Void, Never>?
  private var previewFolder: URL?
  /// Files up to this size are previewed as soon as they are highlighted.
  static let automaticPreviewLimit: UInt64 = 64 << 20

  private var source: (any BlockSource)?
  private var task: Task<Void, Never>?

  var visibleFiles: [FoundFile] {
    files.filter { file in
      (kindFilter == nil || file.kind == kindFilter)
        && matchesFolder(file)
        && (yearFilter == nil || file.year == yearFilter)
        && (searchText.isEmpty || file.name.localizedStandardContains(searchText))
    }
    .sorted(using: sortOrder)
  }

  /// Years that found files date from, newest first.
  var years: [Int] { Set(files.compactMap(\.year)).sorted(by: >) }

  /// How many restored files landed in each category.
  var recoveredByKind: [(kind: FileKind, count: Int)] {
    FileKind.allCases.compactMap { kind in
      let count = recovered.count { $0.file.kind == kind }
      return count > 0 ? (kind, count) : nil
    }
  }

  /// Average read speed of the running scan in bytes per second, once it is measurable.
  var scanRate: Double? {
    scanElapsed >= 2 && bytesScanned > 0 ? Double(bytesScanned) / scanElapsed : nil
  }

  /// Estimated seconds until the running scan finishes.
  var scanTimeRemaining: TimeInterval? {
    guard let rate = scanRate, rate > 0, bytesToScan > bytesScanned else { return nil }
    return Double(bytesToScan - bytesScanned) / rate
  }

  /// "12 GB von 128 GB · 19,9 MB/s · noch etwa 1 Std. 32 Min."
  var scanSummary: String {
    // Before sectors are read there is no byte count yet, only the directory walk.
    guard bytesToScan > 0 else {
      return String(localized: "Lese Dateisystem · \(directoriesRead) Ordner geprüft")
    }
    var parts = ["\(bytesScanned.byteCount) von \(bytesToScan.byteCount)"]
    if let rate = scanRate { parts.append("\(UInt64(rate).byteCount)/s") }
    if let remaining = scanTimeRemaining {
      let duration = Duration.seconds(max(60, remaining))
        .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
      parts.append(String(localized: "noch etwa \(duration)"))
    }
    return parts.joined(separator: " · ")
  }

  /// Original folders of the found files, as a tree with file counts.
  var folderTree: [FolderNode] { FolderNode.tree(from: files.map(\.folder)) }

  /// Files found by signature have no folder; directory entries in the root have none either.
  var filesWithoutFolder: Int { files.count { $0.folder.isEmpty } }

  private func matchesFolder(_ file: FoundFile) -> Bool {
    switch folderFilter ?? .all {
    case .all: true
    case .none: file.folder.isEmpty
    case .path(let path): file.folder.hasPrefix(path)
    }
  }

  var checkedFiles: [FoundFile] { files.filter { checked.contains($0.id) } }

  var checkedSize: UInt64 { checkedFiles.reduce(0) { $0 + $1.size } }

  func count(of kind: FileKind) -> Int { files.count { $0.kind == kind } }

  var searchesEverything: Bool { kinds == FileKind.all }

  /// The kinds being searched, in display order.
  var searchedKinds: [FileKind] { FileKind.allCases.filter(kinds.contains) }

  func searchEverything() { kinds = FileKind.all }

  /// A click on a category. From "everything" it narrows to that one category, which is what
  /// "only pictures" means; after that categories are added and removed one by one.
  func toggleSearch(for kind: FileKind) {
    if searchesEverything {
      kinds = [kind]
    } else if kinds.contains(kind) {
      kinds.remove(kind)
      // Searching for nothing makes no sense. Removing the last one means everything again.
      if kinds.isEmpty { kinds = FileKind.all }
    } else {
      kinds.insert(kind)
    }
  }

  func startScan() {
    guard let target else { return }
    let mode = mode
    let scope = scope
    let kinds = kinds
    phase = .scanning
    bytesScanned = 0
    bytesToScan = 0
    directoriesRead = 0
    files = []
    checked = []
    progress = 0
    errorMessage = nil
    scanStoppedEarly = false
    folderFilter = .all
    kindFilter = nil
    yearFilter = nil
    searchText = ""

    scanGeneration += 1
    let generation = scanGeneration
    lastProgress = .now

    task = Task {
      do {
        let source = try await Background.run { try target.open() }
        guard generation == scanGeneration else { return }
        self.source = source
        let (updates, continuation) = AsyncStream.makeStream(of: ScanProgress.self)
        async let result = Background.run {
          defer { continuation.finish() }
          return try RecoveryScanner(source: source).scan(mode: mode, scope: scope, kinds: kinds) {
            continuation.yield($0)
          }
        }
        scanStarted = .now
        for await update in updates {
          guard generation == scanGeneration else { break }
          files += update.newFiles
          progress = update.fraction
          bytesScanned = update.bytesScanned
          bytesToScan = update.totalBytes
          directoriesRead = max(directoriesRead, update.directoriesRead)
          scanElapsed = Date.now.timeIntervalSince(scanStarted)
          lastProgress = .now
        }
        let found = try await result
        guard generation == scanGeneration else { return }
        files = found
        phase = .results
      } catch is CancellationError {
        // `cancel()` has already put the interface in its final state.
      } catch RawDeviceError.authorizationDenied {
        guard generation == scanGeneration else { return }
        fail("Ohne Administrator-Passwort kann das Laufwerk nicht gelesen werden.")
      } catch {
        guard generation == scanGeneration else { return }
        guard !files.isEmpty else {
          fail("Das Laufwerk konnte nicht gelesen werden.")
          return
        }
        // The drive failed or was pulled mid-scan. What was found until then stays.
        scanStoppedEarly = true
        phase = .results
        errorMessage = String(
          localized:
            "Das Laufwerk hat nicht mehr geantwortet oder wurde entfernt. Gezeigt wird, was bis dahin gefunden wurde. Wiederherstellen geht erst, wenn das Laufwerk wieder lesbar ist."
        )
      }
    }
  }

  /// Ends the running scan at once and keeps what was found.
  ///
  /// A read from a failing drive can block for minutes and cannot be interrupted. The
  /// interface does not wait for it: the scan is declared over here, and whatever the
  /// abandoned read delivers later is ignored.
  func cancel() {
    task?.cancel()
    guard phase == .scanning else { return }
    scanGeneration += 1
    scanStoppedEarly = !files.isEmpty
    phase = files.isEmpty ? .setup : .results
  }

  func toggle(_ id: FoundFile.ID) {
    if checked.contains(id) { checked.remove(id) } else { checked.insert(id) }
  }

  func checkVisible(_ on: Bool) {
    let ids = visibleFiles.map(\.id)
    if on { checked.formUnion(ids) } else { checked.subtract(ids) }
  }

  func recover(to directory: URL) {
    guard let source else { return }
    let chosen = checkedFiles
    guard !chosen.isEmpty else { return }
    let driveIdentifier = target?.driveIdentifier
    let layout = layout
    phase = .recovering
    recoveredCount = 0
    recoverTotal = chosen.count
    errorMessage = nil

    task = Task {
      do {
        let (updates, continuation) = AsyncStream.makeStream(of: Int.self)
        async let result = Background.run {
          defer { continuation.finish() }
          return try RecoveryWriter(source: source).recover(
            chosen, to: directory, sourceDrive: driveIdentifier, layout: layout
          ) { done, _ in continuation.yield(done) }
        }
        for await done in updates { recoveredCount = done }
        recovered = try await result
        destination = directory
        phase = .finished
      } catch RecoveryError.destinationOnSource {
        phase = .results
        errorMessage = String(
          localized:
            "Der Zielordner liegt auf dem Laufwerk, das gerettet wird. Wähle einen Ordner auf einem anderen Laufwerk, sonst werden die Daten überschrieben."
        )
      } catch is CancellationError {
        phase = .results
      } catch {
        phase = .results
        errorMessage = String(localized: "Die Dateien konnten nicht in den Zielordner geschrieben werden.")
      }
    }
  }

  /// Shows a preview of `file` in the inspector, or clears it for `nil`.
  ///
  /// The file is copied off the source into a temporary folder first. Large files are only
  /// fetched on request, because that can take minutes on a slow card.
  func showPreview(for file: FoundFile?, evenIfLarge: Bool = false) {
    previewTask?.cancel()
    previewedFile = file?.id
    guard let file, let source else {
      preview = .none
      return
    }
    guard evenIfLarge || file.size <= Self.automaticPreviewLimit else {
      preview = .tooLarge
      return
    }
    preview = .loading

    previewTask = Task {
      // Arrowing through the list should not start a copy for every row passed.
      try? await Task.sleep(for: .milliseconds(200))
      guard !Task.isCancelled else { return }
      // UI tests name the folder, so they can read back exactly what is being shown.
      let base =
        UserDefaults.standard.string(forKey: "uiTestPreviewDir").map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.temporaryDirectory
      let folder = base.appendingPathComponent("Genie-MagicClean-Vorschau-\(UUID().uuidString)")
      let items = try? await Background.run {
        try RecoveryWriter(source: source).recover(
          [file], to: folder, sourceDrive: nil, layout: .flat, writeReport: false)
      }
      guard !Task.isCancelled, previewedFile == file.id else {
        try? FileManager.default.removeItem(at: folder)
        return
      }
      if let previous = previewFolder { try? FileManager.default.removeItem(at: previous) }
      previewFolder = folder
      preview = items?.first.map { .ready($0.url) } ?? .failed
    }
  }

  func reset() {
    task?.cancel()
    scanGeneration += 1
    showPreview(for: nil)
    if let folder = previewFolder { try? FileManager.default.removeItem(at: folder) }
    previewFolder = nil
    phase = .setup
    files = []
    checked = []
    recovered = []
    source = nil
    errorMessage = nil
  }

  private func fail(_ message: String.LocalizationValue) {
    errorMessage = String(localized: message)
    phase = .setup
  }
}

extension FoundFile {
  /// Year of the file's best known date.
  var year: Int? {
    metadata.bestDate.map { Calendar.current.component(.year, from: $0) }
  }

  /// Sort key for the date column; undated files sort first.
  var sortDate: Date { metadata.bestDate ?? .distantPast }

  /// Sort key for the type column.
  var typeLabel: String { fileExtension.uppercased() }
}
