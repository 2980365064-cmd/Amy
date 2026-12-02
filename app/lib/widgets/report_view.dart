import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../theme.dart';

/// 报告按「## 栏目」拆开，每个栏目一张卡片
class ReportSection {
  ReportSection(this.title, this.body);
  final String title;
  final String body;
}

/// 拆报告：去掉开头的「# 标题」，按二级标题切分
(String? title, List<ReportSection>) splitReport(String md) {
  String? title;
  final sections = <ReportSection>[];
  String? cur;
  final buf = StringBuffer();
  void flush() {
    final b = buf.toString().trim();
    if (cur != null || b.isNotEmpty) sections.add(ReportSection(cur ?? '', b));
    buf.clear();
  }

  for (final line in md.split('\n')) {
    final h1 = RegExp(r'^#\s+(.+)').firstMatch(line);
    final h2 = RegExp(r'^##\s+(.+)').firstMatch(line);
    if (h1 != null && title == null && cur == null && buf.toString().trim().isEmpty) {
      title = h1[1]!.trim();
    } else if (h2 != null) {
      flush();
      cur = h2[1]!.trim();
    } else {
      buf.writeln(line.trimRight());
    }
  }
  flush();
  return (title, sections.where((s) => s.body.isNotEmpty || s.title.isNotEmpty).toList());
}

bool isRetro(ReportSection s) => s.title.contains('复盘');

/// 栏目标题 → 图标和颜色
(IconData, Color) sectionStyle(String t) {
  if (t.contains('复盘')) return (Icons.replay_circle_filled_outlined, Neon.violet);
  if (t.contains('结论') || t.contains('概要') || t.contains('总结')) return (Icons.flag_outlined, Neon.cyan);
  if (t.contains('需求') || t.contains('诉求')) return (Icons.list_alt, Neon.amber);
  if (t.contains('方案') || t.contains('决定') || t.contains('商定')) return (Icons.handshake_outlined, Neon.green);
  if (t.contains('顾虑') || t.contains('异议') || t.contains('风险') || t.contains('问题')) {
    return (Icons.help_outline, Neon.red);
  }
  if (t.contains('待办') || t.contains('分工') || t.contains('下一步') || t.contains('跟进')) {
    return (Icons.checklist, Neon.cyan);
  }
  if (t.contains('建议') || t.contains('拓展')) return (Icons.lightbulb_outline, Neon.amber);
  if (t.contains('对比') || t.contains('以往')) return (Icons.compare_arrows, Neon.violet);
  if (t.contains('想法')) return (Icons.tips_and_updates_outlined, Neon.amber);
  return (Icons.article_outlined, Neon.cyan);
}

MarkdownStyleSheet reportStyle(BuildContext context) => MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
  p: const TextStyle(fontSize: 14.5, height: 1.75, color: Neon.text),
  pPadding: const EdgeInsets.only(bottom: 4),
  h3: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Neon.text, height: 2),
  h3Padding: const EdgeInsets.only(top: 6),
  h4: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: Neon.textDim, height: 1.9),
  strong: const TextStyle(fontWeight: FontWeight.w700, color: Neon.text),
  listBullet: const TextStyle(color: Neon.cyan, fontSize: 14.5, height: 1.75),
  listIndent: 20,
  blockSpacing: 10,
  a: TextStyle(color: Neon.cyan.withValues(alpha: .85), fontSize: 11.5, fontWeight: FontWeight.w600),
  blockquote: const TextStyle(fontSize: 14, height: 1.7, color: Neon.textDim),
  blockquotePadding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
  blockquoteDecoration: BoxDecoration(
    color: Neon.glass,
    border: Border(left: BorderSide(color: Neon.cyan.withValues(alpha: .6), width: 3)),
  ),
  tableHead: const TextStyle(fontWeight: FontWeight.w700, color: Neon.cyan, fontSize: 12.5),
  tableBody: const TextStyle(color: Neon.text, fontSize: 12.5, height: 1.55),
  tableHeadAlign: TextAlign.left,
  tableBorder: TableBorder.all(color: Neon.line.withValues(alpha: .7), borderRadius: BorderRadius.circular(8)),
  tableCellsPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
  tableCellsDecoration: const BoxDecoration(color: Colors.white),
  code: TextStyle(fontSize: 12.5, color: Neon.cyan, backgroundColor: Neon.cyan.withValues(alpha: .08)),
  horizontalRuleDecoration: const BoxDecoration(border: Border(top: BorderSide(color: Neon.line))),
);

