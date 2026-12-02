import 'package:flutter/services.dart';

class AmyActions {
  static const _ch = MethodChannel('amy/actions');

  /// 执行一个动作，返回给用户看的结果（失败抛 PlatformException）
  /// 相册里最新一张截图：{path, time(毫秒)}；没有返回 null；没权限抛异常
  static Future<Map<String, dynamic>?> latestScreenshot() async =>
      (await _ch.invokeMethod<Map>('latestScreenshot'))?.cast<String, dynamic>();

  /// 系统剪贴板文字（悬浮窗里 Flutter 自带的 Clipboard 读不到）
  static Future<String?> clipboard() => _ch.invokeMethod<String>('clipboard');

  /// 自动截当前屏幕（无障碍），返回缓存里的 JPEG 路径；没开权限抛 PlatformException(code: NEED_A11Y)
  static Future<String> capture() async => (await _ch.invokeMethod<String>('capture'))!;
  static Future<bool> a11yEnabled() async => (await _ch.invokeMethod<bool>('a11yEnabled')) ?? false;
  static Future<void> openA11ySettings() => _ch.invokeMethod('openA11ySettings');

  static Future<String> run(Map<String, dynamic> a) async => (await _ch.invokeMethod<String>('run', a)) ?? '';
}
