import Foundation
import MagicCleanCore
import Observation

/// Drives the recovery flow: choose a source, scan, pick files, restore.
@Observable
final class RecoveryModel {
  enum Phase { case setup, scanning, results, recovering, finished }

  var phase = Phase.setup
  var target: ScanTarget?
  var mode = ScanMode.deep
  var scope = ScanScope.freeSpace
  var files: [FoundFile] = []
  var checked: Set<FoundFile.ID> = []
  var progress = 0.0
  /// Bytes read so far and bytes this scan has to read in total.
  var bytesScanned: UInt64 = 0
  var bytesToScan: UInt64 = 0
  private var scanStarted = Date.now
  private var scanElapsed: TimeInterval = 0
  var recoveredCount = 0
  var recoverTotal = 0
  var recovered: [RecoveredItem] = []
  var destination: URL?
  var errorMessage: String?
  var kindFilter: FileKind?
  var yearFilter: Int?
  var searchText = ""
  var sortOrder = [KeyPathComparator(\FoundFile.name, comparator: .localizedStandard)]
  var layout = RecoveryLayout.byKindAndDate

  private var source: (any BlockSource)?
  private var task: Task<Void, Never>?

  var visibleFiles: [FoundFile] {
    files.filter { file in
      (kindFilter == nil || file.kind == kindFilter)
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

  var checkedFiles: [FoundFile] { files.filter { checked.contains($0.id) } }

  var checkedSize: UInt64 { checkedFiles.reduce(0) { $0 + $1.size } }

  func count(of kind: FileKind) -> Int { files.count { $0.kind == kind } }

  func startScan() {
    guard let target else { return }
    let mode = mode
    let scope = scope
    phase = .scanning
    bytesScanned = 0
    bytesToScan = 0
    files = []
    checked = []
    progress = 0
    errorMessage = nil
    kindFilter = nil
    yearFilter = nil
    searchText = ""

    task = Task {
      do {
        let source = try await Background.run { try target.open() }
        self.source = source
        let (updates, continuation) = AsyncStream.makeStream(of: ScanProgress.self)
        async let result = Background.run {
          defer { continuation.finish() }
          return try RecoveryScanner(source: source).scan(mode: mode, scope: scope) {
            continuation.yield($0)
          }
        }
        scanStarted = .now
        for await update in updates {
          files += update.newFiles
          progress = update.fraction
          bytesScanned = update.bytesScanned
          bytesToScan = update.totalBytes
          scanElapsed = Date.now.timeIntervalSince(scanStarted)
        }
        files = try await result
        phase = .results
      } catch is CancellationError {
        phase = .setup
      } catch RawDeviceError.authorizationDenied {
        fail("Ohne Administrator-Passwort kann das Laufwerk nicht gelesen werden.")
      } catch {
        fail("Das Laufwerk konnte nicht gelesen werden.")
      }
    }
  }

  func cancel() {
    task?.cancel()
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

  /// Copies one file to a temporary folder for Quick Look.
  func previewURL(for file: FoundFile) async -> URL? {
    guard let source, file.size <= 256 << 20 else { return nil }
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("MagicClean-Vorschau-\(UUID().uuidString)")
    let items = try? await Background.run {
      try RecoveryWriter(source: source).recover(
        [file], to: folder, sourceDrive: nil, layout: .flat, writeReport: false)
    }
    return items?.first?.url
  }

  func reset() {
    task?.cancel()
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
