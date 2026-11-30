import Foundation

/// What a directory walk has seen so far, and how it reports progress.
struct WalkState {
  var visited: Set<UInt64> = []
  var found: [DeletedEntry] = []
  var directories = 0
  /// Called every few directories with the number of directories read and entries found.
  var report: (_ directories: Int, _ entries: Int) -> Void = { _, _ in }

  /// Counts one directory. Returns `false` when the scan was cancelled.
  mutating func enterDirectory() -> Bool {
    directories += 1
    if directories % 16 == 0 { report(directories, found.count) }
    return !Task.isCancelled
  }
}

/// A deleted file as a directory entry describes it.
struct DeletedEntry {
  let name: String
  let folder: String
  let offset: UInt64
  let size: UInt64
  var created: Date?
  var modified: Date?

  /// Lowercased, empty when the name has none. Matches `FoundFile.fileExtension`.
  var fileExtension: String {
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
    return String(name[name.index(after: dot)...]).lowercased()
  }
}

/// Finds where file systems start on a source: at offset zero, or inside MBR/GPT partitions.
enum VolumeLocator {
  static func volumeOffsets(in source: any BlockSource) -> [UInt64] {
    guard let sector = try? source.read(offset: 0, length: 512), sector.count == 512 else {
      return []
    }
    if isBootSector(sector) { return [0] }
    guard sector[510] == 0x55, sector[511] == 0xAA else { return [] }

    var offsets: [UInt64] = []
    for index in 0..<4 {
      let entry = 446 + index * 16
      let type = sector[entry + 4]
      let start = sector.le32(entry + 8) * 512
      if type == 0xEE { return guidPartitionOffsets(in: source) }
      if type != 0, start > 0, start < source.size { offsets.append(start) }
    }
    return offsets
  }

  private static func guidPartitionOffsets(in source: any BlockSource) -> [UInt64] {
    guard let header = try? source.read(offset: 512, length: 92), header.count == 92,
      header.hasPrefix("EFI PART")
    else { return [] }
    let table = header.le64(72) * 512
    let count = Int(min(header.le32(80), 256))
    let entrySize = Int(header.le32(84))
    guard entrySize >= 56, entrySize <= 4096,
      let entries = try? source.read(offset: table, length: count * entrySize)
    else { return [] }
    var offsets: [UInt64] = []
    for index in 0..<entries.count / entrySize {
      let base = index * entrySize
      guard entries[base..<base + 16].contains(where: { $0 != 0 }) else { continue }
      let start = entries.le64(base + 32) * 512
      if start > 0, start < source.size { offsets.append(start) }
    }
    return offsets
  }

  static func isBootSector(_ sector: [UInt8]) -> Bool {
    guard sector.count >= 512, sector[510] == 0x55, sector[511] == 0xAA else { return false }
    if sector.hasPrefix("EXFAT   ", at: 3) { return true }
    let bytesPerSector = sector.le16(11)
    let sectorsPerCluster = Int(sector[13])
    return [512, 1024, 2048, 4096].contains(bytesPerSector)
      && sectorsPerCluster > 0 && sectorsPerCluster & (sectorsPerCluster - 1) == 0
      && (1...2).contains(sector[16]) && sector.le16(14) > 0
  }
}

/// Reads deleted directory entries from FAT12, FAT16 and FAT32 volumes.
struct FATScanner {
  private let source: any BlockSource
  private let base: UInt64
  private let bytesPerSector: UInt64
  private let clusterSize: UInt64
  private let dataStart: UInt64
  private let clusterCount: UInt64
  private let rootCluster: UInt64
  private let fixedRoot: (offset: UInt64, length: Int)?
  private let fat: [UInt8]
  private let bits: Int

