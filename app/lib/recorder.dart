import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

/// 会议录音：
/// - 麦克风：record 插件（安卓、Mac 通用），16kHz 单声道 AAC，1 小时约 30MB
/// - 系统声音（仅 Mac，线上会议）：原生 ScreenCaptureKit，单独存一个轨道
/// 安卓录音期间开前台服务，锁屏、切后台都不会断。
class MeetingRecorder extends ChangeNotifier {
  final _mic = AudioRecorder();
  static const _sys = MethodChannel('amy/system_audio');
  static const _native = MethodChannel('amy/incoming');

  /// 告诉安卓原生层录音状态：刷新通知栏开关和桌面小组件
  static void _reportState(bool on) {
    if (!Platform.isAndroid) return;
    _native.invokeMethod('recordingState', on).catchError((_) => null);
  }

  bool recording = false;
  bool paused = false;
  bool withSystemAudio = false;
  DateTime? startedAt;
  Duration elapsed = Duration.zero;
  double level = 0; // 0~1 音量
  String? micPath;
  String? systemPath;
  String? systemError;

  Timer? _timer;
  StreamSubscription? _ampSub;
  final _sw = Stopwatch();

  static bool get supportsSystemAudio => Platform.isMacOS;

  Future<bool> hasPermission() => _mic.hasPermission();

  Future<void> start({required bool systemAudio}) async {
    if (recording) return;
    if (!await _mic.hasPermission()) {
      throw Exception('没有麦克风权限');
    }
    final dir = Directory('${(await getApplicationSupportDirectory()).path}/recordings');
    await dir.create(recursive: true);
    final stamp = DateTime.now().millisecondsSinceEpoch;
    micPath = '${dir.path}/rec_${stamp}_mic.m4a';
    systemPath = null;
    systemError = null;

    if (Platform.isAndroid) await _startForegroundService();

    // 双轨（Mac 线上会议）时麦克风只录自己：开回声消除，避免把扬声器里对方的声音也录进来。
    // 线下会议要收远处的人声，不开回声消除和降噪（会把远处的声音压掉）。
    final dual = systemAudio && supportsSystemAudio;
    await _mic.start(
      RecordConfig(
        encoder: AudioEncoder.aacLc,
        sampleRate: 16000,
        numChannels: 1,
        bitRate: 64000,
        echoCancel: dual,
        noiseSuppress: dual,
        audioInterruption: AudioInterruptionMode.none,
      ),
      path: micPath!,
    );

    withSystemAudio = systemAudio && supportsSystemAudio;
    if (withSystemAudio) {
      final p = '${dir.path}/rec_${stamp}_system.m4a';
      try {
        await _sys.invokeMethod('start', {'path': p});
        systemPath = p;
      } on PlatformException catch (e) {
        // 没给“屏幕与系统录音”权限等情况：只录麦克风，并提示用户
        systemError = e.message ?? e.code;
        withSystemAudio = false;
      } on MissingPluginException {
        systemError = '这个版本还不支持录系统声音';
        withSystemAudio = false;
      }
    }

    startedAt = DateTime.now();
    recording = true;
    _reportState(true);
    paused = false;
    _sw
      ..reset()
      ..start();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      elapsed = _sw.elapsed;
      notifyListeners();
      if (Platform.isAndroid) {
        FlutterForegroundTask.updateService(notificationText: '已录 ${fmtDuration(elapsed)}');
      }
    });
    _ampSub = _mic.onAmplitudeChanged(const Duration(milliseconds: 200)).listen((a) {
      // dBFS: -160~0，映射到 0~1
      level = ((a.current + 50) / 50).clamp(0, 1).toDouble();
      notifyListeners();
    });
    notifyListeners();
  }

  Future<void> togglePause() async {
    if (!recording) return;
    if (paused) {
      await _mic.resume();
      if (withSystemAudio) await _sys.invokeMethod('resume');
      _sw.start();
    } else {
      await _mic.pause();
      if (withSystemAudio) await _sys.invokeMethod('pause');
      _sw.stop();
    }
    paused = !paused;
    notifyListeners();
  }

  /// 停止录音，返回 (麦克风文件, 系统声音文件)。
  Future<(String, String?)> stop() async {
    _timer?.cancel();
    await _ampSub?.cancel();
    _sw.stop();
    elapsed = _sw.elapsed;
    final mic = await _mic.stop() ?? micPath!;
    String? sys;
    if (withSystemAudio) {
      try {
        await _sys.invokeMethod('stop');
        sys = systemPath;
      } on PlatformException catch (e) {
        systemError = e.message;
      }
    }
    if (Platform.isAndroid) await FlutterForegroundTask.stopService();
    recording = false;
    _reportState(false);
    paused = false;
    level = 0;
    notifyListeners();
    return (mic, sys);
  }

  Future<void> discard() async {
    final (mic, sys) = await stop();
    await File(mic).delete().catchError((_) => File(mic));
    if (sys != null) await File(sys).delete().catchError((_) => File(sys));
  }

  Future<void> _startForegroundService() async {
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'amy_recording',
        channelName: '录音中',
        channelDescription: '录音时常驻通知，防止被系统中断',
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        allowWakeLock: true,
      ),
    );
    await FlutterForegroundTask.startService(
      serviceTypes: [ForegroundServiceTypes.microphone],
      notificationTitle: '艾米正在录音',
      notificationText: '点击回到艾米',
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    _ampSub?.cancel();
    _mic.dispose();
    super.dispose();
  }
}

String fmtDuration(Duration d) {
  final h = d.inHours, m = d.inMinutes % 60, s = d.inSeconds % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
}

/// 语音录入（短）：按住说话，松开结束。
class VoiceNote {
  final _rec = AudioRecorder();
  String? _path;

  Future<void> start() async {
    if (!await _rec.hasPermission()) throw Exception('没有麦克风权限');
    _path = '${(await getTemporaryDirectory()).path}/voice_${DateTime.now().millisecondsSinceEpoch}.m4a';
    await _rec.start(const RecordConfig(encoder: AudioEncoder.aacLc, sampleRate: 16000, numChannels: 1),
        path: _path!);
  }

  Future<String?> stop() async => await _rec.stop();

  Future<void> cancel() => _rec.cancel();

  void dispose() => _rec.dispose();
}
