import 'dart:async';
import 'dart:math' as math;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import 'package:amy_actions/amy_actions.dart';

import 'api.dart';
import 'ledger/model.dart';
import 'ledger/store.dart';
import 'recorder.dart';
import 'pages/record_page.dart' show SpeakerPicker;

import 'package:flutter_overlay_window/flutter_overlay_window.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'theme.dart';

/// 安卓系统悬浮窗：平时是贴边的小把手，点开是快捷按钮。
/// 按钮通过 amy://quick/<动作> 唤起艾米主界面（MainActivity 处理）。
class AmyOverlay {
  static const _k = 'overlay_enabled';
  // 尺寸单位 dp
  /// 把手窗口（可点范围）比看得见的条大一圈，好点
  static const handleW = 36, handleH = 96, barW = 18, barH = 64, panelW = 280, panelH = 64;
  /// 圆形悬浮球直径；长按展开的扇形菜单窗口大小
  static const bubble = 58, ringW = 215, ringH = 350;

  static Future<bool> get enabled async => (await SharedPreferences.getInstance()).getBool(_k) ?? false;

  /// 打开/关闭；打开时没有权限会跳到系统设置，返回最终是否打开
  static Future<bool> setEnabled(bool on) async {
    if (!Platform.isAndroid) return false;
    final sp = await SharedPreferences.getInstance();
    if (!on) {
      await sp.setBool(_k, false);
      if (await FlutterOverlayWindow.isActive()) await FlutterOverlayWindow.closeOverlay();
      return false;
    }
    if (!await FlutterOverlayWindow.isPermissionGranted()) {
      final ok = await FlutterOverlayWindow.requestPermission();
      if (ok != true) return false;
    }
    await sp.setBool(_k, true);
    await Permission.photos.request(); // 「看截图」要读相册里的截图
    await show();
    return true;
  }

  /// App 启动时：之前开着就恢复
  static Future<void> restore() async {
    if (!Platform.isAndroid || !await enabled) return;
    if (!await FlutterOverlayWindow.isPermissionGranted()) return;
    if (!await FlutterOverlayWindow.isActive()) await show();
  }

  static Future<void> show() => FlutterOverlayWindow.showOverlay(
    width: handleW,
    height: handleH,
    alignment: OverlayAlignment.centerRight,
    enableDrag: true,
    positionGravity: PositionGravity.auto,
    flag: OverlayFlag.defaultFlag,
    overlayTitle: '艾米悬浮窗',
    overlayContent: '点屏幕边上的小把手打开快捷入口',
    visibility: NotificationVisibility.visibilitySecret,
  );
}

/// 悬浮窗里运行的界面（独立的 Flutter 引擎，和主界面不共享内存，但共享本机设置）
class OverlayApp extends StatelessWidget {
  const OverlayApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: Neon.theme(),
    home: const Material(color: Colors.transparent, child: _Overlay()),
  );
}

/// 录音器放在外面：关掉卡片也继续录
final _rec = MeetingRecorder();

/// 问 Claude 后关掉卡片：后台盯着这条回复，完成时把手亮绿点
String? _waitSession;
final _claudeReady = ValueNotifier(false);

enum _View { handle, bubble, ring, menu, todo, record, claude, shot, toast }

/// 常用地点（和服务器 prompts.py 里的一致）
const _home = '上海市普陀区曹杨八村第一小区94号';
const _office = '上海市长宁区兆丰广场写字楼';

/// 剪贴板“问 Claude”时带过去的文字
String? _claudePrefill;

/// 「看一看」自动截屏的结果（截图路径或错误码），交给卡片
String? _lookPath, _lookErr;

class _Overlay extends StatefulWidget {
  const _Overlay();
  @override
  State<_Overlay> createState() => _OverlayState();
}

class _OverlayState extends State<_Overlay> {
  _View view = _View.handle;
  bool left = false;
  Timer? idle;
  Api? api;

  @override
  void initState() {
    super.initState();
    Api.fromSettings(refresh: true).then((a) => api = a);
    _rec.addListener(() => mounted ? setState(() {}) : null);
    _claudeReady.addListener(() => mounted ? setState(() {}) : null);
    Timer.periodic(const Duration(seconds: 4), (_) => _watchClaude());
    Timer.periodic(const Duration(seconds: 90), (_) => _status());
    Future.delayed(const Duration(seconds: 3), _status);
    // 系统重启服务时会按像素恢复旧尺寸，统一按 dp 重设
    Future.delayed(
      const Duration(milliseconds: 400),
      () => FlutterOverlayWindow.resizeOverlay(AmyOverlay.handleW, AmyOverlay.handleH, true),
    );
  }

  /// 把手状态：待确认的问题数
  int pendingQ = 0;

  Future<void> _status() async {
    final a = api ?? await Api.fromSettings();
    if (a == null) return;
    try {
      final q = (await a.questions()).length;
      if (mounted) {
        setState(() {
          pendingQ = q;
        });
      }
    } catch (_) {}
  }

  String? _statusLine() {
    final parts = <String>[];
    if (pendingQ > 0) parts.add('$pendingQ 件事等你确认');
    return parts.isEmpty ? null : parts.join(' · ');
  }

  Color get _barColor => _rec.recording ? Neon.red : Neon.cyan;

  Future<void> _watchClaude() async {
    final sid = _waitSession;
    if (sid == null || api == null || view == _View.claude) return;
    try {
      final m = await api!.claudeMessages(sid);
      final last = m.lastWhere((x) => x['role'] == 'assistant', orElse: () => {});
      if (last['status'] != 'pending' && last['status'] != 'running') {
        _waitSession = null;
        _claudeReady.value = true;
      }
    } catch (_) {}
  }

  String toast = '';
  bool quickBusy = false;

