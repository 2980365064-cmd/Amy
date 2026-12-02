import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 浅色主题（类名沿用 Neon，免得全项目改名）：暖白底、白卡片、沉稳的蓝做强调色
class Neon {
  static const bg0 = Color(0xFFF3F4F6);
  static const bg1 = Color(0xFFF8F8F7);
  static const cyan = Color(0xFF2F6FDE); // 主强调色（历史名字）
  // 辅助色降低饱和度，只用来表达含义（支出/收入/提醒），不做装饰
  static const violet = Color(0xFF5B5FA8);
  static const pink = Color(0xFFD0507A);
  static const green = Color(0xFF1E9461);
  static const amber = Color(0xFFB7791F);
  static const red = Color(0xFFD64550);
  static const text = Color(0xFF1D2330);
  static const textDim = Color(0xFF6B7280);
  static const glass = Color(0x0A1D2330);
  static const line = Color(0xFFE5E7EB);
  static const surface = Colors.white;

  static const gradient = LinearGradient(colors: [cyan, violet], begin: Alignment.topLeft, end: Alignment.bottomRight);

  static List<BoxShadow> glow(Color c, {double blur = 18, double opacity = .45}) =>
      [BoxShadow(color: c.withValues(alpha: opacity * .18), blurRadius: blur * .6, spreadRadius: -2)];

  static ThemeData theme() {
    const scheme = ColorScheme.light(
      primary: cyan,
      onPrimary: Colors.white,
      secondary: violet,
      onSecondary: Colors.white,
      tertiary: pink,
      error: red,
      surface: bg1,
      surfaceContainerLowest: Colors.white,
      surfaceContainerLow: Colors.white,
      surfaceContainer: Color(0xFFF1F2F4),
      surfaceContainerHigh: Color(0xFFECEEF1),
      onSurface: text,
      surfaceContainerHighest: Color(0xFFE6E8EC),
      primaryContainer: Color(0xFFE3ECFB),
      onPrimaryContainer: cyan,
      tertiaryContainer: Color(0xFFFBE7EE),
      errorContainer: Color(0xFFFDE8EA),
      outline: line,
      outlineVariant: Color(0xFFEEF0F3),
    );
    final base = ThemeData(colorScheme: scheme, useMaterial3: true, brightness: Brightness.light);
    return base.copyWith(
      visualDensity: VisualDensity.compact,
      scaffoldBackgroundColor: Colors.transparent,
      splashFactory: InkSparkle.splashFactory,
      canvasColor: bg1,
      textTheme: base.textTheme.apply(bodyColor: text, displayColor: text),
      appBarTheme: const AppBarTheme(
        systemOverlayStyle: SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: Brightness.dark,
          statusBarBrightness: Brightness.light,
          systemNavigationBarColor: Colors.white,
          systemNavigationBarIconBrightness: Brightness.dark,
        ),
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: text),
      ),
      cardTheme: CardThemeData(
        color: surface,
        elevation: 0,
        margin: const EdgeInsets.symmetric(vertical: 4),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: const BorderSide(color: line)),
      ),
      listTileTheme: const ListTileThemeData(
        iconColor: cyan,
        textColor: text,
        dense: true,
        visualDensity: VisualDensity.compact,
        minVerticalPadding: 6,
        contentPadding: EdgeInsets.symmetric(horizontal: 12),
      ),
      dividerTheme: const DividerThemeData(color: line),
      inputDecorationTheme: InputDecorationTheme(
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        filled: true,
        fillColor: Colors.white,
        labelStyle: const TextStyle(color: textDim),
        hintStyle: const TextStyle(color: textDim),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: line)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: line)),
        focusedBorder:
            OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: cyan, width: 1.4)),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: cyan,
          foregroundColor: Colors.white,
          textStyle: const TextStyle(fontWeight: FontWeight.w600, letterSpacing: .5),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: cyan,
          side: const BorderSide(color: line),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        ),
      ),
      textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: cyan)),
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: Colors.white,
        selectedColor: cyan.withValues(alpha: .12),
        side: const BorderSide(color: line),
        labelStyle: const TextStyle(color: text),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          side: const WidgetStatePropertyAll(BorderSide(color: line)),
          backgroundColor: WidgetStateProperty.resolveWith(
              (s) => s.contains(WidgetState.selected) ? cyan.withValues(alpha: .12) : Colors.white),
          foregroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? cyan : text),
        ),
      ),
      checkboxTheme: CheckboxThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        side: const BorderSide(color: cyan, width: 1.4),
        fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? cyan : Colors.transparent),
        checkColor: const WidgetStatePropertyAll(Colors.white),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.white : textDim),
        trackColor: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected) ? cyan : const Color(0xFFE5E7EB)),
        trackOutlineColor: const WidgetStatePropertyAll(line),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(color: cyan, linearTrackColor: Color(0xFFDCE6F8)),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        backgroundColor: cyan,
        foregroundColor: Colors.white,
        shape: CircleBorder(),
        elevation: 2,
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
          side: BorderSide(color: line),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22), side: const BorderSide(color: line)),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: Colors.white,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: const BorderSide(color: line)),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: const Color(0xFF2B313D),
        contentTextStyle: const TextStyle(color: Colors.white),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: const BorderSide(color: line)),
      ),
      tabBarTheme: const TabBarThemeData(
        tabAlignment: TabAlignment.fill,
        labelColor: cyan,
        unselectedLabelColor: textDim,
        indicatorColor: cyan,
        dividerColor: line,
        labelPadding: EdgeInsets.zero,
        labelStyle: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        unselectedLabelStyle: TextStyle(fontSize: 15),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        indicatorColor: cyan.withValues(alpha: .12),
        shadowColor: Colors.black12,
        elevation: 3,
        height: 60,
        labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
            fontSize: 11,
            letterSpacing: .3,
            color: s.contains(WidgetState.selected) ? cyan : textDim,
            fontWeight: s.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w400)),
        iconTheme: WidgetStateProperty.resolveWith(
            (s) => IconThemeData(color: s.contains(WidgetState.selected) ? cyan : textDim, size: 24)),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: Colors.white,
        indicatorColor: cyan.withValues(alpha: .16),
        selectedIconTheme: const IconThemeData(color: cyan),
        unselectedIconTheme: const IconThemeData(color: textDim),
        selectedLabelTextStyle: const TextStyle(color: cyan, fontWeight: FontWeight.w700),
        unselectedLabelTextStyle: const TextStyle(color: textDim),
      ),
      badgeTheme: const BadgeThemeData(backgroundColor: pink, textColor: Colors.white),
    );
  }
}

