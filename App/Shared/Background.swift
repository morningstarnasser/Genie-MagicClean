import Foundation

/// Runs blocking work, such as disk reads, off the main actor.
nonisolated enum Background {
  @concurrent
  static func run<T: Sendable>(_ work: @Sendable () throws -> T) async throws -> T {
    try work()
  }
}

extension UInt64 {
  /// "1,5 GB" in the current locale.
  var byteCount: String { Int64(clamping: self).formatted(.byteCount(style: .file)) }
}