  /// 双击把手：自动截屏 → 识别账单 → 记账，只在把手旁冒一行结果
  Future<void> _quickLedger() async {
    if (quickBusy || api == null) return;
    quickBusy = true;
    String msg = '截屏失败';
    String? path;
    await FlutterOverlayWindow.setOverlayVisible(visible: false);
    await Future.delayed(const Duration(milliseconds: 300));
    try {
      path = await AmyActions.capture();
    } on PlatformException catch (e) {
      msg = e.code == 'NEED_A11Y' ? '先开无障碍权限：点把手 → 看一看 → 去开启' : '截屏失败：${e.message}';
    }
    await FlutterOverlayWindow.setOverlayVisible(visible: true);
    if (path != null) {
      await _showToast('💰 识别中…');
      try {
        final r = await api!.process('ledger', imagePath: path);
        final items = (r['items'] as List).cast<Json>();
        if (items.isEmpty) {
          msg = '没识别到账单';
        } else {
          final lines = <String>[];
          for (final x in items) {
            lines.add((await _saveTxn(x)).replaceFirst('💰 已记', '✅ 已记'));
          }
          msg = lines.join('\n');
        }
      } catch (e) {
        msg = '⚠️ $e';
      }
      File(path).delete().catchError((_) => File(path!));
    }
    await _showToast(msg);
    await Future.delayed(const Duration(seconds: 3));
    if (view == _View.toast) await _go(_View.handle);
    quickBusy = false;
  }

  Future<void> _showToast(String t) async {
    toast = t;
    await _place(240, t.contains("\n") ? 60 : 40, false);
    if (mounted) setState(() => view = _View.toast);
  }

  int curW = AmyOverlay.handleW;

  double get _screenWdp {
    final d = WidgetsBinding.instance.platformDispatcher.displays.first;
    return d.size.width / d.devicePixelRatio;
  }

  /// 改窗口大小，贴在左边时顺便挪回左边（窗口的 x 是从右边算的）
  Future<void> _place(int w, int h, bool drag) async {
    final pos = await FlutterOverlayWindow.getOverlayPosition();
    final sw = _screenWdp;
    left = pos.x + curW / 2 > sw / 2;
    await FlutterOverlayWindow.resizeOverlay(w, h, drag);
    if (left) await FlutterOverlayWindow.moveOverlay(OverlayPosition(sw - w, pos.y));
    curW = w;
  }

  // ---- 长按展开扇形菜单：按住不放，拖到按钮上松手 ----
  Timer? press;
  Offset? downAt;
  int? hover;

  late final _ringItems = <(IconData, String, VoidCallback)>[
    (Icons.home_rounded, '回家', () => _navi(_home, '家')),
    (Icons.work_rounded, '去公司', () => _navi(_office, '公司')),
    (Icons.edit_note, '说一句', () => _go(_View.todo)),
    (Icons.graphic_eq, '录会议', () => _go(_View.record)),
    (Icons.visibility_outlined, '看一看', () => _go(_View.shot)),
    (Icons.terminal, '问 Claude', () => _go(_View.claude)),
  ];

  Offset get _ringCenter => Offset(left ? AmyOverlay.bubble / 2 : AmyOverlay.ringW - AmyOverlay.bubble / 2, AmyOverlay.ringH / 2);

  Offset _ringPos(int i) {
    const r = 135.0;
    final n = _ringItems.length;
    final a = (-78 + 156 * i / (n - 1)) * math.pi / 180;
    return _ringCenter + Offset((left ? 1 : -1) * r * math.cos(a), r * math.sin(a));
  }

  void _down(PointerDownEvent e) {
    if (view != _View.handle && view != _View.bubble) return;
    downAt = e.position;
    // 把手可能被拖到另一边了，按下时刷新一下在哪边
    FlutterOverlayWindow.getOverlayPosition().then((p) => left = p.x + curW / 2 > _screenWdp / 2);
    press?.cancel();
    press = Timer(const Duration(milliseconds: 350), _openRing);
  }

  int? _hit(Offset p) {
    int? h;
    var best = 46.0;
    if ((p - _ringCenter).distance > 36) {
      for (var i = 0; i < _ringItems.length; i++) {
        final d = (p - _ringPos(i)).distance;
        if (d < best) {
          best = d;
          h = i;
        }
      }
    }
    return h;
  }

  void _move(PointerMoveEvent e) {
    if (view == _View.ring) {
      final h = _hit(e.localPosition);
      if (h != hover) {
        if (h != null) HapticFeedback.selectionClick();
        setState(() => hover = h);
      }
    } else if (downAt != null && (e.position - downAt!).distance > 12) {
      press?.cancel(); // 在拖动悬浮窗，不是长按
    }
  }

  void _up(PointerEvent e) {
    press?.cancel();
    downAt = null;
    if (view != _View.ring) return;
    final h = e is PointerUpEvent ? (hover ?? _hit(e.localPosition)) : null;
    hover = null;
    if (h == null) {
      _go(_View.handle); // 点空白/松在空白处：收回把手
    } else {
      _ringItems[h].$3();
    }
  }

  bool _opening = false;
  Future<void> _openRing() async {
    if (downAt == null || _opening || view == _View.ring) return;
    _opening = true;
    idle?.cancel();
    HapticFeedback.mediumImpact();
    hover = null;
    await FlutterOverlayWindow.updateFlag(OverlayFlag.defaultFlag);
    await _place(AmyOverlay.ringW, AmyOverlay.ringH, false);
    _opening = false;
    if (downAt == null) return _go(_View.handle); // 展开前手指已经松了
    if (mounted) setState(() => view = _View.ring);
  }

  /// 导航：先收起，原生那边会让高德自动开始导航，并在导航期间藏起悬浮窗、通知栏留一条
  Future<void> _navi(String place, String name) async {
    await _go(_View.handle);
    try {
      await AmyActions.run({'action': 'navigate', 'place': place, 'name': name});
    } on PlatformException catch (e) {
      await _showToast('⚠️ ${e.message}');
      Future.delayed(const Duration(seconds: 3), () => view == _View.toast ? _go(_View.handle) : null);
    }
  }

