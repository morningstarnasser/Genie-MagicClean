import Foundation
import Testing

@testable import GenieMagicCleanCore

@Suite struct MetadataTests {
  /// Places a file at a sector boundary inside zero padding, as a carver would meet it.
  private func source(holding url: URL) throws -> MemoryBlockSource {
    let content = [UInt8](try Data(contentsOf: url))
    var bytes = [UInt8](repeating: 0, count: 4096)
    bytes += content
    bytes += [UInt8](repeating: 0, count: 8192 - content.count % 512)
    return MemoryBlockSource(bytes: bytes)
  }

  private func year(_ date: Date?) -> Int? {
    date.map { Calendar(identifier: .gregorian).component(.year, from: $0) }
  }

  @Test func `reads capture time, camera, position and size from a photo`() throws {
    let scratch = try Scratch()
    let photo = scratch.file("foto.jpg")
    try Fixtures.photoWithEXIF(to: photo)

    let found = try #require(try RecoveryScanner(source: source(holding: photo)).scan(mode: .deep).first)

    #expect(year(found.metadata.contentDate) == 2019)
    #expect(found.metadata.camera == "Canon EOS R5")
    #expect(found.metadata.dimensions == "320 × 240")
    #expect(found.metadata.location == "47.37690, 8.54170")
    #expect(found.metadata.bestDate == found.metadata.contentDate)
  }

  @Test func `reads title and creation date from a PDF`() throws {
    let scratch = try Scratch()
    let pdf = scratch.file("vertrag.pdf")
    try Fixtures.titledPDF(to: pdf, title: "Mietvertrag 2024")

    let found = try #require(try RecoveryScanner(source: source(holding: pdf)).scan(mode: .deep).first)

    #expect(found.metadata.title == "Mietvertrag 2024")
    #expect(year(found.metadata.contentDate) == year(Date()))
  }

  @Test func `reads the duration of audio`() throws {
    let scratch = try Scratch()
    let files = try Fixtures.writeAll(to: scratch.url)

    let wave = try #require(
      try RecoveryScanner(source: source(holding: files["aufnahme.wav"]!)).scan(mode: .deep).first)
    let aac = try #require(
      try RecoveryScanner(source: source(holding: files["lied.m4a"]!)).scan(mode: .deep).first)

    #expect(abs((wave.metadata.duration ?? 0) - 2) < 0.05)
    #expect(abs((aac.metadata.duration ?? 0) - 2) < 0.2)
    #expect(year(aac.metadata.contentDate) == year(Date()))
  }

  @Test func `decodes packed FAT timestamps`() throws {
    // 14 July 2019, 10:30:08 in local time.
    let date = try #require(DOSTime.date(date: (39 << 9) | (7 << 5) | 14, time: (10 << 11) | (30 << 5) | 4))
    let parts = Calendar(identifier: .gregorian).dateComponents(
      [.year, .month, .day, .hour, .minute, .second], from: date)
    #expect(
      [parts.year, parts.month, parts.day, parts.hour, parts.minute, parts.second] == [
        2019, 7, 14, 10, 30, 8,
      ])

    #expect(DOSTime.date(date: 0, time: 0) == nil)
    #expect(DOSTime.date(date: (39 << 9) | (13 << 5) | 1, time: 0) == nil)
    #expect(DOSTime.quarterHours(fromExFAT: 0x84) == 4)
    #expect(DOSTime.quarterHours(fromExFAT: 0xFC) == -4)
    #expect(DOSTime.quarterHours(fromExFAT: 0x04) == nil)
  }
}

@Suite struct RecoveryLayoutTests {
  private func restored(layout: RecoveryLayout) throws -> (Scratch, [RecoveredItem], URL) {
    let scratch = try Scratch()
    let photo = scratch.file("quelle.jpg")
    try Fixtures.photoWithEXIF(to: photo)
    let content = [UInt8](try Data(contentsOf: photo))
    let source = MemoryBlockSource(bytes: content + [UInt8](repeating: 0, count: 4096))
    let found = try RecoveryScanner(source: source).scan(mode: .deep)
    let output = scratch.file("gerettet")
    let items = try RecoveryWriter(source: source).recover(
      found, to: output, sourceDrive: nil, layout: layout)
    return (scratch, items, output)
  }

