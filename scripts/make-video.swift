// Writes a short H.264 video, for tests that need a real, playable file.
// Usage: swift scripts/make-video.swift output.mp4
import AVFoundation
import CoreVideo

let url = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.removeItem(at: url)

let width = 320
let height = 240
let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
let input = AVAssetWriterInput(
  mediaType: .video,
  outputSettings: [
    AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
  ])
let adaptor = AVAssetWriterInputPixelBufferAdaptor(
  assetWriterInput: input,
  sourcePixelBufferAttributes: [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
  ])
writer.add(input)
guard writer.startWriting() else { fatalError("cannot start writing: \(String(describing: writer.error))") }
writer.startSession(atSourceTime: .zero)

for frame in 0..<45 {
  while !input.isReadyForMoreMediaData { usleep(2000) }
  var buffer: CVPixelBuffer?
  CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
  guard let buffer else { fatalError("no pixel buffer") }
  CVPixelBufferLockBaseAddress(buffer, [])
  let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
  let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
  // A bar that moves across a gradient, so every frame differs.
  for y in 0..<height {
    for x in 0..<width {
      let pixel = base + y * rowBytes + x * 4
      let bar = abs(x - frame * 7) < 12
      pixel[0] = bar ? 255 : UInt8(x * 255 / width)
      pixel[1] = bar ? 255 : UInt8(y * 255 / height)
      pixel[2] = bar ? 255 : 90
      pixel[3] = 255
    }
  }
  CVPixelBufferUnlockBaseAddress(buffer, [])
  adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 15))
}
input.markAsFinished()
let done = DispatchSemaphore(value: 0)
writer.finishWriting { done.signal() }
done.wait()
guard writer.status == .completed else { fatalError("writing failed: \(String(describing: writer.error))") }