  init?(source: any BlockSource, base: UInt64) {
    guard let boot = try? source.read(offset: base, length: 512), VolumeLocator.isBootSector(boot),
      !boot.hasPrefix("EXFAT   ", at: 3)
    else { return nil }
    let bytesPerSector = UInt64(boot.le16(11))
    let sectorsPerCluster = UInt64(boot[13])
    let reserved = UInt64(boot.le16(14))
    let fatCount = UInt64(boot[16])
    let rootEntries = UInt64(boot.le16(17))
    let fatSectors = boot.le16(22) != 0 ? UInt64(boot.le16(22)) : boot.le32(36)
    let totalSectors = boot.le16(19) != 0 ? UInt64(boot.le16(19)) : boot.le32(32)
    let rootSectors = (rootEntries * 32 + bytesPerSector - 1) / bytesPerSector
    let dataSector = reserved + fatCount * fatSectors + rootSectors
    guard fatSectors > 0, totalSectors > dataSector else { return nil }

    let clusters = (totalSectors - dataSector) / sectorsPerCluster
    self.source = source
    self.base = base
    self.bytesPerSector = bytesPerSector
    self.clusterSize = sectorsPerCluster * bytesPerSector
    self.dataStart = base + dataSector * bytesPerSector
    self.clusterCount = clusters
    self.bits = clusters < 4085 ? 12 : clusters < 65525 ? 16 : 32
    self.rootCluster = bits == 32 ? boot.le32(44) : 0
    self.fixedRoot =
      bits == 32
      ? nil
      : (base + (reserved + fatCount * fatSectors) * bytesPerSector, Int(rootEntries * 32))
    let fatBytes = Int(min(fatSectors * bytesPerSector, 256 << 20))
    self.fat = (try? source.read(offset: base + reserved * bytesPerSector, length: fatBytes)) ?? []
  }

  func deletedEntries(report: @escaping (Int, Int) -> Void = { _, _ in }) -> [DeletedEntry] {
    var state = WalkState()
    state.report = report
    if let fixedRoot {
      let data = (try? source.read(offset: fixedRoot.offset, length: fixedRoot.length)) ?? []
      walk(data, folder: "", inDeleted: false, depth: 0, &state)
    } else {
      state.visited.insert(rootCluster)
      walk(readChain(rootCluster), folder: "", inDeleted: false, depth: 0, &state)
    }
    report(state.directories, state.found.count)
    return state.found
  }

  /// Whether a cluster really holds a subdirectory: those begin with the entries `.` and `..`.
  ///
  /// The cluster of a deleted folder may have been reused by a file since. Read as a
  /// directory, file content yields thousands of bogus entries, many of them "folders" that
  /// point anywhere on the drive, and following them means reading large parts of it.
  static func looksLikeDirectory(_ data: [UInt8]) -> Bool {
    guard data.count >= 64 else { return false }
    let dot = data[0] == 0x2E && data[1..<11].allSatisfy { $0 == 0x20 } && data[11] & 0x10 != 0
    let dotDot =
      data[32] == 0x2E && data[33] == 0x2E && data[34..<43].allSatisfy { $0 == 0x20 }
      && data[43] & 0x10 != 0
    return dot && dotDot
  }

  private func isValid(_ cluster: UInt64) -> Bool { cluster >= 2 && cluster < clusterCount + 2 }

  private func offset(of cluster: UInt64) -> UInt64 { dataStart + (cluster - 2) * clusterSize }

  private func next(after cluster: UInt64) -> UInt64? {
    let value: UInt64
    switch bits {
    case 32:
      let index = Int(cluster) * 4
      guard index + 4 <= fat.count else { return nil }
      value = fat.le32(index) & 0x0FFF_FFFF
      return value >= 0x0FFF_FFF8 ? nil : value
    case 16:
      let index = Int(cluster) * 2
      guard index + 2 <= fat.count else { return nil }
      value = UInt64(fat.le16(index))
      return value >= 0xFFF8 ? nil : value
    default:
      let index = Int(cluster) * 3 / 2
      guard index + 2 <= fat.count else { return nil }
      let pair = fat.le16(index)
      value = UInt64(cluster % 2 == 0 ? pair & 0xFFF : pair >> 4)
      return value >= 0xFF8 ? nil : value
    }
  }