  @Test func `sorts restored files by category, year and month`() throws {
    let (scratch, items, output) = try restored(layout: .byKindAndDate)
    _ = scratch
    let item = try #require(items.first)

    #expect(item.url.path == output.appendingPathComponent("Bilder/2019/2019-07/Bild_0001.jpg").path)
    #expect(FileManager.default.fileExists(atPath: item.url.path))
  }

  @Test func `gives a restored file its original date back`() throws {
    let (scratch, items, _) = try restored(layout: .byKindAndDate)
    _ = scratch
    let item = try #require(items.first)

    let attributes = try FileManager.default.attributesOfItem(atPath: item.url.path)
    let modified = try #require(attributes[.modificationDate] as? Date)
    #expect(modified == item.file.metadata.contentDate)
    #expect(Calendar(identifier: .gregorian).component(.year, from: modified) == 2019)
  }

  @Test(arguments: [(RecoveryLayout.byKind, "Bilder/Bild_0001.jpg"), (.flat, "Bild_0001.jpg")])
  func `supports simpler layouts`(layout: RecoveryLayout, path: String) throws {
    let (scratch, items, output) = try restored(layout: layout)
    _ = scratch
    #expect(items.first?.url.path == output.appendingPathComponent(path).path)
  }

  @Test func `files without any date go into their own folder`() {
    let file = FoundFile(
      id: 0, name: "x.png", folder: "", offset: 0, size: 1, origin: .signature, chance: .high)
    #expect(RecoveryWriter.subfolder(for: file, layout: .byKindAndDate) == "Bilder/Ohne Datum")
  }

  @Test func `writes a CSV and an HTML report with every detail`() throws {
    let (scratch, items, output) = try restored(layout: .byKindAndDate)
    _ = scratch
    let item = try #require(items.first)

    let data = try Data(contentsOf: output.appendingPathComponent(RecoveryReport.csvName))
    #expect(data.prefix(3) == Data([0xEF, 0xBB, 0xBF]))
    let lines = String(decoding: data.dropFirst(3), as: UTF8.self).split(separator: "\r\n")
    #expect(lines.count == 2)
    let header = lines[0].split(separator: ";", omittingEmptySubsequences: false).map(String.init)
    let row = lines[1].split(separator: ";", omittingEmptySubsequences: false).map(String.init)
    #expect(header == RecoveryReport.columns)
    #expect(row.count == header.count)
    let value = Dictionary(uniqueKeysWithValues: zip(header, row))

    #expect(value["Datei"] == "Bild_0001.jpg")
    #expect(value["Kategorie"] == "Bilder")
    #expect(value["Typ"] == "JPG")
    #expect(value["Aufnahme-/Inhaltsdatum"] == "2019-07-14 10:30:00")
    #expect(value["Kamera"] == "Canon EOS R5")
    #expect(value["Abmessungen"] == "320 × 240")
    #expect(value["Fundart"] == "Signatur")
    #expect(value["Gespeichert unter"] == "Bilder/2019/2019-07/Bild_0001.jpg")
    #expect(value["SHA-256"] == item.sha256)
    #expect(value["SHA-256"] == (try FileHash.sha256(of: item.url)))

    let html = try String(contentsOf: output.appendingPathComponent(RecoveryReport.htmlName), encoding: .utf8)
    #expect(html.contains("Canon EOS R5"))
    #expect(html.contains(item.sha256))
    #expect(html.contains("<strong>Bilder</strong>: 1 Dateien"))
  }

  @Test func `escapes separators in report fields`() throws {
    let scratch = try Scratch()
    let source = MemoryBlockSource(bytes: [UInt8](repeating: 7, count: 2048))
    let file = FoundFile(
      id: 0, name: "a;b \"c\".txt", folder: "Ordner; mit <Zeichen>", offset: 0, size: 100,
      origin: .directoryEntry, chance: .medium)
    let output = scratch.file("out")
    _ = try RecoveryWriter(source: source).recover([file], to: output, sourceDrive: nil)

    let csv = try String(contentsOf: output.appendingPathComponent(RecoveryReport.csvName), encoding: .utf8)
    #expect(csv.contains("\"a;b \"\"c\"\".txt\""))
    let html = try String(contentsOf: output.appendingPathComponent(RecoveryReport.htmlName), encoding: .utf8)
    #expect(html.contains("Ordner; mit &lt;Zeichen&gt;"))
    #expect(!html.contains("<Zeichen>"))
  }
}
