import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api.dart';
import '../state.dart';
import '../theme.dart';
import '../widgets/web_view_page.dart';

/// 用浏览器打开书架链接（书架有密码，浏览器里输一次就记住了）
Future<void> openInBrowser(BuildContext context, String url) async {
  final ok = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication).catchError((_) => false);
  if (!ok && context.mounted) {
    Clipboard.setData(ClipboardData(text: url));
    showMsg(context, '没能打开浏览器，链接已复制');
  }
}

/// mkbook 的扩展语法（::: keyfacts / ::: warning …）转成普通 markdown；图片换成可点的卡片链接
String bookToMarkdown(String md) {
  final out = <String>[];
  String? block;
  for (final line in md.split('\n')) {
    final m = RegExp(r'^:::\s*(\w+)?').firstMatch(line);
    if (m != null) {
      block = block == null ? (m[1] ?? 'note') : null;
      if (block != null) out.add('> **${const {'keyfacts': '关键数据', 'warning': '注意', 'note': '说明', 'tip': '提示'}[block] ?? ''}**');
      continue;
    }
    var l = line.replaceAllMapped(RegExp(r'!\[([^\]]*)\]\(([^)]+)\)'), (m) => '[📊 图表：${m[1]}（点击查看）](chart:${m[2]})');
    if (block != null) {
      if (block == 'keyfacts') {
        l = l.replaceFirstMapped(RegExp(r'^- ([^|]+)\|\s*(.*)$'), (m) => '- **${m[1]!.trim()}** ${m[2]}');
      }
      l = '> $l';
    }
    out.add(l);
  }
  return out.join('\n');
}

MarkdownStyleSheet bookStyle(BuildContext context) => MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
  h1: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: Neon.cyan, height: 1.6),
  h2: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: Neon.violet, height: 1.8),
  h3: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Neon.text),
  p: const TextStyle(fontSize: 15, height: 1.7, color: Neon.text),
  a: const TextStyle(color: Neon.cyan),
  listBullet: const TextStyle(color: Neon.cyan),
  tableBorder: TableBorder.all(color: Neon.line),
  tableHead: const TextStyle(fontWeight: FontWeight.w700, color: Neon.cyan),
  tableBody: const TextStyle(color: Neon.text, fontSize: 13),
  tableCellsPadding: const EdgeInsets.all(8),
  blockquoteDecoration: BoxDecoration(color: Neon.glass, border: const Border(left: BorderSide(color: Neon.cyan, width: 3))),
);

/// 书架里的一篇文章
class BookDocPage extends StatefulWidget {
  const BookDocPage({super.key, required this.path, required this.title, required this.url});
  final String path, title, url;
  @override
  State<BookDocPage> createState() => _BookDocPageState();
}

class _BookDocPageState extends State<BookDocPage> {
  Json? doc;

  @override
  void initState() {
    super.initState();
    guard(context, () => AppState.instance.api!.bookDoc(widget.path)).then((d) {
      if (d != null && mounted) setState(() => doc = d);
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.title),
      actions: [
        IconButton(
          tooltip: '看原版排版和图表',
          icon: const Icon(Icons.auto_stories),
          onPressed: () => openInApp(context, widget.url, title: widget.title),
        ),
      ],
    ),
    body: doc == null
        ? const Center(child: CircularProgressIndicator())
        : Markdown(
            data: bookToMarkdown(doc!['body']),
            selectable: true,
            padding: const EdgeInsets.all(16),
            styleSheet: bookStyle(context),
            onTapLink: (_, href, _) {
              if (href == null) return;
              if (href.startsWith('chart:')) {
                openInApp(context, widget.url, title: widget.title);
              } else if (href.startsWith('http')) {
                openInBrowser(context, href);
              }
            },
          ),
  );
}

/// 问书架：基于书架上的分析报告回答，带出处
class AskBooksPage extends StatefulWidget {
  const AskBooksPage({super.key});
  @override
  State<AskBooksPage> createState() => _AskBooksPageState();
}

class _AskBooksPageState extends State<AskBooksPage> {
  final ctl = TextEditingController();
  final qa = <(String, Json?)>[]; // (问题, 回答；null 表示正在答)
  bool busy = false;

  Future<void> _ask([String? q]) async {
    final question = (q ?? ctl.text).trim();
    if (question.isEmpty || busy) return;
    ctl.clear();
    setState(() {
      busy = true;
      qa.insert(0, (question, null));
    });
    final r = await guard(context, () => AppState.instance.api!.askBooks(question));
    if (!mounted) return;
    setState(() {
      busy = false;
      qa[0] = (question, r ?? {'answer': '没问到，稍后再试', 'sources': []});
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('问书架')),
    body: Column(
      children: [
        Expanded(
          child: qa.isEmpty
              ? ListView(
                  padding: const EdgeInsets.all(24),
                  children: [
                    const Text('基于书架上的分析报告回答，每条都标出处。可以这样问：',
                        style: TextStyle(color: Neon.textDim)),
                    const SizedBox(height: 12),
                    for (final s in ['途虎的 AI 总得分 AUC 是多少？', '作弊风险指数应该怎么用？', '哪些岗位的题本需要复查？'])
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: ActionChip(label: Text(s), onPressed: () => _ask(s)),
                      ),
                  ],
                )
              : ListView(
                  reverse: true,
                  padding: const EdgeInsets.all(16),
                  children: [for (final (q, a) in qa) _qa(q, a)],
                ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Row(children: [
              Expanded(
                child: TextField(
                  controller: ctl,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _ask(),
                  decoration: const InputDecoration(hintText: '问书架…', border: OutlineInputBorder(), isDense: true),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(onPressed: busy ? null : _ask, icon: const Icon(Icons.send)),
            ]),
          ),
        ),
      ],
    ),
  );

  Widget _qa(String q, Json? a) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Align(
        alignment: Alignment.centerRight,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(color: Neon.cyan.withValues(alpha: .15), borderRadius: BorderRadius.circular(10)),
          child: Text(q),
        ),
      ),
      const SizedBox(height: 8),
      GlassCard(
        padding: const EdgeInsets.all(12),
        child: a == null
            ? const Row(children: [
                SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                SizedBox(width: 8),
                Text('艾米正在翻书…'),
              ])
            : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                MarkdownBody(data: a['answer'], selectable: true, styleSheet: bookStyle(context)),
                for (final s in (a['sources'] as List).cast<Json>())
                  InkWell(
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => BookDocPage(path: s['path'], title: s['title'], url: s['url'])),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text('[${s['n']}] 《${s['title']}》· ${s['section']}',
                          style: const TextStyle(color: Neon.cyan, fontSize: 12)),
                    ),
                  ),
              ]),
      ),
    ]),
  );
}
