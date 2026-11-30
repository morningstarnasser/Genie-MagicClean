import Foundation

/// A command-line tool exited with a non-zero status.
public struct ShellError: Error, CustomStringConvertible, Sendable {
  public let command: String
  public let status: Int32
  public let output: String

  public var description: String {
    "\(command) endete mit Status \(status): \(output.trimmingCharacters(in: .whitespacesAndNewlines))"
  }
}

enum Shell {
  static let diskutil = "/usr/sbin/diskutil"

  /// Runs a tool to completion and returns its combined output.
  @discardableResult
  static func run(_ tool: String, _ arguments: [String]) throws -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    process.standardInput = FileHandle.nullDevice
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw ShellError(
        command: ([tool] + arguments).joined(separator: " "),
        status: process.terminationStatus,
        output: String(decoding: data, as: UTF8.self)
      )
    }
    return data
  }

  static func plist(_ tool: String, _ arguments: [String]) throws -> [String: Any] {
    let data = try run(tool, arguments)
    let object = try PropertyListSerialization.propertyList(from: data, format: nil)
    return object as? [String: Any] ?? [:]
  }
}