  Future<void> _go(_View v) async {
    if (v == _View.claude) _claudeReady.value = false;
    if (v == _View.ring) hover = null;
    idle?.cancel();
    if (v == _View.shot) {
      // 先把悬浮窗藏起来再截，免得截到自己
      _lookPath = _lookErr = null;
      await FlutterOverlayWindow.resizeOverlay(AmyOverlay.handleW, AmyOverlay.handleH, true);
      await FlutterOverlayWindow.setOverlayVisible(visible: false);
      await Future.delayed(const Duration(milliseconds: 350));
      try {
        _lookPath = await AmyActions.capture();
      } on PlatformException catch (e) {
        _lookErr = e.code == 'NEED_A11Y' ? 'NEED_A11Y' : (e.message ?? '截屏失败');
      }
      await FlutterOverlayWindow.setOverlayVisible(visible: true);
    }
    // 圆球和菜单：5 秒没动就缩回贴边小把手
    if (v == _View.menu || v == _View.bubble || v == _View.ring) {
      idle = Timer(const Duration(seconds: 5), () => _go(_View.handle));
    }
    final (w, h, drag) = switch (v) {
      _View.handle => (AmyOverlay.handleW, AmyOverlay.handleH, true),
      _View.bubble => (AmyOverlay.bubble, AmyOverlay.bubble, true),
      _View.ring => (AmyOverlay.ringW, AmyOverlay.ringH, false),
      _View.menu => (AmyOverlay.panelW, AmyOverlay.panelH + (_statusLine() != null ? 22 : 0), false),
      _View.record => (300, 300, false),
      _View.shot => (320, 520, false),
      _ => (320, 460, false),
    };
    // 有输入框的卡片要能弹键盘
    await FlutterOverlayWindow.updateFlag(
      v == _View.todo || v == _View.claude || v == _View.record ? OverlayFlag.focusPointer : OverlayFlag.defaultFlag,
    );
    await _place(w, h, drag);
    if (mounted) setState(() => view = v);
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: _down,
    onPointerMove: _move,
    onPointerUp: _up,
    onPointerCancel: _up,
    child: _body(),
  );

  Widget _body() {
    final close = () => _go(_View.handle);
    return switch (view) {
      _View.handle => GestureDetector(onTap: () => _go(_View.ring), onDoubleTap: _quickLedger, child: _handle()),
      _View.bubble => GestureDetector(onTap: () => _go(_View.menu), onDoubleTap: _quickLedger, child: _bubble()),
      _View.ring => _ring(),
      _View.toast => _box(
        Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Text(toast, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
          ),
        ),
      ),
      _View.menu => _menu(),
      _View.todo => _Card(
        title: '跟艾米说',
        onClose: close,
        child: _TodoBox(api: api, onAskClaude: () => _go(_View.claude), onCollapse: () => _go(_View.handle)),
      ),
      _View.record => _Card(
        title: '录会议',
        onClose: close,
        child: _RecordBox(api: api),
      ),
      _View.shot => _Card(
        title: '看一看',
        onClose: close,
        child: _ShotBox(api: api),
      ),
      _View.claude => _Card(
        title: '问 Claude',
        onClose: close,
        child: _ClaudeBox(api: api),
      ),
    };
  }

  Widget _handle() => Stack(
    clipBehavior: Clip.none,
    children: [
      // 透明的点击区，可见的小条贴着屏幕边
      Positioned.fill(child: Container(color: Colors.transparent)),
      Align(
        alignment: left ? Alignment.centerLeft : Alignment.centerRight,
        child: SizedBox(width: AmyOverlay.barW.toDouble(), height: AmyOverlay.barH.toDouble(), child: _handleBar()),
      ),
      if (_claudeReady.value)
        Positioned(
          top: 18,
          left: left ? 0 : 18,
          right: left ? 18 : 0,
          child: Center(
            child: Container(
              width: 8,
              height: 8,
              decoration: const BoxDecoration(color: Neon.green, shape: BoxShape.circle),
            ),
          ),
        ),
      if (pendingQ > 0)
        Positioned(
          bottom: 18,
          left: left ? 0 : 18,
          right: left ? 18 : 0,
          child: Center(
            child: Text(
              '$pendingQ',
              style: const TextStyle(fontSize: 9, color: Neon.amber, fontWeight: FontWeight.w800),
            ),
          ),
        ),
    ],
  );

  Widget _bubble() => Stack(
    children: [
      Positioned.fill(
        child: Container(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: RadialGradient(colors: [Neon.cyan.withValues(alpha: .55), Neon.surface.withValues(alpha: .92)]),
            border: Border.all(color: _barColor, width: 2),
            boxShadow: [BoxShadow(color: _barColor.withValues(alpha: .45), blurRadius: 8)],
          ),
          child: const Icon(Icons.auto_awesome, color: Colors.white, size: 26),
        ),
      ),
      if (_claudeReady.value)
        const Positioned(top: 4, right: 6, child: CircleAvatar(radius: 4, backgroundColor: Neon.green)),
      if (pendingQ > 0)
        Positioned(
          bottom: 2,
          right: 4,
          child: Text('$pendingQ', style: const TextStyle(fontSize: 11, color: Neon.amber, fontWeight: FontWeight.w800)),
        ),
    ],
  );

  Widget _ring() {
    const b = 48.0;
    final c = _ringCenter;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        for (var i = 0; i < _ringItems.length; i++)
          Positioned(
            left: _ringPos(i).dx - b / 2 - 8,
            top: _ringPos(i).dy - b / 2,
            width: b + 16,
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: Duration(milliseconds: 120 + 25 * i),
              curve: Curves.easeOutBack,
              builder: (_, t, child) => Transform.translate(
                offset: (c - _ringPos(i)) * (1 - t),
                child: Opacity(opacity: t.clamp(0, 1), child: child),
              ),
              child: Column(
                children: [
                  AnimatedScale(
                    scale: hover == i ? 1.18 : 1,
                    duration: const Duration(milliseconds: 90),
                    child: Container(
                      width: b,
                      height: b,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: hover == i ? Neon.cyan : Neon.surface.withValues(alpha: .95),
                        border: Border.all(color: Neon.cyan.withValues(alpha: .8)),
                        boxShadow: [BoxShadow(color: Neon.cyan.withValues(alpha: hover == i ? .6 : .25), blurRadius: 8)],
                      ),
                      child: Icon(_ringItems[i].$1, size: 22, color: hover == i ? Neon.surface : Neon.cyan),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                    decoration: BoxDecoration(color: Colors.black.withValues(alpha: .65), borderRadius: BorderRadius.circular(6)),
                    child: Text(_ringItems[i].$2, style: const TextStyle(fontSize: 10, color: Colors.white)),
                  ),
                ],
              ),
            ),
          ),
        Positioned(
          left: c.dx - AmyOverlay.bubble / 2,
          top: c.dy - AmyOverlay.bubble / 2,
          width: AmyOverlay.bubble.toDouble(),
          height: AmyOverlay.bubble.toDouble(),
          child: _bubble(),
        ),
      ],
    );
  }

  Widget _handleBar() => Container(
    decoration: BoxDecoration(
      color: Neon.surface.withValues(alpha: .85),
      border: Border.all(color: Neon.cyan.withValues(alpha: .7)),
      borderRadius: BorderRadius.circular(9),
      boxShadow: [BoxShadow(color: Neon.cyan.withValues(alpha: .35), blurRadius: 6)],
    ),
    child: Center(
      child: Container(
        width: 3,
        height: 26,
        decoration: BoxDecoration(color: _barColor, borderRadius: BorderRadius.circular(2)),
      ),
    ),
  );

  Widget _menu() {
    Widget btn(IconData i, String label, _View v) => Expanded(
      child: InkWell(
        onTap: () => _go(v),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Badge(
              isLabelVisible: v == _View.claude && _claudeReady.value || v == _View.record && _rec.recording,
              backgroundColor: v == _View.record ? Neon.red : Neon.green,
              smallSize: 8,
              child: Icon(i, size: 22, color: Neon.cyan),
            ),
            const SizedBox(height: 2),
            Text(label, style: const TextStyle(fontSize: 10, color: Neon.text)),
          ],
        ),
      ),
    );
    final close = InkWell(
      onTap: () => _go(_View.handle),
      child: SizedBox(width: 28, child: Icon(left ? Icons.chevron_left : Icons.chevron_right, color: Neon.textDim)),
    );
    final line = _statusLine();
    return _box(
      Column(
        children: [
          if (line != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
              child: Text(
                line,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: Neon.amber),
              ),
            ),
          Expanded(
            child: Row(
              children: [
                if (left) close,
                btn(Icons.edit_note, '说一句', _View.todo),
                btn(Icons.graphic_eq, '录会议', _View.record),
                btn(Icons.visibility_outlined, '看一看', _View.shot),
                btn(Icons.terminal, '问 Claude', _View.claude),
                if (!left) close,
              ],
            ),
          ),
        ],
      ),
    );
  }
}

