import Foundation

/// Reads a device through a helper process.
///
/// A read from failing media can block inside the kernel for minutes, and a thread blocked
/// there cannot be interrupted: the process it belongs to cannot be cancelled or even quit.
/// So the blocking `pread` happens in a small helper, and this side only waits on a socket.
/// That wait can be cancelled at any time, the app stays responsive and can always exit,
/// and a patient scan can still sit out a long pause of the drive.
public final class HelperBlockSource: BlockSource, @unchecked Sendable {
  public let size: UInt64
  public let identifier: String
  private let socket: Int32
  private let helper: pid_t
  private let lock = NSLock()
  private var isBroken = false

  /// Starts the helper and hands it the open device.
  ///
  /// - Parameters:
  ///   - descriptor: An open, readable descriptor of the device. Ownership moves here.
  ///   - executable: A program that runs `BlockReaderHelper` when started with `--block-reader`.
  public init(
    descriptor: Int32, size: UInt64, blockSize: Int, identifier: String, executable: URL
  ) throws {
    var pair: [Int32] = [0, 0]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else {
      close(descriptor)
      throw BlockSourceError.cannotOpen(identifier, errno: errno)
    }

    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    // The helper sees the device as standard input and the socket as standard output.
    posix_spawn_file_actions_adddup2(&actions, descriptor, 0)
    posix_spawn_file_actions_adddup2(&actions, pair[1], 1)
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    // Close everything else in the child, so it holds nothing of ours open.
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))

    let arguments = [executable.path, BlockReaderHelper.flag, String(size), String(blockSize)]
    var cArguments: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
    defer { for argument in cArguments { free(argument) } }
    var pid: pid_t = 0
    let status = posix_spawn(&pid, executable.path, &actions, &attributes, &cArguments, environ)
    close(descriptor)
    close(pair[1])
    guard status == 0 else {
      close(pair[0])
      throw BlockSourceError.cannotOpen(identifier, errno: status)
    }
    // Writing to a helper that has died must return an error, not kill this process.
    var on: Int32 = 1
    setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))

    self.size = size
    self.identifier = identifier
    self.socket = pair[0]
    self.helper = pid
  }

  deinit {
    close(socket)
    // A helper stuck in a read stays until the drive answers or is unplugged. It holds
    // nothing but the device and takes no further requests.
    kill(helper, SIGKILL)
    var status: Int32 = 0
    waitpid(helper, &status, WNOHANG)
  }

  public func read(offset: UInt64, length: Int) throws -> [UInt8] {
    guard offset < size, length > 0 else { return [] }
    let wanted = Int(min(UInt64(length), size - offset))

    lock.lock()
    defer { lock.unlock() }
    guard !isBroken else { throw BlockSourceError.readFailed(offset: offset, errno: EIO) }
    do {
      var request = [UInt64(offset).littleEndian, UInt64(wanted).littleEndian]
      try request.withUnsafeMutableBytes { try sendAll($0) }
      var header = [UInt32](repeating: 0, count: 2)
      try header.withUnsafeMutableBytes { try receiveAll($0) }
      let failure = Int32(bitPattern: UInt32(littleEndian: header[0]))
      let count = Int(UInt32(littleEndian: header[1]))
      guard failure == 0 else { throw BlockSourceError.readFailed(offset: offset, errno: failure) }
      guard count <= wanted else { throw BlockSourceError.readFailed(offset: offset, errno: EIO) }
      var bytes = [UInt8](repeating: 0, count: count)
      if count > 0 { try bytes.withUnsafeMutableBytes { try receiveAll($0) } }
      return bytes
    } catch {
      // After a cancelled or failed exchange the stream is out of step. Stop using it.
      if !(error is BlockSourceError) || isOutOfStep(error) { isBroken = true }
      throw error
    }
  }

  private func isOutOfStep(_ error: Error) -> Bool {
    if case BlockSourceError.readFailed(_, let code) = error { return code == EPIPE || code == ECONNRESET }
    return false
  }

  private func sendAll(_ buffer: UnsafeMutableRawBufferPointer) throws {
    var done = 0
    while done < buffer.count {
      let result = send(socket, buffer.baseAddress! + done, buffer.count - done, 0)
      if result < 0, errno == EINTR { continue }
      guard result > 0 else { throw BlockSourceError.readFailed(offset: 0, errno: EPIPE) }
      done += result
    }
  }

  /// Receives exactly `buffer.count` bytes, checking for cancellation while it waits.
  private func receiveAll(_ buffer: UnsafeMutableRawBufferPointer) throws {
    var done = 0
    while done < buffer.count {
      var descriptor = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
      let ready = poll(&descriptor, 1, 250)
      if ready == 0 {
        // Nothing yet. The drive may simply be slow, so keep waiting unless asked to stop.
        if Task.isCancelled { throw CancellationError() }
        continue
      }
      if ready < 0 {
        if errno == EINTR { continue }
        throw BlockSourceError.readFailed(offset: 0, errno: errno)
      }
      let result = recv(socket, buffer.baseAddress! + done, buffer.count - done, 0)
      if result < 0, errno == EINTR { continue }
      // Zero means the helper is gone, which happens when the drive is pulled.
      guard result > 0 else { throw BlockSourceError.readFailed(offset: 0, errno: ECONNRESET) }
      done += result
    }
  }
}

