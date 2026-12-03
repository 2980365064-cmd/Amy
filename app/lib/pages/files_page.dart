import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:path_provider/path_provider.dart';

import '../api.dart';
import '../reminders.dart';
import '../state.dart';
import '../theme.dart';
import 'books_page.dart' show openInBrowser;
import 'file_versions.dart';
import 'clients_page.dart' show pickClient;
import '../widgets/web_view_page.dart';

const fileSourceText = {
  'claude_code': 'Claude Code',
  'claude_web': 'claude.ai 下载',
  'artifact': 'Artifact',
  'manual': '手动',
};

class FilesPage extends StatefulWidget {
  const FilesPage({super.key});
  @override
  State<FilesPage> createState() => _FilesPageState();
}

class _FilesPageState extends State<FilesPage> {
  final st = AppState.instance;
  List<Json> files = [];
  String? source;
  String? project;            // null = 全部项目；'-' = 没有项目的
  List<Json> projects = [];
  final search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (st.api == null) return;
    final r = await guard(context, () => st.api!.files(source: source, q: search.text.trim(), project: project));
    if (r != null && mounted) setState(() => files = r);
    st.api!.fileProjects().then((p) {
      if (mounted) setState(() => projects = p);
    }).catchError((_) {});
  }

  bool _isText(Json f) => RegExp(r'\.(md|txt|csv|json)$', caseSensitive: false).hasMatch(f['filename'] ?? '');

  Future<String?> _download(Json f, {String? vid, String? name}) async {
    final dir = Platform.isMacOS
        ? Directory('${Platform.environment['HOME']}/Downloads/艾米')
        : Directory('${(await getApplicationDocumentsDirectory()).path}/files');
    await dir.create(recursive: true);
    final path = '${dir.path}/${name ?? f['title']}';
    if (!mounted) return null;
    final ok = await guard(context, () async {
      if (vid != null) {
        await st.api!.downloadFileVersion(f['id'], vid, path);
      } else {
        await st.api!.downloadFile(f['id'], path);
      }
      return true;
    });
    return ok == true ? path : null;
  }

  /// 点开直接看：md/txt 用原生排版；其余（网页报告、Word、Excel、PPT、PDF）在艾米内嵌网页里看
  Future<void> _open(Json f) async {
    if (f['filename'] == null) {
      if (f['origin_url'] != null) await openInBrowser(context, f['origin_url']);  // claude.ai 要登录，用浏览器
      return;
    }
    if (_isText(f)) {
      final path = await _download(f);
      if (path == null || !mounted) return;
      final text = await File(path).readAsString();
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => Scaffold(
            appBar: AppBar(title: Text(f['title'])),
            body: f['filename'].toString().endsWith('.md')
                ? Markdown(data: text, selectable: true)
                : SingleChildScrollView(padding: const EdgeInsets.all(16), child: SelectableText(text)),
          ),
        ),
      );
      return;
    }
    final url = await guard(context, () => st.api!.fileViewUrl(f['id']));
    if (url != null && mounted) await openInApp(context, url, title: f['title']);
  }

  /// 艾米猜的客户：一键放进去，或者 ✕ 以后不再提示
  Future<void> _acceptSuggest(Json f) async {
    final c = f['suggest_client'] as Json;
    final r = await guard(context, () => st.api!.patchFile(f['id'], {'client_id': c['id']}));
    if (r == null || !mounted) return;
    showMsg(context, '已放进「${c['name']}」的分析报告，约 1 分钟后同步到书架');
    _load();
  }

  Future<void> _dismissSuggest(Json f) async {
    await guard(context, () => st.api!.patchFile(f['id'], {'dismiss_suggest': f['suggest_client']['id']}));
    _load();
  }

  /// 书架同步状态：等待 / 已在书架（点开）/ 失败（点看原因）
  Widget? _shelfStatus(Json f) {
    if (f['client_name'] == null) return null;
    final (IconData icon, Color color, String text) = switch (f['shelf_state']) {
      'published' => (Icons.check_circle, Neon.cyan, '已在书架 · 点开查看'),
      'failed' => (Icons.error_outline, Colors.redAccent, '同步到书架失败 · 点看原因'),
      _ => (Icons.schedule, Neon.textDim, '等待同步到书架（Mac 开着时约 1 分钟）'),
    };
    return InkWell(
      onTap: switch (f['shelf_state']) {
        'published' => () => openInApp(context, f['shelf_url'], title: f['title']),
        'failed' => () => showDialog(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('同步到书架失败'),
            content: SingleChildScrollView(child: SelectableText(f['shelf_error'] ?? '未知原因')),
            actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('知道了'))],
          ),
        ),
        _ => null,
      },
      child: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Row(children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 4),
          Flexible(child: Text('📁 ${f['client_name']} · $text', style: TextStyle(fontSize: 12, color: color))),
        ]),
      ),
    );
  }

  Widget _suggest(Json f) => Padding(
    padding: const EdgeInsets.only(top: 4),
    child: Wrap(spacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
      ActionChip(
        avatar: const Icon(Icons.lightbulb_outline, size: 16, color: Neon.cyan),
        label: Text('放进「${f['suggest_client']['name']}」？'),
        visualDensity: VisualDensity.compact,
        onPressed: () => _acceptSuggest(f),
      ),
      IconButton(
        tooltip: '不是这个客户',
        visualDensity: VisualDensity.compact,
        icon: const Icon(Icons.close, size: 16, color: Neon.textDim),
        onPressed: () => _dismissSuggest(f),
      ),
    ]),
  );

  Future<void> _saveLocal(Json f) async {
    final path = await _download(f);
    if (path == null || !mounted) return;
    if (Platform.isMacOS) {
      await Process.run('open', ['-R', path]);
    } else {
      showMsg(context, '已保存到 $path');
    }
  }

  Future<void> _showVersions(Json f) async {
    final changed = await showFileVersions(context, f, onDownload: (vid, title) async {
      final path = await _download(f, vid: vid, name: 'v-$title');
      if (path == null || !mounted) return;
      if (Platform.isMacOS) {
        await Process.run('open', ['-R', path]);
      } else {
        showMsg(context, '已保存到 $path');
      }
    });
    if (changed && mounted) _load();
  }

  /// 按时间分组的小标题
  String _group(String iso) {
    final t = DateTime.parse(iso).toLocal(), n = DateTime.now();
    final d = DateTime(n.year, n.month, n.day).difference(DateTime(t.year, t.month, t.day)).inDays;
    if (d <= 0) return '今天';
    if (d == 1) return '昨天';
    if (d < 7) return '本周';
    if (d < 31) return '本月';
    return '更早';
  }

  /// 选一个客户，把这份报告放进他的「分析报告」
  Future<void> _toClient(Json f) async {
    final c = await pickClient(context);
    if (c == null || !mounted) return;
    final r = await guard(context, () => st.api!.patchFile(f['id'], {'client_id': c['id']}));
    if (r == null || !mounted) return;
    showMsg(context, '已放进「${c['name']}」的分析报告，约 1 分钟后同步到书架');
    _load();
  }

  Future<void> _removeClient(Json f) async {
    final r = await guard(context, () => st.api!.patchFile(f['id'], {'client_id': ''}));
    if (r != null && mounted) {
      showMsg(context, '已从「${f['client_name']}」的分析报告里拿出');
      _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: neonAppBar('Claude 文件'),
      body: st.api == null
          ? const NotConfigured()
          : Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                child: TextField(
                  controller: search,
                  decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: '搜索文件名、路径、项目、正文内容'),
                  onSubmitted: (_) => _load(),
                ),
              ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Row(children: [
                  for (final e in {null: '全部', ...fileSourceText}.entries)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(e.value),
                        selected: source == e.key,
                        onSelected: (_) {
                          setState(() => source = e.key);
                          _load();
                        },
                      ),
                    ),
                ]),
              ),
              if (projects.where((p) => p['project'] != '').isNotEmpty)
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                  child: Row(children: [
                    for (final e in [
                      (null, '全部项目'),
                      for (final p in projects) (p['project'] == '' ? '-' : p['project'] as String, '${p['project'] == '' ? '无项目' : p['project']} ${p['count']}'),
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          avatar: e.$1 == null ? const Icon(Icons.folder_open, size: 16) : null,
                          label: Text(e.$2),
                          selected: project == e.$1,
                          onSelected: (_) {
                            setState(() => project = e.$1);
                            _load();
                          },
                        ),
                      ),
                  ]),
                ),
              Expanded(
                child: RefreshIndicator(
                  onRefresh: _load,
                  child: files.isEmpty
                      ? ListView(children: const [
                          Padding(
                            padding: EdgeInsets.all(48),
                            child: Text('还没有归档的文件。\nMac 端的艾米会自动收集 Claude 生成的文档。', textAlign: TextAlign.center),
                          )
                        ])
                      : ListView(padding: const EdgeInsets.symmetric(horizontal: 12), children: [
                          for (final (i, f) in files.indexed) ...[
                            if (i == 0 || _group(files[i - 1]['updated_at']) != _group(f['updated_at']))
                              Padding(
                                padding: const EdgeInsets.fromLTRB(4, 10, 0, 2),
                                child: Text(_group(f['updated_at']), style: const TextStyle(fontSize: 12, color: Neon.textDim)),
                              ),
                            GlassCard(
                              padding: EdgeInsets.zero,
                              margin: const EdgeInsets.symmetric(vertical: 4),
                              child: ListTile(
                              leading: Icon(f['filename'] == null ? Icons.link : Icons.description_outlined),
                              title: Text(f['title'], maxLines: 1, overflow: TextOverflow.ellipsis),
                              subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                Text([
                                  fileSourceText[f['source']] ?? f['source'],
                                  if (f['project'] != null) f['project'],
                                  fmtTime(DateTime.parse(f['updated_at'])),
                                ].join(' · ')),
                                if (f['snippet'] != null)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: Text(f['snippet'], maxLines: 2, overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 12, color: Neon.cyan)),
                                  ),
                                if ((f['versions'] ?? 1) > 1)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: ActionChip(
                                      avatar: const Icon(Icons.history, size: 14),
                                      label: Text('${f['versions']} 个版本'),
                                      visualDensity: VisualDensity.compact,
                                      onPressed: () => _showVersions(f),
                                    ),
                                  ),
                                ?_shelfStatus(f),
                                if (f['suggest_client'] != null) _suggest(f),
                              ]),
                              onTap: () => _open(f),
                              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                              IconButton(
                                tooltip: f['client_name'] == null ? '放进客户分析报告' : '换一个客户',
                                icon: Icon(f['client_name'] == null ? Icons.drive_file_move_outline : Icons.folder_shared,
                                    color: f['client_name'] == null ? null : Neon.cyan),
                                onPressed: () => _toClient(f),
                              ),
                              PopupMenuButton<String>(
                                onSelected: (v) async {
                                  if (v == 'open') _open(f);
                                  if (v == 'save') _saveLocal(f);
                                  if (v == 'client') _toClient(f);
                                  if (v == 'versions') _showVersions(f);
                                  if (v == 'unclient') _removeClient(f);
                                  if (v == 'delete') {
                                    await guard(context, () => st.api!.deleteFile(f['id']));
                                    _load();
                                  }
                                },
                                itemBuilder: (_) => [
                                  const PopupMenuItem(value: 'open', child: Text('查看')),
                                  if (f['filename'] != null) const PopupMenuItem(value: 'save', child: Text('下载到本机')),
                                  if ((f['versions'] ?? 1) > 1) const PopupMenuItem(value: 'versions', child: Text('版本历史')),
                                  const PopupMenuItem(value: 'client', child: Text('放进客户分析报告…')),
                                  if (f['client_name'] != null)
                                    PopupMenuItem(value: 'unclient', child: Text('从「${f['client_name']}」拿出')),
                                  const PopupMenuItem(value: 'delete', child: Text('删除')),
                                ],
                              ),
                              ]),
                            )),
                          ],
                        ]),
                ),
              ),
            ]),
    );
  }
}
