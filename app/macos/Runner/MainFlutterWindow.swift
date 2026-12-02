import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var systemAudio: AnyObject?

  override func awakeFromNib() {
    // 艾米是浅色风格：窗口和内嵌网页都固定浅色，不跟系统深色模式
    NSApp.appearance = NSAppearance(named: .aqua)
    self.appearance = NSAppearance(named: .aqua)
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    registerSystemAudioChannel(messenger: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }

  /// Dart 端 MeetingRecorder 通过 amy/system_audio 通道控制系统声音录制。
  private func registerSystemAudioChannel(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "amy/system_audio", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard #available(macOS 13.0, *) else {
        result(FlutterError(code: "unsupported", message: "录系统声音需要 macOS 13 或更高版本", details: nil))
        return
      }
      guard let self = self else { return }
      let recorder = (self.systemAudio as? SystemAudioRecorder) ?? SystemAudioRecorder()
      self.systemAudio = recorder
      switch call.method {
      case "start":
        guard let args = call.arguments as? [String: Any], let path = args["path"] as? String else {
          result(FlutterError(code: "bad_args", message: "缺少 path", details: nil))
          return
        }
        Task {
          do {
            try await recorder.start(path: path)
            DispatchQueue.main.async { result(nil) }
          } catch {
            DispatchQueue.main.async {
              result(FlutterError(code: "start_failed",
                                  message: "无法录制系统声音：\(error.localizedDescription)", details: nil))
            }
          }
        }
      case "pause":
        recorder.pause()
        result(nil)
      case "resume":
        recorder.resume()
        result(nil)
      case "stop":
        Task {
          do {
            try await recorder.stop()
            DispatchQueue.main.async { result(nil) }
          } catch {
            DispatchQueue.main.async {
              result(FlutterError(code: "stop_failed", message: error.localizedDescription, details: nil))
            }
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