Widget _box(Widget child) => Container(
  decoration: BoxDecoration(
    color: Neon.surface.withValues(alpha: .97),
    border: Border.all(color: Neon.cyan.withValues(alpha: .6)),
    borderRadius: BorderRadius.circular(16),
  ),
  clipBehavior: Clip.antiAlias,
  child: child,
);

class _Card extends StatelessWidget {
  const _Card({required this.title, required this.onClose, required this.child});
  final String title;
  final VoidCallback onClose;
  final Widget child;
  @override
  Widget build(BuildContext context) => _box(
    Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 6, 4, 0),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.w700, color: Neon.cyan),
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: onClose,
                icon: const Icon(Icons.close, size: 18),
              ),
            ],
          ),
        ),
        Expanded(
          child: Padding(padding: const EdgeInsets.fromLTRB(12, 0, 12, 10), child: child),
        ),
      ],
    ),
  );
}

const _dim = TextStyle(fontSize: 12, color: Neon.textDim);

/// 悬浮窗切到可聚焦后再请求焦点并弹键盘（直接 autofocus 时窗口还不能聚焦）
void _focusLater(FocusNode f) => Future.delayed(const Duration(milliseconds: 350), () {
  f.requestFocus();
  SystemChannels.textInput.invokeMethod('TextInput.show');
});

/// 按住说话：按下开始录，松手交给 onDone（录音文件路径），上滑或太短则取消
class _HoldToTalk extends StatefulWidget {
  const _HoldToTalk({required this.onDone, this.label = '按住说话'});
  final Future<void> Function(String path) onDone;
  final String label;
  @override
  State<_HoldToTalk> createState() => _HoldToTalkState();
}

class _HoldToTalkState extends State<_HoldToTalk> {
  final note = VoiceNote();
  bool down = false, busy = false;
  DateTime? t0;

  Future<void> _start() async {
    if (busy) return;
    try {
      await note.start();
      t0 = DateTime.now();
      setState(() => down = true);
    } catch (_) {}
  }

  Future<void> _end() async {
    if (!down) return;
    setState(() => down = false);
    if (DateTime.now().difference(t0!) < const Duration(milliseconds: 600)) {
      await note.cancel();
      return;
    }
    final p = await note.stop();
    if (p == null) return;
    setState(() => busy = true);
    try {
      await widget.onDone(p);
    } finally {
      File(p).delete().catchError((_) => File(p));
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
    onLongPressStart: (_) => _start(),
    onLongPressEnd: (_) => _end(),
    onLongPressCancel: _end,
    child: AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      height: 40,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: down ? Neon.pink.withValues(alpha: .25) : Neon.cyan.withValues(alpha: .10),
        border: Border.all(color: down ? Neon.pink : Neon.cyan.withValues(alpha: .5)),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          busy
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : Icon(Icons.mic, size: 18, color: down ? Neon.pink : Neon.cyan),
          const SizedBox(width: 6),
          Text(
            busy
                ? '识别中…'
                : down
                ? '松开发送'
                : widget.label,
            style: TextStyle(color: down ? Neon.pink : Neon.cyan),
          ),
        ],
      ),
    ),
  );
}

/// 说一句：一句话（可用输入法语音）→ 服务器解析成生日或手机动作
class _TodoBox extends StatefulWidget {
  const _TodoBox({required this.api, required this.onAskClaude, required this.onCollapse});
  final Api? api;
  final VoidCallback onAskClaude;
  final VoidCallback onCollapse; // 导航等动作：收起悬浮窗，别挡住目标 App
  @override
  State<_TodoBox> createState() => _TodoBoxState();
}

