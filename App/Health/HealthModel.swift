import Foundation
import MagicCleanCore
import Observation

/// Shows a drive's condition and measures its real speed.
@Observable
final class HealthModel {
  var driveID: Drive.ID?
  var isTesting = false
  var progress = 0.0
  var result: BenchmarkResult?
  var testedVolume: String?
  var errorMessage: String?

  private var task: Task<Void, Never>?

  /// Where the benchmark may write its test file: a mounted, writable volume of the drive.
  func testFolder(on drive: Drive) -> URL? {
    for volume in drive.volumes {
      guard let mountPoint = volume.mountPoint else { continue }
      // On the startup volume the mount point itself is read-only; the home folder is not.
      let url =
        mountPoint == "/" || mountPoint.hasPrefix("/System/")
        ? FileManager.default.homeDirectoryForCurrentUser : URL(fileURLWithPath: mountPoint)
      if FileManager.default.isWritableFile(atPath: url.path) { return url }
    }
    return nil
  }

  func runBenchmark(on drive: Drive) {
    guard let folder = testFolder(on: drive) else { return }
    isTesting = true
    progress = 0
    result = nil
    errorMessage = nil
    testedVolume = drive.displayName

    task = Task {
      defer { isTesting = false }
      do {
        let (updates, continuation) = AsyncStream.makeStream(of: Double.self)
        async let finished = Background.run {
          defer { continuation.finish() }
          return try Benchmark.run(in: folder) { continuation.yield($0) }
        }
        for await fraction in updates { progress = fraction }
        result = try await finished
      } catch is CancellationError {
      } catch BenchmarkError.notEnoughSpace {
        errorMessage = String(localized: "Für den Test werden rund 600 MB freier Platz gebraucht.")
      } catch {
        errorMessage = String(localized: "Der Test konnte auf diesem Laufwerk nicht schreiben.")
      }
    }
  }

  func cancel() {
    task?.cancel()
  }
}
