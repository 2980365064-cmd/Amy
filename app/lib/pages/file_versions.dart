import 'package:flutter/material.dart';

import '../api.dart';
import '../reminders.dart' show fmtTime;
import '../state.dart';
import '../theme.dart';

String _size(num? n) {
  if (n == null) return '';
  if (n < 1024) return '$n B';
  if (n < 1024 * 1024) return '${(n / 1024).toStringAsFixed(1)} KB';
  return '${(n / 1024 / 1024).toStringAsFixed(1)} MB';
}

/// 一份文件的版本历史：对比（和当前版本的文字差异）、下载旧版、恢复成当前版本。
/// 返回 true 表示恢复过，列表需要刷新。
Future<bool> showFileVersions(
  BuildContext context,
  Json file, {
  required Future<void> Function(String vid, String title) onDownload,
}) async {
  final changed = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _VersionsSheet(file: file, onDownload: onDownload),
  );
  return changed == true;
}

class _VersionsSheet extends StatefulWidget {
  const _VersionsSheet({required this.file, required this.onDownload});
  final Json file;
  final Future<void> Function(String vid, String title) onDownload;
  @override
  State<_VersionsSheet> createState() => _VersionsSheetState();
}

class _VersionsSheetState extends State<_VersionsSheet> {
  List<Json>? versions;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final r = await guard(context, () => AppState.instance.api!.fileVersions(widget.file['id']));
    if (mounted) setState(() => versions = r ?? []);
  }

  Future<void> _diff(Json v) async {
    final r = await guard(context, () => AppState.instance.api!.fileVersionDiff(widget.file['id'], v['id']));
    if (r == null || !mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('v${v['n']} → 当前版本  +${r['added']} −${r['removed']}'),
        content: SizedBox(
          width: double.maxFinite,
          child: r['note'] != null
              ? Text(r['note'])
              : (r['diff'] as String).isEmpty
                  ? const Text('文字内容没有差别')
                  : SingleChildScrollView(child: SelectableText.rich(_diffSpan(r['diff']))),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('关闭'))],
      ),
    );
  }

  TextSpan _diffSpan(String diff) => TextSpan(
    style: const TextStyle(fontFamily: 'monospace', fontSize: 12, height: 1.5, color: Neon.text),
    children: [
      for (final line in diff.split('\n'))
        TextSpan(
          text: '$line\n',
          style: line.startsWith('+') && !line.startsWith('+++')
              ? const TextStyle(color: Color(0xFF1E8E3E), backgroundColor: Color(0x141E8E3E))
              : line.startsWith('-') && !line.startsWith('---')
                  ? const TextStyle(color: Color(0xFFD93025), backgroundColor: Color(0x14D93025))
                  : line.startsWith('@@')
                      ? const TextStyle(color: Neon.textDim)
                      : null,
        ),
    ],
  );

  Future<void> _restore(Json v) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('恢复到 v${v['n']}？'),
        content: const Text('当前版本会先存进历史，不会丢。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('恢复')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final r = await guard(context, () => AppState.instance.api!.restoreFileVersion(widget.file['id'], v['id']));
    if (r != null && mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final vs = versions;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(context).size.height * .75),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text('${widget.file['title']} · 版本历史', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          ),
          if (vs == null)
            const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
          else
            Flexible(
              child: ListView(shrinkWrap: true, children: [
                for (final v in vs)
                  ListTile(
                    title: Text('v${v['n']}${v['current'] ? '  · 当前' : ''}'),
                    subtitle: Text('${fmtTime(DateTime.parse(v['saved_at']))} · ${_size(v['size'])}'),
                    trailing: v['current']
                        ? null
                        : Row(mainAxisSize: MainAxisSize.min, children: [
                            IconButton(tooltip: '和当前版本对比', icon: const Icon(Icons.difference_outlined), onPressed: () => _diff(v)),
                            IconButton(
                              tooltip: '下载这个版本',
                              icon: const Icon(Icons.download_outlined),
                              onPressed: () => widget.onDownload(v['id'], '${v['title'] ?? widget.file['title']}'),
                            ),
                            IconButton(tooltip: '恢复成当前版本', icon: const Icon(Icons.restore), onPressed: () => _restore(v)),
                          ]),
                  ),
              ]),
            ),
        ]),
      ),
    );
  }
}