class _TodoBoxState extends State<_TodoBox> {
  final ctl = TextEditingController();
  final focus = FocusNode();
  bool busy = false;
  final results = <String>[];
  String? clip; // 剪贴板里新复制的文字

  @override
  void initState() {
    super.initState();
    _focusLater(focus);
    // 窗口拿到焦点后才能读剪贴板：输入框聚焦时读，另外分几次重试
    focus.addListener(() {
      if (focus.hasFocus) _readClip();
    });
    for (final ms in [600, 1200, 2500]) {
      Future.delayed(Duration(milliseconds: ms), _readClip);
    }
  }

  Future<void> _readClip() async {
    try {
      if (clip != null) return;
      final t = (await AmyActions.clipboard())?.trim() ?? '';
      final sp = await SharedPreferences.getInstance();
      if (t.isEmpty || t == sp.getString('overlay_clip_seen')) return;
      if (mounted) setState(() => clip = t);
    } catch (_) {}
  }

  Future<void> _clipDone() async {
    (await SharedPreferences.getInstance()).setString('overlay_clip_seen', clip ?? '');
    if (mounted) setState(() => clip = null);
  }

  Future<void> _clip(String what) async {
    final t = clip!;
    final a = widget.api;
    if (a == null) return;
    await _clipDone();
    setState(() => busy = true);
    try {
      switch (what) {
        case 'claude':
          _claudePrefill = t;
          widget.onAskClaude();
        case 'summary':
        case 'translate':
          final r = await a.process(what, text: t);
          results.insert(0, r['markdown'] ?? '');
        case 'save':
          await a.saveToFiles(title: t.split('\n').first.characters.take(20).toString(), text: t);
          results.insert(0, '📋 已存到艾米「文件」');
      }
    } catch (e) {
      results.insert(0, '⚠️ $e');
    }
    if (mounted) setState(() => busy = false);
  }

  Widget _clipBox() => Container(
    margin: const EdgeInsets.only(top: 8),
    padding: const EdgeInsets.all(8),
    decoration: BoxDecoration(
      border: Border.all(color: Neon.violet.withValues(alpha: .6)),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Text('📋 刚复制的：', style: _dim),
            const Spacer(),
            InkWell(
              onTap: _clipDone,
              child: const Icon(Icons.close, size: 16, color: Neon.textDim),
            ),
          ],
        ),
        Text(clip!, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final (k, label) in [
              ('claude', '问 Claude'),
              ('summary', '总结'),
              ('translate', '翻译'),
              ('save', '存文件'),
            ])
              ActionChip(
                label: Text(label, style: const TextStyle(fontSize: 12)),
                visualDensity: VisualDensity.compact,
                onPressed: busy ? null : () => _clip(k),
              ),
          ],
        ),
      ],
    ),
  );

  Future<void> _voice(String path) async {
    if (widget.api == null) return;
    try {
      _show(await widget.api!.parseVoice(path));
    } catch (e) {
      results.insert(0, '⚠️ $e');
    }
    if (mounted) setState(() {});
  }

  void _show(Json r) {
    final t = (r['text'] ?? '').toString();
    final created = (r['created'] as List).cast<Json>();
    final qs = (r['questions'] as List).cast<Json>();
    final acts = ((r['actions'] ?? []) as List).cast<Json>();
    // 导航要让艾米在高德里点“开始导航”，大窗口挡在上面会点到自己
    if (acts.any((a) => a['action'] == 'navigate')) widget.onCollapse();
    for (final a in acts) {
      AmyActions.run(a)
          .then(
            (m) => '⚡ $m',
            onError: (e) => '⚠️ ${a['label'] ?? a['action']}：${e is PlatformException ? e.message : e}',
          )
          .then((line) {
            if (mounted) setState(() => results.insert(0, line));
          });
    }
    results.insertAll(0, [
      for (final x in created) '🎂 记住了${x['name']}的生日',
      for (final q in qs) '❓ ${q['question']}（到艾米「待确认」里回答）',
      if (created.isEmpty && qs.isEmpty && acts.isEmpty) t.isEmpty ? '没听清，再说一次？' : '没听懂：“$t”',
    ]);
  }

  Future<void> _send() async {
    final t = ctl.text.trim();
    if (t.isEmpty || busy || widget.api == null) return;
    setState(() => busy = true);
    try {
      final r = await widget.api!.parseText(t);
      _show(r);
      ctl.clear();
    } catch (e) {
      results.insert(0, '⚠️ $e');
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      _HoldToTalk(onDone: _voice, label: '按住说：闹钟、导航、打开 App、记生日…'),
      const SizedBox(height: 8),
      Row(
        children: [
          Expanded(
            child: TextField(
              controller: ctl,
              focusNode: focus,
              minLines: 1,
              maxLines: 3,
              decoration: const InputDecoration(hintText: '或者打字，如“20分钟后提醒我关火”（倒计时）', isDense: true),
              onSubmitted: (_) => _send(),
            ),
          ),
          const SizedBox(width: 6),
          FilledButton(onPressed: busy ? null : _send, child: Text(busy ? '记…' : '记下')),
        ],
      ),
      if (clip != null) _clipBox(),
      const SizedBox(height: 6),
      Expanded(
        child: ListView(
          children: [
            for (final r in results)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: r.length > 60
                    ? MarkdownBody(
                        data: r,
                        selectable: true,
                        styleSheet: MarkdownStyleSheet(p: const TextStyle(fontSize: 13)),
                      )
                    : Text(r, style: const TextStyle(fontSize: 13)),
              ),
          ],
        ),
      ),
    ],
  );
}