  /// Byte ranges of all clusters the allocation table marks as free.
  func freeRanges() -> [Range<UInt64>] {
    var ranges: [Range<UInt64>] = []
    var runStart: UInt64?
    for cluster in 2..<clusterCount + 2 {
      let isFree = entry(cluster) == 0
      if isFree, runStart == nil { runStart = cluster }
      if !isFree, let start = runStart {
        ranges.append(offset(of: start)..<offset(of: cluster))
        runStart = nil
      }
    }
    if let start = runStart { ranges.append(offset(of: start)..<offset(of: clusterCount + 2)) }
    return ranges
  }

  /// Raw table value for a cluster; `nil` when the table does not cover it.
  private func entry(_ cluster: UInt64) -> UInt64? {
    switch bits {
    case 32:
      let index = Int(cluster) * 4
      return index + 4 <= fat.count ? fat.le32(index) & 0x0FFF_FFFF : nil
    case 16:
      let index = Int(cluster) * 2
      return index + 2 <= fat.count ? UInt64(fat.le16(index)) : nil
    default:
      let index = Int(cluster) * 3 / 2
      guard index + 2 <= fat.count else { return nil }
      let pair = fat.le16(index)
      return UInt64(cluster % 2 == 0 ? pair & 0xFFF : pair >> 4)
    }
  }

  private func readChain(_ start: UInt64) -> [UInt8] {
    var data: [UInt8] = []
    var cluster = start
    var seen: Set<UInt64> = []
    while !Task.isCancelled, isValid(cluster), seen.insert(cluster).inserted, seen.count <= 65536 {
      data += (try? source.read(offset: offset(of: cluster), length: Int(clusterSize))) ?? []
      guard let following = next(after: cluster) else { break }
      cluster = following
    }
    return data
  }

  private func walk(
    _ data: [UInt8], folder: String, inDeleted: Bool, depth: Int,
    _ state: inout WalkState
  ) {
    guard state.enterDirectory() else { return }
    var longName: [[UInt16]] = []
    var longNameDeleted = false
    var index = 0
    while index + 32 <= data.count {
      defer { index += 32 }
      let first = data[index]
      if first == 0 { break }
      let attributes = data[index + 11]
      let deleted = first == 0xE5

      if attributes & 0x3F == 0x0F {
        if longName.isEmpty { longNameDeleted = deleted }
        var units: [UInt16] = []
        for position in [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30] {
          units.append(UInt16(data.le16(index + position)))
        }
        longName.append(units)
        continue
      }
      let parts = longNameDeleted == deleted ? longName : []
      longName = []
      if attributes & 0x08 != 0 || first == 0x2E { continue }

      let name = parts.isEmpty ? shortName(data, index, deleted: deleted) : decode(parts)
      guard !name.isEmpty else { continue }
      var cluster = UInt64(data.le16(index + 20)) << 16 | UInt64(data.le16(index + 26))
      if !isValid(cluster) { cluster = UInt64(data.le16(index + 26)) }
      let size = data.le32(index + 28)

      if attributes & 0x10 != 0 {
        guard depth < 32, isValid(cluster), state.visited.insert(cluster).inserted else { continue }
        let gone = deleted || inDeleted
        // A deleted folder has lost its cluster chain; its first cluster is all we can trust.
        let content =
          gone
          ? (try? source.read(offset: offset(of: cluster), length: Int(clusterSize))) ?? []
          : readChain(cluster)
        guard Self.looksLikeDirectory(content) else { continue }
        walk(content, folder: folder + name + "/", inDeleted: gone, depth: depth + 1, &state)
      } else if deleted || inDeleted {
        guard size > 0, isValid(cluster), offset(of: cluster) + size <= source.size else { continue }
        state.found.append(
          DeletedEntry(
            name: name, folder: folder, offset: offset(of: cluster), size: size,
            created: DOSTime.date(date: data.le16(index + 16), time: data.le16(index + 14)),
            modified: DOSTime.date(date: data.le16(index + 24), time: data.le16(index + 22))))
      }
    }
  }

