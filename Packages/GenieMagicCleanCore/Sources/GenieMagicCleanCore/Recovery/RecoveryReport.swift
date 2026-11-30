import Foundation

/// Writes a record of a recovery run next to the restored files: a CSV for spreadsheets and
/// an HTML page for reading.
public enum RecoveryReport {
  public static let csvName = "Genie-MagicClean-Bericht.csv"
  public static let htmlName = "Genie-MagicClean-Bericht.html"

  static let columns = [
    "Datei", "Kategorie", "Typ", "Grösse (Bytes)", "Datum", "Aufnahme-/Inhaltsdatum", "Geändert",
    "Erstellt", "Ursprünglicher Ordner", "Fundart", "Rettungschance", "Abmessungen", "Kamera",
    "Aufnahmeort", "Titel", "Dauer", "Position auf Datenträger", "SHA-256", "Gespeichert unter",
  ]

  static func write(_ items: [RecoveredItem], to directory: URL, source: String) throws {
    let rows = items.map { row(for: $0, relativeTo: directory) }

    // Semicolons and a byte order mark: opens correctly in Excel and Numbers with umlauts.
    let csv = ([columns] + rows).map { $0.map(csvField).joined(separator: ";") }.joined(separator: "\r\n")
    try Data(("\u{FEFF}" + csv + "\r\n").utf8).write(to: directory.appendingPathComponent(csvName))
    try Data(html(items: items, rows: rows, source: source).utf8)
      .write(to: directory.appendingPathComponent(htmlName))
  }

  private static func row(for item: RecoveredItem, relativeTo directory: URL) -> [String] {
    let file = item.file
    let metadata = file.metadata
    let base = directory.standardizedFileURL.path
    let path = item.url.standardizedFileURL.path
    return [
      item.url.lastPathComponent,
      file.kind.folderName,
      file.fileExtension.uppercased(),
      String(file.size),
      stamp(metadata.bestDate),
      stamp(metadata.contentDate),
      stamp(metadata.modified),
      stamp(metadata.created),
      file.folder,
      file.origin == .directoryEntry ? "Verzeichniseintrag" : "Signatur",
      chance(file.chance),
      metadata.dimensions ?? "",
      metadata.camera ?? "",
      metadata.location ?? "",
      metadata.title ?? "",
      metadata.duration.map(duration) ?? "",
      String(file.offset),
      item.sha256,
      path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : path,
    ]
  }

  private static func chance(_ chance: RecoveryChance) -> String {
    switch chance {
    case .high: "Hoch"
    case .medium: "Mittel"
    case .low: "Gering"
    }
  }

  static func duration(_ seconds: Double) -> String {
    let total = Int(seconds.rounded())
    return total >= 3600
      ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
      : String(format: "%d:%02d", total / 60, total % 60)
  }

  private static func stamp(_ date: Date?) -> String {
    guard let date else { return "" }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return formatter.string(from: date)
  }

  private static func csvField(_ value: String) -> String {
    guard value.contains(where: { ";\"\r\n".contains($0) }) else { return value }
    return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
  }

  private static func escape(_ value: String) -> String {
    value.replacingOccurrences(of: "&", with: "&amp;")
      .replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;")
      .replacingOccurrences(of: "\"", with: "&quot;")
  }

  private static func html(items: [RecoveredItem], rows: [[String]], source: String) -> String {
    let totalBytes = items.reduce(UInt64(0)) { $0 + $1.file.size }
    let byKind = Dictionary(grouping: items, by: \.file.kind)
    let summary = FileKind.allCases.compactMap { kind -> String? in
      guard let group = byKind[kind] else { return nil }
      let bytes = group.reduce(UInt64(0)) { $0 + $1.file.size }
      return "<li><strong>\(escape(kind.folderName))</strong>: \(group.count) Dateien, \(size(bytes))</li>"
    }
    let header = columns.map { "<th>\(escape($0))</th>" }.joined()
    let body = rows.map { row in
      "<tr>" + row.map { "<td>\(escape($0))</td>" }.joined() + "</tr>"
    }.joined(separator: "\n")

    return """
      <!doctype html>
      <html lang="de">
      <head>
      <meta charset="utf-8">
      <title>Genie MagicClean – Wiederherstellungsbericht</title>
      <style>
        :root { color-scheme: light dark; }
        body { font: 14px/1.5 -apple-system, system-ui, sans-serif; margin: 32px; }
        h1 { font-size: 24px; margin: 0 0 4px; }
        .meta { color: gray; margin: 0 0 20px; }
        ul { padding-left: 20px; }
        .scroll { overflow-x: auto; }
        table { border-collapse: collapse; font-size: 12px; white-space: nowrap; }
        th, td { text-align: left; padding: 5px 10px; border-bottom: 1px solid color-mix(in srgb, gray 30%, transparent); }
        th { position: sticky; top: 0; background: Canvas; }
        td:nth-child(18) { font-family: ui-monospace, monospace; }
      </style>
      </head>
      <body>
      <h1>Wiederherstellungsbericht</h1>
      <p class="meta">\(escape(stamp(Date()))) · Quelle: \(escape(source)) · \(items.count) Dateien, \(size(totalBytes))</p>
      <ul>
      \(summary.joined(separator: "\n"))
      </ul>
      <div class="scroll">
      <table>
      <thead><tr>\(header)</tr></thead>
      <tbody>
      \(body)
      </tbody>
      </table>
      </div>
      </body>
      </html>

      """
  }

  private static func size(_ bytes: UInt64) -> String {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    return formatter.string(fromByteCount: Int64(clamping: bytes))
  }
}
