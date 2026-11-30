import Foundation
import GenieMagicCleanCore
import Observation

/// Copies a drive byte for byte into an image file.
@Observable
final class BackupModel {
  var target: ScanTarget?
  var isRunning = false
  var copied: UInt64 = 0
  var total: UInt64 = 0
  var result: ImagingResult?
  var output: URL?
  var errorMessage: String?

  private var task: Task<Void, Never>?

  var fraction: Double { total == 0 ? 0 : Double(copied) / Double(total) }

  func start(writingTo url: URL) {
    guard let target else { return }
    isRunning = true
    copied = 0
    total = target.size
    result = nil
    errorMessage = nil

    task = Task {
      defer { isRunning = false }
      do {
        let source = try await Background.run { try target.open() }
        let (updates, continuation) = AsyncStream.makeStream(of: UInt64.self)
        async let finished = Background.run {
          defer { continuation.finish() }
          return try DiskImager(source: source).writeImage(to: url) { done, _ in
            continuation.yield(done)
          }
        }
        for await done in updates { copied = done }
        result = try await finished
        output = url
      } catch is CancellationError {
        try? FileManager.default.removeItem(at: url)
      } catch RawDeviceError.authorizationDenied {
        errorMessage = String(
          localized: "Ohne Administrator-Passwort kann das Laufwerk nicht gelesen werden.")
      } catch {
        try? FileManager.default.removeItem(at: url)
        errorMessage = String(
          localized: "Das Backup konnte nicht geschrieben werden. Ist am Zielort genug Platz frei?")
      }
    }
  }

  func cancel() {
    task?.cancel()
  }
}
