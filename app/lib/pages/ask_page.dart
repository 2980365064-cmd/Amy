import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../api.dart';
import '../state.dart';
import '../theme.dart';
import 'books_page.dart' show BookDocPage, bookStyle, openInBrowser;
import 'clients_page.dart' show ClientDetailPage;
import 'recording_detail.dart' show RecordingDetailPage;

/// 问艾米：一次问，同时翻录音（报告+逐字稿）、客户档案、归档文件、待办、生日、书架。回答带出处，点出处直接跳过去。
class AskPage extends StatefulWidget {
  const AskPage({super.key, this.initial});
  final String? initial;
  @override
  State<AskPage> createState() => _AskPageState();
}

class _AskPageState extends State<AskPage> {
  final ctl = TextEditingController();
  final qa = <(String, Json?)>[]; // (问题, 回答；null 表示正在答)，最新的在前
  Map<String, dynamic> stats = {};
  bool busy = false;

  static const _icons = {
    'recording': Icons.mic_none,
    'client': Icons.person_outline,
    'file': Icons.description_outlined,
    'book': Icons.menu_book_outlined,
    'todo': Icons.checklist,
    'birthday': Icons.cake_outlined,
  };

  @override
  void initState() {
    super.initState();
    AppState.instance.api!.askStats().then((s) {
      if (mounted) setState(() => stats = s);
    }).catchError((_) {});
    if (widget.initial != null) WidgetsBinding.instance.addPostFrameCallback((_) => _ask(widget.initial));
  }

  @override
  void dispose() {
    ctl.dispose();
    super.dispose();
  }

  Future<void> _ask([String? q]) async {
    final question = (q ?? ctl.text).trim();
    if (question.isEmpty || busy) return;
    // 最近 3 轮已答完的对话，让“那他呢”“上次那个”这类追问能接上
    final history = [
      for (final (hq, ha) in qa.where((e) => e.$2 != null).take(3).toList().reversed) {'q': hq, 'a': ha!['answer']},
    ];
    ctl.clear();
    setState(() {
      busy = true;
      qa.insert(0, (question, null));
    });
    final r = await guard(context, () => AppState.instance.api!.ask(question, history));
    if (!mounted) return;
    setState(() {
      busy = false;
      qa[0] = (question, r ?? {'answer': '没问到，稍后再试', 'sources': []});
    });
  }

  Future<void> _openSource(Json s) async {
    final nav = Navigator.of(context);
    switch (s['type']) {
      case 'recording':
        nav.push(MaterialPageRoute(builder: (_) => RecordingDetailPage(id: s['id'])));
      case 'client':
        nav.push(MaterialPageRoute(builder: (_) => ClientDetailPage(id: s['id'])));
      case 'book':
        nav.push(MaterialPageRoute(
            builder: (_) => BookDocPage(path: s['path'], title: s['title'], url: s['url'])));
      case 'file':
        final url = await guard(context, () => AppState.instance.api!.fileViewUrl(s['id']));
        if (url != null && mounted) await openInBrowser(context, url);
      default:
        showMsg(context, '${s['type_label']}在对应页面里查看');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('问艾米')),
    body: Column(
      children: [
        Expanded(
          child: qa.isEmpty
              ? ListView(
                  padding: const EdgeInsets.all(24),
                  children: [
                    Text(
                      stats.isEmpty
                          ? '录音、文件、客户档案、待办、生日、书架，都能问。每条回答都标出处。'
                          : '正在检索：${stats.entries.map((e) => '${e.key} ${e.value} 段').join(' · ')}',
                      style: const TextStyle(color: Neon.textDim),
                    ),
                    const SizedBox(height: 12),
                    for (final s in [
                      '我最近答应了别人什么事？',
                      '某某客户上次提的最大顾虑是什么？',
                      '上周的会议有哪些待跟进的？',
                      '之前那份方案里报价是多少？',
                      '妈妈喜欢什么礼物？',
                    ])
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: ActionChip(label: Text(s), onPressed: () => ctl.text = s),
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
                  decoration: const InputDecoration(hintText: '问点什么…', border: OutlineInputBorder(), isDense: true),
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
                Text('艾米正在翻资料…'),
              ])
            : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                MarkdownBody(data: a['answer'], selectable: true, styleSheet: bookStyle(context)),
                for (final s in (a['sources'] as List).cast<Json>())
                  InkWell(
                    onTap: () => _openSource(s),
                    child: Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Icon(_icons[s['type']] ?? Icons.article_outlined, size: 14, color: Neon.cyan),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '[${s['n']}] ${s['title']} · ${s['section']}'
                            '${(s['date'] ?? '').toString().isEmpty ? '' : ' · ${s['date']}'}',
                            style: const TextStyle(color: Neon.cyan, fontSize: 12),
                          ),
                        ),
                      ]),
                    ),
                  ),
              ]),
      ),
    ]),
  );
}
