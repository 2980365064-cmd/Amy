import AVFoundation
import CoreMedia
import ScreenCaptureKit

/// 用 ScreenCaptureKit 录制 Mac 的系统声音（线上会议里对方的声音），写成 AAC 单声道 m4a。
/// 首次使用时系统会请求「屏幕与系统录音」权限。只录音频，不保存任何画面。
@available(macOS 13.0, *)
final class SystemAudioRecorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
  private var stream: SCStream?
  private var writer: AVAssetWriter?
  private var input: AVAssetWriterInput?
  private let queue = DispatchQueue(label: "amy.system-audio")
  private var sessionStarted = false
  private var paused = false
  private var pauseStartedAt: CMTime?
  private var pausedTotal = CMTime.zero
  private(set) var lastError: String?

  func start(path: String) async throws {
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.removeItem(at: url)

    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    guard let display = content.displays.first else {
      throw NSError(domain: "amy", code: 1, userInfo: [NSLocalizedDescriptionKey: "找不到显示器"])
    }
    let filter = SCContentFilter(display: display, excludingWindows: [])
    let config = SCStreamConfiguration()
    config.capturesAudio = true
    config.excludesCurrentProcessAudio = true
    config.sampleRate = 48000
    config.channelCount = 1
    // 不需要画面：给最小尺寸、最低帧率，降低开销
    config.width = 2
    config.height = 2
    config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

    let writer = try AVAssetWriter(outputURL: url, fileType: .m4a)
    let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
      AVFormatIDKey: kAudioFormatMPEG4AAC,
      AVSampleRateKey: 48000,
      AVNumberOfChannelsKey: 1,
      AVEncoderBitRateKey: 64000,
    ])
    input.expectsMediaDataInRealTime = true
    guard writer.canAdd(input) else {
      throw NSError(domain: "amy", code: 2, userInfo: [NSLocalizedDescriptionKey: "无法创建音频文件"])
    }
    writer.add(input)
    guard writer.startWriting() else {
      throw writer.error ?? NSError(domain: "amy", code: 3, userInfo: [NSLocalizedDescriptionKey: "无法开始写入"])
    }

    let stream = SCStream(filter: filter, configuration: config, delegate: self)
    try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
    self.writer = writer
    self.input = input
    self.stream = stream
    sessionStarted = false
    paused = false
    pausedTotal = .zero
    lastError = nil
    try await stream.startCapture()
  }

  func pause() { queue.async { self.paused = true; self.pauseStartedAt = nil } }

  func resume() { queue.async { self.paused = false } }

  func stop() async throws {
    if let stream = stream {
      try? await stream.stopCapture()
    }
    stream = nil
    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
      queue.async {
        guard let writer = self.writer, let input = self.input else { return c.resume() }
        input.markAsFinished()
        if self.sessionStarted {
          writer.finishWriting { c.resume() }
        } else {
          // 一个声音样本都没收到（比如全程没有系统声音）：取消写入，文件不存在
          writer.cancelWriting()
          c.resume()
        }
      }
    }
    if let w = writer, w.status == .failed {
      throw w.error ?? NSError(domain: "amy", code: 4, userInfo: [NSLocalizedDescriptionKey: "写入失败"])
    }
    writer = nil
    input = nil
  }

  // MARK: SCStreamOutput

  func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
    guard type == .audio, sampleBuffer.isValid, let writer = writer, let input = input else { return }
    let pts = sampleBuffer.presentationTimeStamp
    if paused {
      // 记录暂停开始的时间，恢复后把这段时间从时间戳里扣掉，和麦克风轨保持对齐
      if pauseStartedAt == nil { pauseStartedAt = pts }
      return
    }
    if let p = pauseStartedAt {
      pausedTotal = CMTimeAdd(pausedTotal, CMTimeSubtract(pts, p))
      pauseStartedAt = nil
    }
    if !sessionStarted {
      writer.startSession(atSourceTime: pts)
      sessionStarted = true
    }
    guard input.isReadyForMoreMediaData else { return }
    if pausedTotal == .zero {
      input.append(sampleBuffer)
    } else if let shifted = Self.shift(sampleBuffer, by: pausedTotal) {
      input.append(shifted)
    }
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) {
    lastError = error.localizedDescription
  }

  private static func shift(_ buffer: CMSampleBuffer, by offset: CMTime) -> CMSampleBuffer? {
    var count: CMItemCount = 0
    CMSampleBufferGetSampleTimingInfoArray(buffer, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
    var timing = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: count)
    CMSampleBufferGetSampleTimingInfoArray(buffer, entryCount: count, arrayToFill: &timing, entriesNeededOut: &count)
    for i in 0..<timing.count {
      timing[i].presentationTimeStamp = CMTimeSubtract(timing[i].presentationTimeStamp, offset)
      if timing[i].decodeTimeStamp.isValid {
        timing[i].decodeTimeStamp = CMTimeSubtract(timing[i].decodeTimeStamp, offset)
      }
    }
    var out: CMSampleBuffer?
    CMSampleBufferCreateCopyWithNewTiming(
      allocator: kCFAllocatorDefault, sampleBuffer: buffer, sampleTimingEntryCount: count,
      sampleTimingArray: &timing, sampleBufferOut: &out)
    return out
  }
}