String _hm(String iso) {
  final d = DateTime.tryParse(iso)?.toLocal();
  if (d == null) return '';
  return '${d.month}/${d.day} ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}

/// 录会议：在悬浮窗里开始/停止，停止后直接上传生成报告
class _RecordBox extends StatefulWidget {
  const _RecordBox({required this.api});
  final Api? api;
  @override
  State<_RecordBox> createState() => _RecordBoxState();
}

class _RecordBoxState extends State<_RecordBox> {
  MeetingRecorder get rec => _rec;
  // 录音中关掉卡片再打开也记得
  static bool clientMode = false;
  static Json? client;
  static int? speakers;
  List<Json>? clients;
  bool adding = false; // 正在输入新客户名字
  final nameCtl = TextEditingController();
  String msg = '';
  bool uploading = false;
  Timer? tick;

  @override
  void initState() {
    super.initState();
    if (rec.recording) tick = Timer.periodic(const Duration(seconds: 1), (_) => mounted ? setState(() {}) : null);
    _loadClients();
  }

  Future<void> _loadClients() async {
    final api = widget.api ?? await Api.fromSettings();
    try {
      final c = await api?.clients();
      if (mounted) setState(() => clients = c);
    } catch (e) {
      if (mounted) setState(() => msg = '客户列表加载失败：$e');
    }
  }

  Future<void> _addClient() async {
    final name = nameCtl.text.trim();
    if (name.isEmpty) return;
    try {
      final c = await widget.api!.createClient(name);
      setState(() {
        clients = [c, ...?clients];
        client = c;
        adding = false;
        nameCtl.clear();
        msg = '';
      });
    } catch (e) {
      setState(() => msg = '$e');
    }
  }

  @override
  void dispose() {
    tick?.cancel();
    super.dispose();
  }

  Future<void> _start() async {
    if (clientMode && client == null) {
      setState(() => msg = '先选客户，新客户点「＋新客户」');
      return;
    }
    try {
      await rec.start(systemAudio: false);
      tick = Timer.periodic(const Duration(seconds: 1), (_) => mounted ? setState(() {}) : null);
      setState(() => msg = '');
    } catch (e) {
      setState(() => msg = '开始失败：$e。请进艾米的录音页录');
    }
  }

  Future<void> _stop() async {
    tick?.cancel();
    final started = rec.startedAt ?? DateTime.now();
    final (mic, _) = await rec.stop();
    final cl = clientMode ? client : null;
    final dur = rec.elapsed.inMilliseconds / 1000;
    setState(() {
      uploading = true;
      msg = '上传中…';
    });
    try {
      await widget.api!.uploadRecording(
        title:
            '${started.month}月${started.day}日 ${started.hour.toString().padLeft(2, '0')}:${started.minute.toString().padLeft(2, '0')} ${cl?['name'] ?? '自动识别'}',
        template: cl != null ? 'client' : 'auto',
        clientId: cl?['id'],
        speakerCount: speakers,
        source: 'android',
        startedAt: started,
        durationSec: dur,
        micPath: mic,
        onProgress: (p) => mounted ? setState(() => msg = '上传中 ${(p * 100).round()}%') : null,
      );
      await File(mic).delete().catchError((_) => File(mic));
      msg = '已上传，报告生成后在艾米「录音」里看';
    } catch (e) {
      msg = '上传失败：$e（文件留在手机上）';
    }
    if (mounted) setState(() => uploading = false);
  }

  String _fmt(Duration d) =>
      '${d.inMinutes.toString().padLeft(2, '0')}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) => Column(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      Row(
        children: [
          for (final (v, label) in [(false, '自动识别'), (true, '客户会议')]) ...[
            ChoiceChip(
              label: Text(label, style: const TextStyle(fontSize: 12)),
              visualDensity: VisualDensity.compact,
              selected: clientMode == v,
              onSelected: rec.recording || uploading ? null : (_) => setState(() => clientMode = v),
            ),
            const SizedBox(width: 6),
          ],
        ],
      ),
      const SizedBox(height: 6),
      if (!clientMode)
        const Text('录完自动判断是团队沟通还是头脑风暴', style: _dim)
      else if (rec.recording || uploading)
        Text('客户：${client?['name'] ?? ''}', style: const TextStyle(fontSize: 13, color: Neon.cyan))
      else if (adding)
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: nameCtl,
                autofocus: true,
                style: const TextStyle(fontSize: 13),
                decoration: const InputDecoration(isDense: true, hintText: '新客户名字'),
                onSubmitted: (_) => _addClient(),
              ),
            ),
            TextButton(onPressed: _addClient, child: const Text('建档')),
            IconButton(
              icon: const Icon(Icons.close, size: 18),
              onPressed: () => setState(() => adding = false),
            ),
          ],
        )
      else
        SizedBox(
          height: 36,
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: [
              ActionChip(
                avatar: const Icon(Icons.add, size: 16),
                label: const Text('新客户', style: TextStyle(fontSize: 12)),
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(() => adding = true),
              ),
              if (clients == null)
                const Padding(padding: EdgeInsets.all(8), child: Text('加载中…', style: _dim)),
              for (final c in clients ?? <Json>[])
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: ChoiceChip(
                    label: Text(c['name'], style: const TextStyle(fontSize: 12)),
                    visualDensity: VisualDensity.compact,
                    selected: client?['id'] == c['id'],
                    onSelected: (_) => setState(() => client = c),
                  ),
                ),
            ],
          ),
        ),
      if (!rec.recording && !uploading)
        SpeakerPicker(value: speakers, dense: true, onChanged: (v) => setState(() => speakers = v)),
      const SizedBox(height: 6),
      Row(
        children: [
          Text(
            rec.recording ? _fmt(rec.elapsed) : '00:00',
            style: const TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w700,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
          const Spacer(),
          if (rec.recording)
            FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: Neon.red),
              onPressed: _stop,
              icon: const Icon(Icons.stop),
              label: const Text('结束'),
            )
          else
            FilledButton.icon(
              onPressed: uploading || widget.api == null ? null : _start,
              icon: const Icon(Icons.mic),
              label: const Text('开始'),
            ),
        ],
      ),
      if (rec.recording && msg.isEmpty)
        const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text('关掉卡片也会继续录，把手变红表示在录', style: _dim),
        ),
      if (msg.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(msg, style: _dim, maxLines: 2),
        ),
    ],
  );
}

/// 问 Claude：沿用最近一个对话（没有就在 amy 项目里新建），一问一答
class _ClaudeBox extends StatefulWidget {
  const _ClaudeBox({required this.api});
  final Api? api;
  @override
  State<_ClaudeBox> createState() => _ClaudeBoxState();
}