/// 全局背景：浅色纯底
class NeonBackground extends StatelessWidget {
  const NeonBackground({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(children: [
      const Positioned.fill(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Neon.bg1, Neon.bg1]),
          ),
        ),
      ),
      Positioned.fill(child: child),
    ]);
  }
}

/// 白卡片 + 细描边 + 很淡的阴影
class GlassCard extends StatelessWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.margin = const EdgeInsets.symmetric(vertical: 4),
    this.glowColor,
    this.radius = 14,
    this.onTap,
  });
  final Widget child;
  final EdgeInsets padding;
  final EdgeInsets margin;
  final Color? glowColor;
  final double radius;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    // glowColor 只让描边带一点颜色，用来标出“需要注意”的卡片
    final border = glowColor == null ? Neon.line : glowColor!.withValues(alpha: .45);
    return Padding(
      padding: margin,
      child: Material(
        color: Neon.surface,
        elevation: .6,
        shadowColor: const Color(0x22000000),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius), side: BorderSide(color: border)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(onTap: onTap, child: Padding(padding: padding, child: child)),
      ),
    );
  }
}

/// 发光渐变文字（标题用）
class GlowText extends StatelessWidget {
  const GlowText(this.text, {super.key, this.size = 24, this.weight = FontWeight.w800, this.spacing = 2});
  final String text;
  final double size;
  final FontWeight weight;
  final double spacing;
  @override
  Widget build(BuildContext context) =>
      Text(text, style: TextStyle(fontSize: size, fontWeight: weight, letterSpacing: spacing > 2 ? spacing : 0.5, color: Neon.text));
}

/// 页面标题栏：发光标题 + 副标题
PreferredSizeWidget neonAppBar(String title, {String? subtitle, List<Widget>? actions, PreferredSizeWidget? bottom}) =>
    AppBar(
      toolbarHeight: subtitle == null ? 52 : 62,
      title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        GlowText(title, size: 20, weight: FontWeight.w700),
        if (subtitle != null) Text(subtitle, style: const TextStyle(fontSize: 12, color: Neon.textDim)),
      ]),
      actions: actions,
      bottom: bottom,
    );

