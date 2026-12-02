import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../ledger/categories.dart';
import '../../ledger/model.dart';
import '../../ledger/service.dart';
import '../../reminders.dart';
import '../../theme.dart';
import 'common.dart';

class LedgerSettingsTab extends StatefulWidget {
  const LedgerSettingsTab(this.c, {super.key});
  final LedgerController c;
  @override
  State<LedgerSettingsTab> createState() => _LedgerSettingsTabState();
}

class _LedgerSettingsTabState extends State<LedgerSettingsTab> {
  LedgerController get c => widget.c;
  late final me = TextEditingController(text: c.store.name(Person.me));
  late final her = TextEditingController(text: c.store.name(Person.her));
  String? aiMsg;
  bool aiBusy = false;

  Widget _row(String emoji, Color color, String title, String desc, VoidCallback onTap, {Widget? trailing}) => InkWell(
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(shape: BoxShape.circle, color: color.withValues(alpha: .15)),
            child: Text(emoji, style: const TextStyle(fontSize: 17)),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                if (desc.isNotEmpty) Text(desc, style: const TextStyle(fontSize: 12, color: Neon.textDim)),
              ],
            ),
          ),
          trailing ?? const Icon(Icons.chevron_right, color: Neon.textDim),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final s = c.store;
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
      children: [
        const SectionLabel('两个人'),
        GlassCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: me,
                      decoration: const InputDecoration(labelText: '你的称呼'),
                      onChanged: (v) => s.setName(Person.me, v),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      controller: her,
                      decoration: const InputDecoration(labelText: '她的称呼'),
                      onChanged: (v) => s.setName(Person.her, v),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SectionLabel('AI', color: Neon.violet),
        GlassCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('启用 AI'),
                subtitle: const Text('商户分类、省钱建议'),
                value: s.aiEnabled,
                onChanged: (v) => setState(() => s.aiEnabled = v),
              ),
              if (s.aiEnabled)
                Row(
                  children: [
                    OutlinedButton(
                      onPressed: aiBusy
                          ? null
                          : () async {
                              setState(() {
                                aiBusy = true;
                                aiMsg = null;
                              });
                              try {
                                final n = await c.importer.aiClassify();
                                aiMsg = 'AI 分好了 $n 笔';
                              } catch (e) {
                                aiMsg = '失败：$e';
                              }
                              if (mounted) setState(() => aiBusy = false);
                            },
                      child: Text(aiBusy ? '分类中…' : '重新分类未识别的'),
                    ),
                    const SizedBox(width: 10),
                    if (aiMsg != null)
                      Expanded(
                        child: Text(
                          aiMsg!,
                          style: TextStyle(fontSize: 13, color: aiMsg!.startsWith('失败') ? expenseColor : incomeColor),
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
        const SectionLabel('分析', color: Neon.pink),
        GlassCard(
          child: Column(
            children: [
              _row('🎚️', Neon.pink, '消费档位', '必要 / 弹性 / 可省', _levels),
              _row('🔔', Neon.red, '月度总结通知', '点击预览', () async {
                final (title, body) = await monthlySummary(YM.now().minus(1));
                await Reminders.showNow(title, body);
              }),
            ],
          ),
        ),
        const SectionLabel('数据', color: Neon.amber),
        GlassCard(
          child: Column(
            children: [
              _row('📤', Neon.cyan, '导出 CSV', '全部明细', _export),
              _row('🗑️', Neon.red, '清空${s.name(Person.me)}的数据', '', () => _clear(Person.me)),
              _row('🗑️', Neon.red, '清空${s.name(Person.her)}的数据', '', () => _clear(Person.her)),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _levels() async {
    final s = c.store;
    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: const Text('消费档位'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final cat in Categories.expense)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 104,
                            child: Text('${Categories.emoji(cat)} $cat', style: const TextStyle(fontSize: 14)),
                          ),
                          Expanded(
                            child: SegmentedButton<Level>(
                              showSelectedIcon: false,
                              style: const ButtonStyle(visualDensity: VisualDensity.compact),
                              segments: [for (final l in Level.values) ButtonSegment(value: l, label: Text(l.label))],
                              selected: {s.level(cat)},
                              onSelectionChanged: (v) async {
                                await s.setLevel(cat, v.first);
                                set(() {});
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('完成'))],
        ),
      ),
    );
    s.touch();
  }

  Future<void> _export() async {
    final s = c.store;
    final txns = await s.all();
    String esc(String v) => '"${v.replaceAll('"', '""')}"';
    final b = StringBuffer('﻿谁,时间,类型,金额,退款,分类,交易对方,商品,来源,支付方式,状态,备注,不计入\n');
    for (final t in txns) {
      b.writeln(
        [
          s.name(t.person),
          fmtFull(t.time),
          switch (t.type) {
            TxnType.expense => '支出',
            TxnType.income => '收入',
            TxnType.refund => '退款',
          },
          yuan(t.amountCents),
          yuan(t.refundCents),
          t.category,
          t.counterparty,
          t.item,
          Source.label(t.source),
          t.payMethod,
          t.status,
          t.note,
          t.excluded ? '是' : '',
        ].map(esc).join(','),
      );
    }
    final uri = await FilePicker.saveFile(fileName: '账单明细.csv', bytes: utf8.encode(b.toString()), mimeType: 'text/csv');
    if (mounted && uri != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('已导出 ${txns.length} 条')));
    }
  }

  Future<void> _clear(int p) async {
    final s = c.store;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('清空${s.name(p)}的数据？'),
        content: const Text('无法恢复'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: expenseColor),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok == true) await s.deletePerson(p);
  }
}