class _ClaudeBoxState extends State<_ClaudeBox> {
  final ctl = TextEditingController();
  final focus = FocusNode();
  List<Json> sessions = [];
  List<String> projects = [];
  Json? session; // null = 新对话
  String newProject = 'amy';
  Json? reply; // 最新一条 assistant 消息
  String? lastQ;
  Timer? poll;
  String? err;

  @override
  void initState() {
    super.initState();
    _init();
    _focusLater(focus);
    if (_claudePrefill != null) {
      ctl.text = _claudePrefill!;
      _claudePrefill = null;
    }
  }

  @override
  void dispose() {
    poll?.cancel();
    super.dispose();
  }

  Future<void> _init() async {
    final a = widget.api;
    if (a == null) return;
    try {
      final st = await a.claudeStatus();
      projects = (st['projects'] as List).cast<String>();
      sessions = await a.claudeSessions();
      if (session == null && sessions.isNotEmpty) {
        session = sessions.first;
        await _refresh();
      }
    } catch (e) {
      err = '$e';
    }
    if (mounted) setState(() {});
  }

  Future<void> _refresh() async {
    final m = await widget.api!.claudeMessages(session!['id']);
    final asst = m.where((x) => x['role'] == 'assistant').toList();
    final q = m.where((x) => x['role'] == 'user').toList();
    reply = asst.isEmpty ? null : asst.last;
    lastQ = q.isEmpty ? null : q.last['text'];
    final active = reply != null && (reply!['status'] == 'pending' || reply!['status'] == 'running');
    poll?.cancel();
    // 卡片开着时自己刷新；关掉后交给把手去盯
    _waitSession = active ? session!['id'] : null;
    if (active) {
      poll = Timer(const Duration(seconds: 2), () => _refresh().then((_) => mounted ? setState(() {}) : null));
    }
  }

  Future<void> _send([String? text]) async {
    final t = (text ?? ctl.text).trim();
    if (t.isEmpty) return;
    try {
      session ??= await widget.api!.claudeCreateSession(newProject, 'edit');
      await widget.api!.claudeSend(session!['id'], t);
      ctl.clear();
      await _refresh();
      // 重新取一次，拿到服务器按第一句话起的标题
      sessions = await widget.api!.claudeSessions();
      session = sessions.firstWhere((x) => x['id'] == session!['id'], orElse: () => session!);
      err = null;
    } catch (e) {
      err = '$e';
    }
    if (mounted) setState(() {});
  }

  Future<void> _voice(String path) async {
    try {
      final t = await widget.api!.transcribe(path);
      if (t.isEmpty) {
        setState(() => err = '没听清，再说一次？');
      } else {
        await _send(t);
      }
    } catch (e) {
      setState(() => err = '$e');
    }
  }

  void _pick(Object v) {
    poll?.cancel();
    setState(() {
      reply = null;
      lastQ = null;
      err = null;
      if (v is Json) {
        session = v;
      } else {
        session = null;
        newProject = v as String;
      }
    });
    if (session != null) _refresh().then((_) => mounted ? setState(() {}) : null);
  }

  String _title(Json s) => s['title'].toString().isEmpty ? '（新对话）' : s['title'];

  @override
  Widget build(BuildContext context) {
    final st = reply?['status'];
    final active = st == 'pending' || st == 'running';
    final steps = (reply?['progress'] ?? '').toString().split('\n').where((l) => l.trim().isNotEmpty).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 切换对话 / 在某个项目里开新对话
        PopupMenuButton<Object>(
          enabled: !active,
          onSelected: _pick,
          itemBuilder: (_) => [
            for (final x in sessions.take(8))
              PopupMenuItem(
                value: x,
                child: Text('${x['project']} · ${_title(x)}', maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
            const PopupMenuDivider(),
            for (final p in projects) PopupMenuItem(value: p, child: Text('＋ 在 $p 里开新对话')),
          ],
          child: Row(
            children: [
              Expanded(
                child: Text(
                  session == null ? '新对话 · $newProject · 可改文件' : '${session!['project']} · ${_title(session!)}',
                  style: _dim,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const Icon(Icons.unfold_more, size: 16, color: Neon.textDim),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: SingleChildScrollView(
            reverse: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (lastQ != null) Text('我：$lastQ', style: const TextStyle(fontSize: 13, color: Neon.cyan)),
                const SizedBox(height: 6),
                if (active)
                  Text(steps.isEmpty ? (st == 'pending' ? '排队中，等 Mac 接收…' : 'Claude 正在思考…') : steps.last, style: _dim),
                if (active) const Text('可以先关掉卡片，回复好了把手会亮绿点', style: _dim),
                if ((reply?['text'] ?? '').toString().isNotEmpty)
                  MarkdownBody(
                    data: reply!['text'],
                    styleSheet: MarkdownStyleSheet(p: const TextStyle(fontSize: 13)),
                  ),
                if (err != null) Text(err!, style: const TextStyle(color: Neon.red, fontSize: 12)),
              ],
            ),
          ),
        ),
        const SizedBox(height: 6),
        if (!active) _HoldToTalk(onDone: _voice, label: '按住说话问 Claude'),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: ctl,
                focusNode: focus,
                minLines: 1,
                maxLines: 3,
                decoration: InputDecoration(hintText: active ? 'Claude 处理中…' : '或者打字', isDense: true),
              ),
            ),
            const SizedBox(width: 6),
            IconButton.filled(onPressed: active ? null : () => _send(), icon: const Icon(Icons.arrow_upward, size: 18)),
          ],
        ),
      ],
    );
  }
}

/// 看截图：取相册里最新一张截图，一键记账 / 总结 / 翻译 / 存文件
class _ShotBox extends StatefulWidget {
  const _ShotBox({required this.api});
  final Api? api;
  @override
  State<_ShotBox> createState() => _ShotBoxState();
}

class _ShotBoxState extends State<_ShotBox> {
  String? path;
  DateTime? time;
  String? err;
  bool busy = false;
  bool auto = false; // 自动截的屏：关卡片时删掉
  bool needA11y = false;
  bool more = false; // 手动选处理方式（默认收起，AI 自动判断）
  final results = <String>[];

