import Foundation
import GenieMagicCleanCore

// Scans a drive or disk image from the command line and prints what the engine finds.
// Read-only: nothing is written to the source, and nothing is restored.
//
//   genie-scan <disk identifier | volume name | image file> [--quick] [--whole] [--seconds N] [--kinds image,video,…]

// Started by `HelperBlockSource`, this process only serves reads and never gets further.
BlockReaderHelper.runIfRequested()

let arguments = Array(CommandLine.arguments.dropFirst())
guard let target = arguments.first(where: { !$0.hasPrefix("--") }) else {
  print(
    "usage: genie-scan <diskN | volume name | image file> [--quick] [--whole] [--seconds N] [--kinds image,video,…]"
  )
  exit(2)
}
let mode: ScanMode = arguments.contains("--quick") ? .quick : .deep
let scope: ScanScope = arguments.contains("--whole") ? .wholeDrive : .freeSpace
let limit = arguments.firstIndex(of: "--seconds").flatMap { index in
  arguments.indices.contains(index + 1) ? Double(arguments[index + 1]) : nil
}
// "--kinds image,document" limits the search; without it everything is listed.
let kinds: Set<FileKind> =
  arguments.firstIndex(of: "--kinds").flatMap { index in
    arguments.indices.contains(index + 1)
      ? Set(arguments[index + 1].split(separator: ",").compactMap { FileKind(rawValue: String($0)) })
      : nil
  } ?? FileKind.all
guard !kinds.isEmpty else {
  print("--kinds kennt: \(FileKind.allCases.map(\.rawValue).joined(separator: ", "))")
  exit(2)
}

@Sendable func megabytes(_ bytes: UInt64) -> String {
  String(format: "%.1f MB", Double(bytes) / 1_048_576)
}

@Sendable func seconds(since start: Date) -> String {
  String(format: "%.1f", Date().timeIntervalSince(start))
}

let source: any BlockSource
let isImage =
  FileManager.default.fileExists(atPath: target) && !target.hasPrefix("/dev/")
  && !target.hasPrefix("/Volumes/")
if isImage {
  source = try FileBlockSource(url: URL(fileURLWithPath: target))
  print("Quelle: Image \(target), \(megabytes(source.size))")
} else {
  let name = target.replacingOccurrences(of: "/dev/", with: "")
    .replacingOccurrences(of: "/Volumes/", with: "")
  let drives = try DriveInventory.current()
  guard
    let drive = drives.first(where: { drive in
      drive.id == name || drive.displayName == name
        || drive.volumes.contains { $0.id == name || $0.name == name }
    })
  else {
    print("Kein Laufwerk «\(name)». Vorhanden: \(drives.map { "\($0.id) \($0.displayName)" })")
    exit(1)
  }
  print("Quelle: \(drive.id) «\(drive.displayName)», \(megabytes(drive.size)), \(drive.busProtocol)")
  print("Öffne das Rohgerät nur lesend. macOS fragt jetzt nach dem Administrator-Passwort …")
  // Reads go through a helper process, so a drive that stops answering cannot freeze this one.
  let helper = URL(fileURLWithPath: CommandLine.arguments[0])
  source = try RawDevice.open(drive, helper: helper)
}

let started = Date()
let lastPrint = LockedBox(Date.distantPast)
let longestGap = LockedBox(0.0)
let lastReport = LockedBox(Date())
let reports = LockedBox(0)
let collected = LockedBox([FoundFile]())

let scan = Task.detached { () throws -> [FoundFile] in
  try RecoveryScanner(source: source).scan(mode: mode, scope: scope, kinds: kinds) { update in
    let now = Date()
    longestGap.set(max(longestGap.get(), now.timeIntervalSince(lastReport.get())))
    lastReport.set(now)
    reports.set(reports.get() + 1)
    if !update.newFiles.isEmpty { collected.set(collected.get() + update.newFiles) }
    guard now.timeIntervalSince(lastPrint.get()) >= 2 else { return }
    lastPrint.set(now)
    switch update.phase {
    case .directories:
      print(
        "\(seconds(since: started))s  Verzeichnisse: \(update.directoriesRead) Ordner, \(update.filesFound) Dateien"
      )
    case .signatures:
      let elapsed = now.timeIntervalSince(started)
      let rate = elapsed > 0 ? Double(update.bytesScanned) / 1_048_576 / elapsed : 0
      print(
        "\(seconds(since: started))s  Sektoren: \(megabytes(update.bytesScanned)) von \(megabytes(update.totalBytes)), \(update.filesFound) Dateien, \(String(format: "%.1f", rate)) MB/s seit Start"
      )
    }
    fflush(stdout)
  }
}
if let limit {
  Task.detached {
    try? await Task.sleep(for: .seconds(limit))
    scan.cancel()
  }
}

var files: [FoundFile] = []
do {
  files = try await scan.value
  print("\nScan beendet nach \(seconds(since: started)) s")
} catch is CancellationError {
  files = collected.get()
  print("\nNach \(Int(limit ?? 0)) s wie verlangt beendet. Gezeigt wird, was bis dahin gefunden wurde.")
} catch {
  files = collected.get()
  print(
    "\nABGEBROCHEN nach \(seconds(since: started)) s: Das Laufwerk hat nicht mehr geantwortet oder wurde entfernt (\(error)). Gezeigt wird, was bis dahin gefunden wurde."
  )
}

print(
  "Fortschrittsmeldungen: \(reports.get()), längste Pause dazwischen: \(String(format: "%.1f", longestGap.get())) s"
)
print("Gefunden: \(files.count) Dateien, zusammen \(megabytes(files.reduce(0) { $0 + $1.size }))")
for kind in FileKind.allCases {
  let count = files.count { $0.kind == kind }
  if count > 0 { print("  \(kind.folderName): \(count)") }
}
let named = files.count { $0.origin == .directoryEntry }
print("Aus Verzeichniseinträgen (mit Namen): \(named), per Signatur: \(files.count - named)")
print(
  "Rettungschance hoch/mittel/gering: \(files.count { $0.chance == .high })/\(files.count { $0.chance == .medium })/\(files.count { $0.chance == .low })"
)
print(
  "Mit Datum: \(files.count { $0.metadata.bestDate != nil }), mit Ordner: \(files.count { !$0.folder.isEmpty }), verschiedene Ordner: \(Set(files.map(\.folder)).count)"
)
// Names that are not plain text hint at file content misread as directory entries.
let odd = files.count { file in
  file.name.unicodeScalars.contains {
    $0.value < 0x20 || $0.value == 0xFFFD || (0xE000...0xF8FF).contains($0.value)
  }
}
print("Namen mit unlesbaren Zeichen: \(odd)")
// File names can be personal. Show their shape, not the names themselves.
let extensions = Dictionary(grouping: files, by: \.fileExtension).mapValues(\.count)
  .sorted { $0.value > $1.value }.prefix(8).map { "\($0.key.isEmpty ? "ohne" : $0.key): \($0.value)" }
print("Häufigste Endungen: \(extensions.joined(separator: ", "))")

/// A value shared between the progress callback and the main flow.
final class LockedBox<Value>: @unchecked Sendable {
  private var value: Value
  private let lock = NSLock()

  init(_ value: Value) { self.value = value }

  func get() -> Value {
    lock.lock()
    defer { lock.unlock() }
    return value
  }

  func set(_ newValue: Value) {
    lock.lock()
    defer { lock.unlock() }
    value = newValue
  }
}
