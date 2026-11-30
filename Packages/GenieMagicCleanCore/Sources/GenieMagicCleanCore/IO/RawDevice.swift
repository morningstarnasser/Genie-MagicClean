import Foundation

public enum RawDeviceError: Error, Sendable {
  /// The person dismissed the system password prompt, or lacks the right to open the device.
  case authorizationDenied
  case helperFailed
}

/// Opens a raw disk device for reading.
///
/// Raw devices are readable by root only. `authopen` is the system helper for exactly this:
/// it asks for an administrator password and hands back an open, read-only descriptor. The app
/// itself never runs as root and never gets write access.
public enum RawDevice {
  private static let authopen = "/usr/libexec/authopen"

  /// Opens a drive for reading.
  ///
  /// - Parameter helper: An executable that can act as block reader. With it, the blocking
  ///   reads happen in a helper process, see `HelperBlockSource`. Without it they happen in
  ///   this process, which is fine for short-lived tools and tests.
  public static func open(_ drive: Drive, helper: URL? = nil) throws -> any BlockSource {
    let descriptor = try openReadOnly(path: drive.rawDevicePath)
    if let helper {
      return try HelperBlockSource(
        descriptor: descriptor, size: drive.size, blockSize: drive.blockSize, identifier: drive.id,
        executable: helper)
    }
    return FileBlockSource(
      descriptor: descriptor, size: drive.size, blockSize: drive.blockSize, identifier: drive.id)
  }

  /// Runs `authopen -stdoutpipe` and receives the descriptor it sends over a socket pair.
  static func openReadOnly(path: String) throws -> Int32 {
    // Ordinary files and devices we may already read need no prompt.
    let direct = Darwin.open(path, O_RDONLY)
    if direct >= 0 { return direct }

    var sockets: [Int32] = [0, 0]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else { throw RawDeviceError.helperFailed }
    defer { close(sockets[0]) }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: authopen)
    process.arguments = ["-stdoutpipe", path]
    process.standardOutput = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: false)
    process.standardInput = FileHandle.nullDevice
    do {
      try process.run()
    } catch {
      close(sockets[1])
      throw RawDeviceError.helperFailed
    }
    close(sockets[1])

    let descriptor = receiveDescriptor(from: sockets[0])
    process.waitUntilExit()
    guard let descriptor else { throw RawDeviceError.authorizationDenied }
    return descriptor
  }

  /// Reads one `SCM_RIGHTS` control message and returns the descriptor it carries.
  private static func receiveDescriptor(from socket: Int32) -> Int32? {
    var payload: UInt8 = 0
    let controlSize = MemoryLayout<cmsghdr>.size + MemoryLayout<Int32>.size * 4
    let control = UnsafeMutableRawPointer.allocate(byteCount: controlSize, alignment: 8)
    defer { control.deallocate() }

    let received: Int = withUnsafeMutablePointer(to: &payload) { payloadPointer in
      var vector = iovec(iov_base: payloadPointer, iov_len: 1)
      return withUnsafeMutablePointer(to: &vector) { vectorPointer in
        var message = msghdr()
        message.msg_iov = vectorPointer
        message.msg_iovlen = 1
        message.msg_control = control
        message.msg_controllen = socklen_t(controlSize)
        var result: Int
        repeat { result = recvmsg(socket, &message, 0) } while result < 0 && errno == EINTR
        guard result >= 0, message.msg_controllen >= socklen_t(MemoryLayout<cmsghdr>.size + 4) else {
          return -1
        }
        return result
      }
    }
    guard received >= 0 else { return nil }
    let header = control.load(as: cmsghdr.self)
    guard header.cmsg_level == SOL_SOCKET, header.cmsg_type == SCM_RIGHTS else { return nil }
    // The descriptor follows the header, which Darwin pads to a 4-byte boundary.
    let dataOffset = (MemoryLayout<cmsghdr>.size + 3) & ~3
    let descriptor = control.load(fromByteOffset: dataOffset, as: Int32.self)
    return descriptor >= 0 ? descriptor : nil
  }
}