  @override
  void initState() {
    super.initState();
    if (_lookPath != null) {
      path = _lookPath;
      time = DateTime.now();
      auto = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _do('auto'));
    } else if (_lookErr == 'NEED_A11Y') {
      needA11y = true;
    } else if (_lookErr != null) {
      err = _lookErr;
    }
  }

  @override
  void dispose() {
    // 截图只在缓存里待到卡片关闭
    if (path != null) File(path!).delete().catchError((_) => File(path!));
    super.dispose();
  }

  Future<void> _load() async {
    needA11y = false;
    err = null;
    setState(() {});
    try {
      final r = await AmyActions.latestScreenshot();
      if (r == null) {
        err = '没找到截图。先截一张屏（比如三指下滑），再点开这里。如果截过了还是看不到，请在艾米设置里重新打开悬浮窗，允许读取照片。';
      } else {
        path = r['path'];
        time = DateTime.fromMillisecondsSinceEpoch(r['time']);
      }
    } on PlatformException catch (e) {
      err = e.message;
    }
    if (mounted) setState(() {});
  }

  Future<void> _do(String what) async {
    final a = widget.api;
    if (a == null || path == null) return;
    setState(() => busy = true);
    try {
      switch (what) {
        case 'auto':
          final r = await a.process('auto', imagePath: path);
          final items = ((r['items'] ?? []) as List).cast<Json>();
          switch (r['kind']) {
            case 'ledger':
              if (items.isEmpty) results.insert(0, '像是账单，但没认出实际付款金额');
              for (final x in items) {
                results.insert(0, await _saveTxn(x));
              }
            default:
              results.insert(0, (r['summary'] ?? '').toString().isEmpty ? '没看出要处理的内容' : r['summary']);
          }
        case 'ledger':
          final r = await a.process('ledger', imagePath: path);
          final items = (r['items'] as List).cast<Json>();
          if (items.isEmpty) results.insert(0, '截图里没看到实际付款或收款');
          for (final x in items) {
            results.insert(0, await _saveTxn(x));
          }
        case 'summary':
        case 'translate':
          final r = await a.process(what, imagePath: path);
          results.insert(0, r['markdown'] ?? '');
        case 'save':
          await a.saveToFiles(title: '截图 ${_hm(time!.toIso8601String())}', path: path);
          results.insert(0, '✅ 已存到艾米「文件」');
      }
    } catch (e) {
      results.insert(0, '⚠️ $e');
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) {
    if (needA11y) {
      return Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('自动截屏需要开一次艾米的无障碍权限', style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          const Text('系统设置 → 无障碍 → 已下载的应用 → 「艾米 · 看一看」→ 打开。\n只用来截屏：截图不进相册，卡片关掉就删除，也不读取屏幕上的其他内容。', style: _dim),
          const SizedBox(height: 12),
          FilledButton(onPressed: AmyActions.openA11ySettings, child: const Text('去开启')),
          const SizedBox(height: 6),
          OutlinedButton(onPressed: _load, child: const Text('先用相册里最新的截图')),
        ],
      );
    }
    if (err != null) return Center(child: Text(err!, style: _dim));
    if (path == null) return const Center(child: CircularProgressIndicator());
    final ago = DateTime.now().difference(time!);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          auto
              ? '刚截的屏幕（不会保存到相册，关掉卡片即删除）'
              : '最新截图 · ${ago.inMinutes < 1
                        ? '刚刚'
                        : ago.inHours < 1
                        ? '${ago.inMinutes} 分钟前'
                        : _hm(time!.toIso8601String())}'
                    '${ago.inMinutes > 30 ? '（比较久了，确认是这张）' : ''}',
          style: _dim,
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: Image.file(File(path!), height: 150, fit: BoxFit.cover, alignment: Alignment.topCenter),
        ),
        const SizedBox(height: 6),
        if (busy && results.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text('艾米在看…', style: TextStyle(color: Neon.cyan)),
          ),
        if (!busy)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              style: TextButton.styleFrom(padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
              onPressed: () => setState(() => more = !more),
              child: Text(more ? '收起' : '不对？换个处理方式', style: const TextStyle(fontSize: 12)),
            ),
          ),
        if (more)
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: [
              for (final (k, label) in [
                ('ledger', '记一笔账'),
                ('summary', '总结'),
                ('translate', '翻译'),
                ('save', '存文件'),
              ])
                ActionChip(
                  label: Text(label, style: const TextStyle(fontSize: 12)),
                  visualDensity: VisualDensity.compact,
                  onPressed: busy ? null : () => _do(k),
                ),
            ],
          ),
        if (busy) const Padding(padding: EdgeInsets.only(top: 6), child: LinearProgressIndicator()),
        const SizedBox(height: 6),
        Expanded(
          child: ListView(
            children: [
              for (final r in results)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: r.length > 60
                      ? MarkdownBody(
                          data: r,
                          selectable: true,
                          styleSheet: MarkdownStyleSheet(p: const TextStyle(fontSize: 13)),
                        )
                      : Text(r, style: const TextStyle(fontSize: 13)),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 写进本机账本（手动记账的同一张表）
Future<String> _saveTxn(Json x) async {
  final cents = ((x['amount'] as num? ?? 0) * 100).round();
  if (cents <= 0) return '⚠️ 金额没认出来';
  final income = x['type'] == 'income';
  final at = DateTime.tryParse((x['time'] ?? '').toString())?.toLocal() ?? DateTime.now();
  final st = LedgerStore.instance;
  await st.db;
  await st.save(
    Txn(
      source: Source.manual,
      type: income ? TxnType.income : TxnType.expense,
      amountCents: cents,
      counterparty: (x['merchant'] ?? '').toString(),
      item: (x['item'] ?? '').toString(),
      category: (x['category'] ?? '其他').toString(),
      catLocked: true,
      note: '截图识别',
      time: at.millisecondsSinceEpoch,
    ),
  );
  return '💰 已记${income ? '收入' : '支出'} ¥${(cents / 100).toStringAsFixed(2)} · ${x['merchant'] ?? ''} · ${x['category'] ?? ''}';
}