/// 一个栏目的卡片
class SectionCard extends StatelessWidget {
  const SectionCard({super.key, required this.section, required this.md, this.onTapLink, this.color});
  final ReportSection section;
  final String Function(String) md; // 渲染前加工（如把时间戳变链接）
  final MarkdownTapLinkCallback? onTapLink;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final (icon, c0) = sectionStyle(section.title);
    final c = color ?? c0;
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: Neon.surface.withValues(alpha: .72),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Neon.line),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (section.title.isNotEmpty)
          Container(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: Neon.line.withValues(alpha: .6))),
              gradient: LinearGradient(colors: [c.withValues(alpha: .14), Colors.transparent]),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
            ),
            child: Row(children: [
              Icon(icon, size: 18, color: c),
              const SizedBox(width: 8),
              Expanded(
                child: Text(section.title,
                    style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700, color: c, letterSpacing: .5)),
              ),
            ]),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
          child: MarkdownBody(
            data: md(section.body),
            selectable: true,
            styleSheet: reportStyle(context),
            onTapLink: onTapLink,
          ),
        ),
      ]),
    );
  }
}

/// GDD 复盘：拆成 Good / Do better / Do differently 三张彩色卡
class RetroView extends StatelessWidget {
  const RetroView({super.key, required this.section, required this.md, this.onTapLink});
  final ReportSection section;
  final String Function(String) md;
  final MarkdownTapLinkCallback? onTapLink;

  static const _kinds = [
    ('good', '做得好 · 继续保持', 'Good', Icons.thumb_up_alt_outlined, Neon.green),
    ('better', '可以做得更好', 'Do better', Icons.build_outlined, Neon.amber),
    ('diff', '下次换个做法', 'Do differently', Icons.change_circle_outlined, Neon.violet),
  ];

  @override
  Widget build(BuildContext context) {
    // 按 ### 切三块
    final parts = <String, String>{};
    String? cur;
    final intro = StringBuffer();
    final buf = StringBuffer();
    void flush() {
      if (cur != null) parts[cur] = buf.toString().trim();
      buf.clear();
    }

    for (final line in section.body.split('\n')) {
      final h = RegExp(r'^###\s+(.+)').firstMatch(line);
      if (h != null) {
        flush();
        final t = h[1]!.toLowerCase();
        cur = t.contains('better') || t.contains('更好')
            ? 'better'
            : t.contains('differ') || t.contains('换')
            ? 'diff'
            : 'good';
      } else if (cur == null) {
        intro.writeln(line);
      } else {
        buf.writeln(line);
      }
    }
    flush();
    if (parts.isEmpty) return SectionCard(section: section, md: md, onTapLink: onTapLink);

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (intro.toString().trim().isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(intro.toString().trim().replaceAll(RegExp(r'^（|）$'), ''),
              style: const TextStyle(color: Neon.textDim, fontSize: 12.5)),
        ),
      for (final (key, zh, en, icon, color) in _kinds)
        if (parts[key]?.isNotEmpty == true)
          Container(
            margin: const EdgeInsets.only(bottom: 14),
            decoration: BoxDecoration(
              color: Neon.surface.withValues(alpha: .72),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: color.withValues(alpha: .45)),
              boxShadow: [BoxShadow(color: color.withValues(alpha: .08), blurRadius: 12)],
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Container(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
                decoration: BoxDecoration(
                  gradient: LinearGradient(colors: [color.withValues(alpha: .18), Colors.transparent]),
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(14)),
                ),
                child: Row(children: [
                  Icon(icon, color: color, size: 20),
                  const SizedBox(width: 8),
                  Text(en, style: TextStyle(color: color, fontWeight: FontWeight.w800, fontSize: 15.5)),
                  const SizedBox(width: 8),
                  Text(zh, style: const TextStyle(color: Neon.textDim, fontSize: 12.5)),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                child: MarkdownBody(
                  data: md(parts[key]!),
                  selectable: true,
                  styleSheet: reportStyle(context),
                  onTapLink: onTapLink,
                ),
              ),
            ]),
          ),
    ]);
  }
}
