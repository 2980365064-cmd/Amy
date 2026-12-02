import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'theme.dart';

enum AmyMood { idle, listening, thinking, happy, curious, sad }

/// 艾米的状态（主页中央的全息核心据此变色、变速）
class AmyCoreController extends ChangeNotifier {
  AmyCoreController._();
  static final instance = AmyCoreController._();

  AmyMood mood = AmyMood.idle;
  DateTime _talkUntil = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _reactUntil = DateTime.fromMillisecondsSinceEpoch(0);
  AmyMood? _react;

  bool get talking => DateTime.now().isBefore(_talkUntil);

  AmyMood get effectiveMood => _react != null && DateTime.now().isBefore(_reactUntil) ? _react! : mood;

  void setMood(AmyMood m) {
    mood = m;
    _react = null;
    notifyListeners();
  }

  void react(AmyMood m, {int ms = 1600}) {
    _react = m;
    _reactUntil = DateTime.now().add(Duration(milliseconds: ms));
    notifyListeners();
  }

  void talk(Duration d) {
    _talkUntil = DateTime.now().add(d);
    notifyListeners();
  }
}

Color moodColor(AmyMood m) => switch (m) {
      AmyMood.listening => Neon.pink,
      AmyMood.thinking => Neon.violet,
      AmyMood.happy => Neon.green,
      AmyMood.curious => Neon.amber,
      AmyMood.sad => Neon.red,
      AmyMood.idle => Neon.cyan,
    };

/// 全息核心：多层 HUD 光环 + 呼吸光球 + 声波
class AmyCore extends StatefulWidget {
  const AmyCore({super.key, this.onTap});
  final VoidCallback? onTap;
  @override
  State<AmyCore> createState() => _AmyCoreState();
}

class _AmyCoreState extends State<AmyCore> with SingleTickerProviderStateMixin {
  late final AnimationController _ticker =
      AnimationController(vsync: this, duration: const Duration(seconds: 60))..repeat();
  final ctrl = AmyCoreController.instance;
  Color _color = Neon.cyan;
  double _spin = 0; // 累积角度，换速度时不跳
  double _last = 0;
  double _speed = 1;
  double _tapPulse = 0;

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        _tapPulse = 1;
        widget.onTap?.call();
      },
      child: AnimatedBuilder(
        animation: Listenable.merge([_ticker, ctrl]),
        builder: (context, _) {
          final t = _ticker.value * 60; // 秒
          final dt = (t - _last) < 0 ? (t + 60 - _last) : (t - _last);
          _last = t;
          final mood = ctrl.effectiveMood;
          final targetSpeed = switch (mood) {
            AmyMood.thinking => 5.0,
            AmyMood.listening => 2.5,
            AmyMood.happy => 1.8,
            _ => 1.0,
          };
          _speed += (targetSpeed - _speed) * math.min(1, dt * 3);
          _spin += dt * _speed;
          _color = Color.lerp(_color, moodColor(mood), math.min(1, dt * 4))!;
          _tapPulse = math.max(0, _tapPulse - dt * 2.5);
          return CustomPaint(
            painter: _CorePainter(
              t: t,
              spin: _spin,
              color: _color,
              listening: mood == AmyMood.listening,
              talking: ctrl.talking,
              tapPulse: _tapPulse,
            ),
            size: Size.infinite,
          );
        },
      ),
    );
  }
}

class _CorePainter extends CustomPainter {
  _CorePainter({
    required this.t,
    required this.spin,
    required this.color,
    required this.listening,
    required this.talking,
    required this.tapPulse,
  });
  final double t, spin, tapPulse;
  final Color color;
  final bool listening, talking;

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final R = math.min(size.width, size.height) * 0.46;
    Paint stroke(double w, double a, [Color? col]) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = w
      ..color = (col ?? color).withValues(alpha: a);

    // 淡淡的底光
    canvas.drawCircle(
      c,
      R,
      Paint()
        ..shader = RadialGradient(colors: [color.withValues(alpha: .10), Colors.transparent])
            .createShader(Rect.fromCircle(center: c, radius: R)),
    );

    // 声波（倾听时向外扩散）
    if (listening) {
      for (var i = 0; i < 2; i++) {
        final p = ((t * 0.6 + i / 2) % 1);
        canvas.drawCircle(c, R * (0.35 + p * 0.6), stroke(1.2, (1 - p) * .5));
      }
    }

    // 外圈细线 + 12 个刻度
    canvas.drawCircle(c, R * 0.92, stroke(1, .18, Neon.textDim));
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(spin * 0.08);
    for (var i = 0; i < 60; i++) {
      final a = i / 60 * math.pi * 2;
      final long = i % 5 == 0;
      final r1 = R * (long ? 0.86 : 0.89), r2 = R * 0.92;
      canvas.drawLine(Offset(math.cos(a) * r1, math.sin(a) * r1), Offset(math.cos(a) * r2, math.sin(a) * r2),
          stroke(1, long ? .45 : .12, long ? color : Neon.textDim));
    }
    canvas.restore();

    // 一对旋转弧
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(spin * 0.6);
    final arcR = Rect.fromCircle(center: Offset.zero, radius: R * 0.66);
    for (final start in [0.0, math.pi]) {
      canvas.drawArc(arcR, start, 0.9, false, stroke(1.6, .8)..strokeCap = StrokeCap.round);
    }
    canvas.restore();
    canvas.drawCircle(c, R * 0.66, stroke(1, .12, Neon.textDim));

    // 中心光球：呼吸 + 说话时跳动 + 点击脉冲
    final breath = (math.sin(t * 1.6) + 1) / 2;
    final speak = talking ? (math.sin(t * 22) * 0.5 + 0.5) * (math.sin(t * 7.3) * 0.5 + 0.5) : 0.0;
    final coreR = R * (0.20 + breath * 0.015 + speak * 0.05 + tapPulse * 0.05);
    canvas.drawCircle(
      c,
      coreR * 1.6,
      Paint()
        ..shader = RadialGradient(colors: [color.withValues(alpha: .22), Colors.transparent])
            .createShader(Rect.fromCircle(center: c, radius: coreR * 1.6)),
    );
    canvas.drawCircle(
      c,
      coreR,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.3, -0.35),
          colors: [Color.lerp(color, Colors.white, .55)!, color.withValues(alpha: .85), color.withValues(alpha: .55)],
          stops: const [0, .5, 1],
        ).createShader(Rect.fromCircle(center: c, radius: coreR)),
    );
    canvas.drawCircle(c, coreR + 5, stroke(1, .35 + speak * .4));

    // 核心里的“声纹”横条（说话时）
    if (talking) {
      final bars = 9;
      final w = coreR * 1.1;
      for (var i = 0; i < bars; i++) {
        final x = c.dx - w / 2 + w * i / (bars - 1);
        final h = coreR * (0.15 + 0.55 * (math.sin(t * 18 + i * 1.7).abs() * (1 - (i - 4).abs() / 6)));
        canvas.drawLine(Offset(x, c.dy - h / 2), Offset(x, c.dy + h / 2),
            Paint()
              ..color = Neon.bg0.withValues(alpha: .55)
              ..strokeWidth = 3
              ..strokeCap = StrokeCap.round);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _CorePainter old) => true;
}
