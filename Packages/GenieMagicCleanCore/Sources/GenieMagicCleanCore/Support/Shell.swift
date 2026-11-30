import Foundation

/// A command-line tool exited with a non-zero status.
public struct ShellError: Error, CustomStringConvertible, Sendable {
  /// Status used when the tool did not answer in time.
  public static let timedOut: Int32 = -1001

  public let command: String
  public let status: Int32
  public let output: String

  public var description: String {
    "\(command) endete mit Status \(status): \(output.trimmingCharacters(in: .whitespacesAndNewlines))"
  }
}

enum Shell {
  static let diskutil = "/usr/sbin/diskutil"

  /// Runs a tool and returns its combined output.
  ///
  /// System tools can hang. `diskutil info` does when the file system driver of a volume is
  /// stuck, and it then cannot even be killed. So this never waits longer than `timeout`:
  /// the child is terminated, and if it will not die it is left behind. What must not happen
  /// is that this process blocks on it, because a process stuck in such a call cannot exit.
  @discardableResult
  static func run(_ tool: String, _ arguments: [String], timeout: TimeInterval = 30) throws -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    process.standardInput = FileHandle.nullDevice

    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }
    try process.run()

    // Read on another thread, so a full pipe cannot stall the child and a child that never
    // closes its end cannot stall us.
    let output = Output()
    let drained = DispatchSemaphore(value: 0)
    let reader = pipe.fileHandleForReading
    DispatchQueue.global(qos: .utility).async {
      output.set(reader.readDataToEndOfFile())
      drained.signal()
    }

    let command = ([tool] + arguments).joined(separator: " ")
    guard exited.wait(timeout: .now() + timeout) == .success else {
      process.terminate()
      if exited.wait(timeout: .now() + 2) != .success { kill(process.processIdentifier, SIGKILL) }
      throw ShellError(
        command: command, status: ShellError.timedOut, output: "keine Antwort nach \(Int(timeout)) s")
    }
    _ = drained.wait(timeout: .now() + 5)
    let data = output.get()
    guard process.terminationStatus == 0 else {
      throw ShellError(
        command: command, status: process.terminationStatus,
        output: String(decoding: data, as: UTF8.self))
    }
    return data
  }

  static func plist(_ tool: String, _ arguments: [String], timeout: TimeInterval = 30) throws
    -> [String: Any]
  {
    let data = try run(tool, arguments, timeout: timeout)
    let object = try PropertyListSerialization.propertyList(from: data, format: nil)
    return object as? [String: Any] ?? [:]
  }

  /// What the reader thread collected, handed over to the caller.
  private final class Output: @unchecked Sendable {
    private var data = Data()
    private let lock = NSLock()

    func set(_ newValue: Data) {
      lock.lock()
      data = newValue
      lock.unlock()
    }

    func get() -> Data {
      lock.lock()
      defer { lock.unlock() }
      return data
    }
  }
}