  /// The 8.3 name. Deleting overwrites its first byte, so that character is gone for good and
  /// shown as an underscore. Byte 12 records whether stem and extension were lowercase.
  private func shortName(_ data: [UInt8], _ index: Int, deleted: Bool) -> String {
    func text(_ range: Range<Int>, lowercase: Bool) -> String {
      let raw = String(decoding: data[range].map { $0 < 0x80 ? $0 : 0x5F }, as: UTF8.self)
        .trimmingCharacters(in: .whitespaces)
      return lowercase ? raw.lowercased() : raw
    }
    let flags = data[index + 12]
    var stem = text(index..<index + 8, lowercase: flags & 0x08 != 0)
    if deleted, !stem.isEmpty { stem = "_" + stem.dropFirst() }
    let ext = text(index + 8..<index + 11, lowercase: flags & 0x10 != 0)
    return ext.isEmpty ? stem : stem + "." + ext
  }

  private func decode(_ parts: [[UInt16]]) -> String {
    var units = parts.reversed().flatMap { $0 }
    if let end = units.firstIndex(of: 0) { units.removeSubrange(end...) }
    units.removeAll { $0 == 0xFFFF }
    return String(decoding: units, as: UTF16.self)
  }
}

/// Reads deleted directory entries from exFAT volumes.
struct ExFATScanner {
  private let source: any BlockSource
  private let clusterSize: UInt64
  private let heapStart: UInt64
  private let clusterCount: UInt64
  private let rootCluster: UInt64
  private let fat: [UInt8]

  init?(source: any BlockSource, base: UInt64) {
    guard let boot = try? source.read(offset: base, length: 512), boot.count == 512,
      boot.hasPrefix("EXFAT   ", at: 3), boot[108] >= 9, boot[108] <= 12, boot[109] <= 25
    else { return nil }
    let sectorSize = UInt64(1) << UInt64(boot[108])
    self.source = source
    self.clusterSize = sectorSize << UInt64(boot[109])
    self.heapStart = base + boot.le32(88) * sectorSize
    self.clusterCount = boot.le32(92)
    self.rootCluster = boot.le32(96)
    let fatBytes = Int(min(boot.le32(84) * sectorSize, 256 << 20))
    self.fat = (try? source.read(offset: base + boot.le32(80) * sectorSize, length: fatBytes)) ?? []
  }

  func deletedEntries(report: @escaping (Int, Int) -> Void = { _, _ in }) -> [DeletedEntry] {
    var state = WalkState()
    state.report = report
    state.visited = [rootCluster]
    walk(readChain(rootCluster), folder: "", inDeleted: false, depth: 0, &state)
    report(state.directories, state.found.count)
    return state.found
  }

  /// Entry types an exFAT directory can contain, in use or deleted.
  private static let entryTypes: Set<UInt8> = [
    0x81, 0x82, 0x83, 0x85, 0xA0, 0xA1, 0xA2, 0xC0, 0xC1,
    0x01, 0x02, 0x03, 0x05, 0x20, 0x21, 0x22, 0x40, 0x41,
  ]

  /// Whether a cluster really holds directory entries. See `FATScanner.looksLikeDirectory`.
  static func looksLikeDirectory(_ data: [UInt8]) -> Bool {
    guard data.count >= 32, data[0] != 0 else { return false }
    var index = 0
    while index + 32 <= data.count, data[index] != 0 {
      guard entryTypes.contains(data[index]) else { return false }
      index += 32
    }
    // After the end marker a directory cluster is empty.
    return data[index...].prefix(256).allSatisfy { $0 == 0 }
  }

  private func isValid(_ cluster: UInt64) -> Bool { cluster >= 2 && cluster < clusterCount + 2 }

  private func offset(of cluster: UInt64) -> UInt64 { heapStart + (cluster - 2) * clusterSize }

