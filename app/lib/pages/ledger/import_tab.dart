import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../ledger/model.dart';
import '../../ledger/parser.dart';
import '../../ledger/store.dart';
import '../../theme.dart';
import 'common.dart';

class ImportTab extends StatefulWidget {
  const ImportTab(this.c, {super.key});
  final LedgerController c;
  @override
  State<ImportTab> createState() => _ImportTabState();
}

class _ImportTabState extends State<ImportTab> {
  LedgerController get c => widget.c;
  Map<String, int> coverage = {};
  List<ImportLog> history = [];
  int _seen = -1;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    _seen = c.store.version;
    final s = c.store;
    final cov = await s.coverage();
    final h = await s.imports();
    if (!mounted) return;
    setState(() {
      coverage = cov;
      history = h;
    });
  }

  Future<void> _pick() async {
    final files = await FilePicker.pickFiles(dialogTitle: '选择微信 / 支付宝账单');
    if (files.isEmpty) return;
    final list = [for (final f in files) (f.name, await f.readAsBytes())];
    await c.runImport(list);
  }

  String _md(int ms) {
    final d = localDate(ms);
    return '${d.month}/${d.day}';
  }

  @override
  Widget build(BuildContext context) {
    if (c.store.version != _seen) _load();
    final s = c.store;
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
      children: [
        GlassCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: c.busy ? null : _pick,
                  icon: c.busy
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.upload_file),
                  label: Text(c.busy ? '正在导入…' : '选择账单文件'),
                ),
              ),
              if (c.results.isNotEmpty || c.aiStatus != null) ...[
                const SizedBox(height: 14),
                for (final r in c.results)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(r.ok ? '✅' : '⚠️'),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(r.title, style: const TextStyle(fontWeight: FontWeight.w600)),
                              Text(r.detail, style: TextStyle(fontSize: 12, color: r.ok ? Neon.textDim : expenseColor)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                if (c.aiStatus != null) Text(c.aiStatus!, style: const TextStyle(color: Neon.cyan, fontSize: 13)),
              ],
            ],
          ),
        ),
        Fold(
          'import.coverage',
          '已导入到',
          child: GlassCard(
            child: Column(
              children: [
                for (final p in LedgerStore.people)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(
                      children: [
                        Container(
                          width: 34,
                          height: 34,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: personColor(p).withValues(alpha: .16),
                            border: Border.all(color: personColor(p).withValues(alpha: .6)),
                          ),
                          child: Text(
                            s.name(p).characters.first,
                            style: TextStyle(fontWeight: FontWeight.w800, color: personColor(p)),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            children: [
                              for (final src in LedgerStore.sources)
                                Row(
                                  children: [
                                    SizedBox(
                                      width: 56,
                                      child: Text(
                                        Source.label(src),
                                        style: const TextStyle(fontSize: 13, color: Neon.textDim),
                                      ),
                                    ),
                                    Builder(
                                      builder: (_) {
                                        final end = coverage[LedgerStore.covKey(p, src)];
                                        final d = end == null ? null : localDate(end);
                                        return Text(
                                          d == null ? '未导入' : '导到 ${d.year}年${d.month}月${d.day}日',
                                          style: TextStyle(fontSize: 13, color: d == null ? Neon.amber : Neon.text),
                                        );
                                      },
                                    ),
                                  ],
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        const Fold(
          'import.guide',
          '导出方法',
          folded: true,
          child: GlassCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('微信：钱包 → 账单 → 常见问题 → 下载账单 → 用于个人对账', style: TextStyle(fontSize: 13, height: 1.6)),
                Text('支付宝：账单 → ··· → 开具交易流水证明 → 用于个人对账', style: TextStyle(fontSize: 13, height: 1.6)),
              ],
            ),
          ),
        ),
        if (history.isNotEmpty) ...[
          Fold(
            'import.history',
            '导入记录',
            folded: true,
            summary: '${history.length} 次',
            child: GlassCard(
              child: Column(
                children: [
                  for (final h in history.take(15))
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${s.name(h.person)} · ${Source.label(h.source)} · ${h.owner}',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          Text(
                            '${fmtMdHm(h.importedAt)} 导入 · 账单 ${_md(h.start)}–${_md(h.end)} · 新增 ${h.added}'
                            '${h.updated > 0 ? ' 更新 ${h.updated}' : ''}',
                            style: const TextStyle(fontSize: 12, color: Neon.textDim),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// 导入时的弹窗：解压密码
Future<String?> askZipPassword(BuildContext context, String fileName, bool wrong) {
  final ctl = TextEditingController();
  return showDialog<String>(
    context: context,
    barrierDismissible: false,
    builder: (c) => AlertDialog(
      title: const Text('输入解压密码'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(fileName, style: const TextStyle(fontSize: 12, color: Neon.textDim)),
          const SizedBox(height: 4),
          const SizedBox(height: 12),
          TextField(
            controller: ctl,
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(hintText: '解压密码'),
          ),
          if (wrong)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text('密码不对，再试一次', style: TextStyle(color: expenseColor)),
            ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(c, ctl.text), child: const Text('解压')),
      ],
    ),
  );
}

/// 导入时的弹窗：这是谁的账单
Future<int?> askBillOwner(BuildContext context, Bill b) {
  final s = LedgerStore.instance;
  return showDialog<int>(
    context: context,
    barrierDismissible: false,
    builder: (c) => AlertDialog(
      title: const Text('这是谁的账单？'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${Source.label(b.source)} · ${b.source == Source.wechat ? '昵称' : '姓名'}「${b.owner}」 · ${b.records.length} 笔',
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: personColor(Person.me)),
          onPressed: () => Navigator.pop(c, Person.me),
          child: Text(s.name(Person.me)),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: personColor(Person.her)),
          onPressed: () => Navigator.pop(c, Person.her),
          child: Text(s.name(Person.her)),
        ),
      ],
    ),
  );
}