/// 圆形发光大按钮
class NeonOrbButton extends StatefulWidget {
  const NeonOrbButton({
    super.key,
    required this.icon,
    this.size = 84,
    this.active = false,
    this.activeColor = Neon.pink,
    this.onTap,
    this.onLongPressStart,
    this.onLongPressEnd,
    this.child,
  });
  final IconData icon;
  final double size;
  final bool active;
  final Color activeColor;
  final VoidCallback? onTap;
  final VoidCallback? onLongPressStart;
  final VoidCallback? onLongPressEnd;
  final Widget? child;

  @override
  State<NeonOrbButton> createState() => _NeonOrbButtonState();
}

class _NeonOrbButtonState extends State<NeonOrbButton> with SingleTickerProviderStateMixin {
  late final AnimationController _spin = AnimationController(vsync: this, duration: const Duration(seconds: 6))..repeat();

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.active ? widget.activeColor : Neon.cyan;
    final s = widget.size;
    return GestureDetector(
      onTap: widget.onTap,
      onLongPressStart: widget.onLongPressStart == null ? null : (_) => widget.onLongPressStart!(),
      onLongPressEnd: widget.onLongPressEnd == null ? null : (_) => widget.onLongPressEnd!(),
      onLongPressCancel: widget.onLongPressEnd,
      child: AnimatedScale(
        scale: widget.active ? 1.12 : 1,
        duration: const Duration(milliseconds: 200),
        child: SizedBox(
          width: s + 24,
          height: s + 24,
          child: Stack(alignment: Alignment.center, children: [
            if (widget.active)
              AnimatedBuilder(
                animation: _spin,
                builder: (_, _) => Transform.rotate(
                  angle: _spin.value * 2 * math.pi * 3,
                  child: CustomPaint(size: Size(s + 22, s + 22), painter: _ArcPainter(c)),
                ),
              ),
            Container(
              width: s,
              height: s,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: c.withValues(alpha: widget.active ? .22 : .12),
                border: Border.all(color: c.withValues(alpha: .7), width: 1.2),
              ),
              child: widget.child ?? Icon(widget.icon, color: c, size: s * .42),
            ),
          ]),
        ),
      ),
    );
  }
}

class _ArcPainter extends CustomPainter {
  _ArcPainter(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final r = Offset.zero & size;
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..color = color.withValues(alpha: .85);
    canvas.drawArc(r.deflate(1), 0, 1.1, false, p);
    canvas.drawArc(r.deflate(1), math.pi, 1.1, false, p);
    p
      ..strokeWidth = 1
      ..color = color.withValues(alpha: .25);
    canvas.drawArc(r.deflate(1), 0, math.pi * 2, false, p);
  }

  @override
  bool shouldRepaint(covariant _ArcPainter old) => old.color != color;
}

/// HUD 风格的小标签：● 文字
class StatusDot extends StatefulWidget {
  const StatusDot({super.key, required this.label, this.color = Neon.green});
  final String label;
  final Color color;
  @override
  State<StatusDot> createState() => _StatusDotState();
}

class _StatusDotState extends State<StatusDot> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))..repeat(reverse: true);
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          color: widget.color.withValues(alpha: .08),
          border: Border.all(color: widget.color.withValues(alpha: .4)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          FadeTransition(
            opacity: Tween(begin: .35, end: 1.0).animate(_c),
            child: Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                  shape: BoxShape.circle, color: widget.color, boxShadow: Neon.glow(widget.color, blur: 8, opacity: .9)),
            ),
          ),
          const SizedBox(width: 6),
          Text(widget.label, style: TextStyle(fontSize: 11, color: widget.color, letterSpacing: 1.5)),
        ]),
      );
}

/// 分组小标题：── 标题 ──
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key, this.color = Neon.cyan});
  final String text;
  final Color color; // 保留参数兼容，统一用青色
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(2, 14, 2, 6),
        child: Row(children: [
          Container(width: 2, height: 12, color: Neon.cyan),
          const SizedBox(width: 8),
          Text(text, style: const TextStyle(color: Neon.textDim, fontWeight: FontWeight.w600, fontSize: 13, letterSpacing: .5)),
        ]),
      );
}