  /// Byte ranges of all clusters the allocation bitmap marks as free.
  func freeRanges() -> [Range<UInt64>] {
    let root = readChain(rootCluster)
    var bitmap: [UInt8] = []
    var index = 0
    while index + 32 <= root.count, root[index] != 0 {
      if root[index] == 0x81 {
        let length = Int(min(root.le64(index + 24), 64 << 20))
        bitmap = Array(readChain(root.le32(index + 20)).prefix(length))
        break
      }
      index += 32
    }
    guard !bitmap.isEmpty else { return [] }

    var ranges: [Range<UInt64>] = []
    var runStart: UInt64?
    for cluster in 2..<clusterCount + 2 {
      let bit = Int(cluster - 2)
      guard bit / 8 < bitmap.count else { break }
      let isFree = bitmap[bit / 8] & (1 << UInt8(bit % 8)) == 0
      if isFree, runStart == nil { runStart = cluster }
      if !isFree, let start = runStart {
        ranges.append(offset(of: start)..<offset(of: cluster))
        runStart = nil
      }
    }
    if let start = runStart { ranges.append(offset(of: start)..<offset(of: clusterCount + 2)) }
    return ranges
  }

  private func readChain(_ start: UInt64) -> [UInt8] {
    var data: [UInt8] = []
    var cluster = start
    var seen: Set<UInt64> = []
    while !Task.isCancelled, isValid(cluster), seen.insert(cluster).inserted, seen.count <= 65536 {
      data += (try? source.read(offset: offset(of: cluster), length: Int(clusterSize))) ?? []
      let index = Int(cluster) * 4
      guard index + 4 <= fat.count else { break }
      cluster = fat.le32(index)
    }
    return data
  }

  private func readContiguous(_ start: UInt64, length: UInt64) -> [UInt8] {
    guard isValid(start) else { return [] }
    let capped = Int(min(max(length, clusterSize), 64 << 20))
    return (try? source.read(offset: offset(of: start), length: capped)) ?? []
  }

  private func walk(
    _ data: [UInt8], folder: String, inDeleted: Bool, depth: Int,
    _ state: inout WalkState
  ) {
    guard state.enterDirectory() else { return }
    var index = 0
    while index + 32 <= data.count {
      let type = data[index]
      if type == 0 { break }
      guard type & 0x7F == 0x05 else {
        index += 32
        continue
      }
      let deleted = type & 0x80 == 0
      let secondaries = Int(data[index + 1])
      let isFolder = data.le16(index + 4) & 0x10 != 0
      // Timestamps pack the date in the high and the time in the low 16 bits.
      let created = DOSTime.date(
        date: data.le16(index + 10), time: data.le16(index + 8),
        quarterHoursFromUTC: DOSTime.quarterHours(fromExFAT: data[index + 22]))
      let modified = DOSTime.date(
        date: data.le16(index + 14), time: data.le16(index + 12),
        quarterHoursFromUTC: DOSTime.quarterHours(fromExFAT: data[index + 23]))
      let stream = index + 32
      guard secondaries >= 2, stream + 32 * secondaries <= data.count, data[stream] & 0x7F == 0x40
      else {
        index += 32
        continue
      }
      let contiguous = data[stream + 1] & 0x02 != 0
      let nameLength = Int(data[stream + 3])
      let cluster = data.le32(stream + 20)
      let length = data.le64(stream + 24)

      var units: [UInt16] = []
      for entry in 1..<secondaries {
        let nameEntry = stream + 32 * entry
        guard data[nameEntry] & 0x7F == 0x41 else { break }
        for position in stride(from: 2, to: 32, by: 2) {
          units.append(UInt16(data.le16(nameEntry + position)))
        }
      }
      let name = String(decoding: units.prefix(nameLength), as: UTF16.self)
      index += 32 * (1 + secondaries)
      guard !name.isEmpty else { continue }

      if isFolder {
        guard depth < 32, isValid(cluster), state.visited.insert(cluster).inserted else { continue }
        let gone = deleted || inDeleted
        let content = gone || contiguous ? readContiguous(cluster, length: length) : readChain(cluster)
        guard Self.looksLikeDirectory(content) else { continue }
        walk(content, folder: folder + name + "/", inDeleted: gone, depth: depth + 1, &state)
      } else if deleted || inDeleted {
        guard length > 0, isValid(cluster), offset(of: cluster) + length <= source.size else {
          continue
        }
        state.found.append(
          DeletedEntry(
            name: name, folder: folder, offset: offset(of: cluster), size: length,
            created: created, modified: modified))
      }
    }
  }
}