/// The other end of `HelperBlockSource`: serves reads from standard input over the socket on
/// standard output. Runs inside the app's own executable and inside `genie-scan`.
public enum BlockReaderHelper {
  public static let flag = "--block-reader"

  /// If this process was started as a block reader, serves requests and never returns.
  public static func runIfRequested() {
    let arguments = CommandLine.arguments
    guard let index = arguments.firstIndex(of: flag), arguments.count > index + 2,
      let size = UInt64(arguments[index + 1]), let blockSize = Int(arguments[index + 2])
    else { return }
    serve(size: size, blockSize: blockSize)
  }

  private static func serve(size: UInt64, blockSize: Int) -> Never {
    signal(SIGPIPE, SIG_IGN)
    let device = FileBlockSource(descriptor: 0, size: size, blockSize: blockSize, identifier: "helper")
    // Tests name an offset from which reads never return, to imitate a stalling drive.
    let stallFrom = ProcessInfo.processInfo.environment["GENIE_READER_STALL_FROM"].flatMap(UInt64.init)

    var request = [UInt64](repeating: 0, count: 2)
    while receive(&request) {
      let offset = UInt64(littleEndian: request[0])
      let length = Int(UInt64(littleEndian: request[1]))
      if let stallFrom, offset >= stallFrom { while true { sleep(3600) } }

      var header: [UInt32]
      var bytes: [UInt8] = []
      do {
        bytes = try device.read(offset: offset, length: min(length, 16 << 20))
        header = [0, UInt32(bytes.count).littleEndian]
      } catch BlockSourceError.readFailed(_, let code) {
        header = [UInt32(bitPattern: code == 0 ? EIO : code).littleEndian, 0]
      } catch {
        header = [UInt32(bitPattern: EIO).littleEndian, 0]
      }
      guard header.withUnsafeBytes(sendAll), bytes.withUnsafeBytes(sendAll) else { break }
    }
    exit(0)
  }

  private static func receive(_ request: inout [UInt64]) -> Bool {
    request.withUnsafeMutableBytes { buffer in
      var done = 0
      while done < buffer.count {
        let result = Darwin.read(1, buffer.baseAddress! + done, buffer.count - done)
        if result < 0, errno == EINTR { continue }
        guard result > 0 else { return false }
        done += result
      }
      return true
    }
  }

  private static func sendAll(_ buffer: UnsafeRawBufferPointer) -> Bool {
    var done = 0
    while done < buffer.count {
      let result = Darwin.write(1, buffer.baseAddress! + done, buffer.count - done)
      if result < 0, errno == EINTR { continue }
      guard result > 0 else { return false }
      done += result
    }
    return true
  }
}
