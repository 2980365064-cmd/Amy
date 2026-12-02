import 'package:flutter/material.dart';

import '../../ledger/analytics.dart' as an;
import '../../ledger/categories.dart';
import '../../ledger/model.dart';
import '../../theme.dart';
import 'common.dart';

const _wantFilter = '#可省';

class ListTab extends StatefulWidget {
  const ListTab(this.c, {super.key});
  final LedgerController c;
  @override
  State<ListTab> createState() => _ListTabState();
}

class _ListTabState extends State<ListTab> {
  LedgerController get c => widget.c;
  bool searching = false;
  String query = '';
  bool showDeleted = false;
  final sel = <int>{}; // 多选中的记录

  /// 删除（软删除：标记为不计入，重新导入账单也不会回来），带撤销
  Future<void> _remove(List<Txn> list) async {
    final ids = list.map((t) => t.id).toList();
    await c.store.setExcluded(ids, true);
    if (!mounted) return;
    setState(sel.clear);
    final m = ScaffoldMessenger.of(context);
    m.hideCurrentSnackBar();
    m.showSnackBar(
      SnackBar(
        content: Text('已删除 ${ids.length} 笔，不再计入统计'),
        action: SnackBarAction(label: '撤销', onPressed: () => c.store.setExcluded(ids, false)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final d = c.data;
    final s = c.store;
    // 本月所有原始记录（包括被冲抵的退款、两人互转），明细里都要看得到
    final monthTxns = (d?.all ?? const <Txn>[])
        .where((t) => YM.fromMs(t.time) == c.month && (c.scope == Person.both || t.person == c.scope))
        .toList();
    final netById = <int, int>{for (final f in d?.flows ?? const <an.Flow>[]) f.txn.id: f.net};
    final byCat = groupBy(monthTxns.where((t) => t.type == TxnType.expense), (Txn t) => t.category);
    final cats = stableSorted(
      byCat.entries,
      (a, b) => sumOf(b.value, (Txn t) => t.amountCents).compareTo(sumOf(a.value, (Txn t) => t.amountCents)),
    ).map((e) => e.key).toList();
    final f = c.catFilter;
    final q = query.trim().toLowerCase();
    final deleted = monthTxns.where((t) => t.excluded).length;
    if (!showDeleted) monthTxns.removeWhere((t) => t.excluded);
    final shown = monthTxns.where((t) {
      final okCat =
          f == null ||
          (f == _wantFilter ? t.type == TxnType.expense && s.level(t.category) == Level.want : t.category == f);
      final okQ = q.isEmpty || [t.counterparty, t.item, t.note, t.category].any((x) => x.toLowerCase().contains(q));
      return okCat && okQ;
    }).toList();
    final out = sumOf(shown.where((t) => t.type == TxnType.expense), (Txn t) => netById[t.id] ?? 0);
    final days = groupBy(shown, (Txn t) => localDate(t.time));

    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 24),
      children: [
        Row(
          children: [
            Expanded(child: ScopeBar(c)),
            const SizedBox(width: 8),
            MonthPill(c),
          ],
        ),
        const SizedBox(height: 6),
        if (searching)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: TextField(
              autofocus: true,
              decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: '搜索商户、商品、备注', isDense: true),
              onChanged: (v) => setState(() => query = v),
            ),
          ),
        if (sel.isNotEmpty)
          _selBar(shown)
        else
          Row(
            children: [
              IconButton(
                tooltip: '搜索',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.search, color: searching ? Neon.cyan : Neon.textDim),
                onPressed: () => setState(() {
                  searching = !searching;
                  if (!searching) query = '';
                }),
              ),
              IconButton(
                tooltip: '记一笔',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.add_circle_outline, color: Neon.cyan),
                onPressed: () => _manual(null),
              ),
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final chip in [
                        ChipSel('全部', f == null, () => c.filterCategory(null)),
                        ChipSel(
                          '可省',
                          f == _wantFilter,
                          () => c.filterCategory(_wantFilter),
                          color: levelColor(Level.want),
                          dot: true,
                        ),
                        for (final x in [...cats, if (f != null && f != _wantFilter && !cats.contains(f)) f])
                          ChipSel(x, f == x, () => c.filterCategory(f == x ? null : x), color: catColor(x), dot: true),
                      ])
                        Padding(padding: const EdgeInsets.only(right: 6), child: chip),
                    ],
                  ),
                ),
              ),
            ],
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 4, 4, 2),
          child: Text(
            '共 ${shown.length} 笔${out > 0 ? ' · 计入支出 ${cny(out)}' : ''}',
            style: const TextStyle(fontSize: 12, color: Neon.textDim),
          ),
        ),
        if (shown.isEmpty)
          GlassCard(
            padding: const EdgeInsets.all(24),
            child: Center(
              child: Text((d?.all ?? []).isEmpty ? '还没有账单' : '没有记录', style: const TextStyle(color: Neon.textDim)),
            ),
          ),
        for (final e in days.entries) _dayCard(e.key, e.value, netById, d?.coupleIds ?? const {}),
        if (deleted > 0 || showDeleted)
          Center(
            child: TextButton(
              onPressed: () => setState(() => showDeleted = !showDeleted),
              child: Text(
                showDeleted ? '隐藏已删除的' : '本月已删除 $deleted 笔 · 查看',
                style: const TextStyle(fontSize: 12, color: Neon.textDim),
              ),
            ),
          ),
        if (sel.isEmpty && shown.isNotEmpty)
          const Center(
            child: Text('左滑删除 · 长按多选（如帮朋友代买的一收一支）', style: TextStyle(fontSize: 11, color: Neon.textDim)),
          ),
      ],
    );
  }

  Widget _selBar(List<Txn> shown) {
    final picked = shown.where((t) => sel.contains(t.id)).toList();
    final inc = sumOf(picked.where((t) => t.type != TxnType.expense), (Txn t) => t.amountCents);
    final out = sumOf(picked.where((t) => t.type == TxnType.expense), (Txn t) => t.amountCents);
    final allDeleted = picked.isNotEmpty && picked.every((t) => t.excluded);
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('已选 ${picked.length} 笔', style: const TextStyle(fontWeight: FontWeight.w700)),
                Text(
                  [
                    if (out > 0) '支出 ${cny(out)}',
                    if (inc > 0) '收入 ${cny(inc)}',
                    if (out > 0 && inc > 0) '相差 ${cny((inc - out).abs())}',
                  ].join(' · '),
                  style: const TextStyle(fontSize: 12, color: Neon.textDim),
                ),
              ],
            ),
          ),
          TextButton(onPressed: () => setState(sel.clear), child: const Text('取消')),
          if (allDeleted)
            FilledButton(
              onPressed: () async {
                await c.store.setExcluded(picked.map((t) => t.id), false);
                setState(sel.clear);
              },
              child: const Text('恢复'),
            )
          else
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: expenseColor),
              onPressed: picked.isEmpty ? null : () => _remove(picked.where((t) => !t.excluded).toList()),
              child: const Text('删除'),
            ),
        ],
      ),
    );
  }

  Widget _dayCard(DateTime date, List<Txn> list, Map<int, int> net, Set<int> couple) {
    final out = sumOf(list.where((t) => t.type == TxnType.expense), (Txn t) => net[t.id] ?? 0);
    final today = dateOnly(DateTime.now());
    final label = date == today
        ? '今天'
        : date == today.subtract(const Duration(days: 1))
        ? '昨天'
        : '${date.month}月${date.day}日';
    const w = '一二三四五六日';
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '$label · 周${w[date.weekday - 1]}',
                  style: const TextStyle(fontSize: 13, color: Neon.textDim, fontWeight: FontWeight.w600),
                ),
              ),
              if (out > 0)
                Text(
                  '支出 ${cny(out)}',
                  style: const TextStyle(fontSize: 12, color: Neon.textDim, fontFeatures: tnum),
                ),
            ],
          ),
          for (final t in list) _row(t, net[t.id], couple.contains(t.id)),
        ],
      ),
    );
  }

  Widget _row(Txn t, int? net, bool couple) {
    final s = c.store;
    String? tag;
    if (t.excluded) {
      tag = '已删除';
    } else if (couple) {
      tag = '两人互转·已抵消';
    } else if (t.type == TxnType.refund) {
      tag = '退款';
    } else if (t.refundCents >= t.amountCents && t.refundCents > 0) {
      tag = '已全额退款';
    } else if (t.refundCents > 0) {
      tag = '已退 ${cny(t.refundCents)}';
    } else if (net != null && t.type == TxnType.expense && net < t.amountCents) {
      tag = '退款后 ${cny(net)}';
    }
    final tags = [t.category, Source.label(t.source), fmtHm(t.time), ?tag, if (t.note.trim().isNotEmpty) t.note];
    final dim = t.excluded || couple || (t.type == TxnType.expense && net == null);
    final (sign, color) = switch (t.type) {
      TxnType.expense => ('-', Neon.text),
      TxnType.income => ('+', incomeColor),
      TxnType.refund => ('+', Neon.cyan),
    };
    final selected = sel.contains(t.id);
    void toggle() => setState(() => selected ? sel.remove(t.id) : sel.add(t.id));
    final row = InkWell(
      onTap: sel.isNotEmpty ? toggle : () => t.source == Source.manual ? _manual(t) : _imported(t, net, couple),
      onLongPress: toggle,
      child: Container(
        color: selected ? Neon.cyan.withValues(alpha: .10) : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            children: [
              CatIcon(t.category, size: 34),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        if (c.scope == Person.both) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(4),
                              color: personColor(t.person).withValues(alpha: .16),
                            ),
                            child: Text(
                              s.name(t.person),
                              style: TextStyle(fontSize: 10, color: personColor(t.person), fontWeight: FontWeight.w700),
                            ),
                          ),
                          const SizedBox(width: 5),
                        ],
                        Expanded(
                          child: Text(
                            t.merchant.isEmpty ? t.category : t.merchant,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                    Text(
                      tags.join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12, color: Neon.textDim),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '$sign${cny(t.amountCents).substring(1)}',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  fontFeatures: tnum,
                  color: dim ? Neon.textDim : color,
                  decoration: dim ? TextDecoration.lineThrough : null,
                ),
              ),
              if (sel.isNotEmpty) ...[
                const SizedBox(width: 6),
                Icon(
                  selected ? Icons.check_circle : Icons.radio_button_unchecked,
                  size: 20,
                  color: selected ? Neon.cyan : Neon.textDim,
                ),
              ],
            ],
          ),
        ),
      ),
    );
    if (t.excluded || sel.isNotEmpty) return row;
    return Dismissible(
      key: ValueKey('txn${t.id}'),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 16),
        color: expenseColor.withValues(alpha: .25),
        child: const Text(
          '删除',
          style: TextStyle(color: expenseColor, fontWeight: FontWeight.w700),
        ),
      ),
      confirmDismiss: (_) async =>
          await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('删除这笔？'),
              content: Text('${t.merchant.isEmpty ? t.category : t.merchant}  ${cny(t.amountCents)}\n删除后不计入统计，可在列表底部“已删除”里恢复。'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: expenseColor),
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('删除'),
                ),
              ],
            ),
          ) ??
          false,
      onDismissed: (_) => _remove([t]),
      child: row,
    );
  }

  Widget _info(String k, String v) {
    if (v.trim().isEmpty || v == '/') return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 72,
            child: Text(k, style: const TextStyle(fontSize: 13, color: Neon.textDim)),
          ),
          Expanded(child: Text(v, style: const TextStyle(fontSize: 13))),
        ],
      ),
    );
  }

  /// 导入的账单：可以改分类、备注、是否计入统计
  Future<void> _imported(Txn t, int? net, bool couple) async {
    final s = c.store;
    var category = t.category;
    var excluded = t.excluded;
    final note = TextEditingController(text: t.note);
    final cats = t.type == TxnType.income ? Categories.income : Categories.expense;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CatIcon(category, size: 48),
                  const SizedBox(height: 8),
                  Text(
                    t.merchant.isEmpty ? category : t.merchant,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    '${t.type == TxnType.expense ? '-' : '+'}${cny(t.amountCents).substring(1)}',
                    style: TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.w800,
                      fontFeatures: tnum,
                      color: t.type == TxnType.expense ? Neon.text : incomeColor,
                    ),
                  ),
                  if (net != null && t.type == TxnType.expense && net != t.amountCents)
                    Text('退款后 ${cny(net)}', style: const TextStyle(fontSize: 12, color: Neon.textDim)),
                  if (couple) const Text('两人互转 · 已抵消', style: TextStyle(fontSize: 12, color: Neon.amber)),
                  if (t.type == TxnType.refund)
                    Text(net == null ? '已冲抵原订单' : '原订单未导入', style: const TextStyle(fontSize: 12, color: Neon.textDim)),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), color: Neon.glass),
                    child: Column(
                      children: [
                        _info('来源', '${s.name(t.person)} · ${Source.label(t.source)}'),
                        _info('时间', fmtFull(t.time)),
                        _info('交易对方', t.counterparty),
                        _info('商品', t.item),
                        _info('类型', t.rawCategory),
                        _info('支付方式', t.payMethod),
                        _info('状态', t.status),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: Text('分类', style: TextStyle(fontSize: 12, color: Neon.textDim)),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final x in cats)
                        ChipSel(
                          '${Categories.emoji(x)} $x',
                          category == x,
                          () => set(() => category = x),
                          color: catColor(x),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: note,
                    decoration: const InputDecoration(labelText: '备注'),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                excluded = !excluded;
                Navigator.pop(ctx, true);
              },
              child: Text(excluded ? '恢复' : '删除', style: TextStyle(color: excluded ? Neon.cyan : expenseColor)),
            ),
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('保存')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    if (excluded && !t.excluded) {
      await s.save(t.copyWith(note: note.text.trim()));
      return _remove([t]);
    }
    await s.save(t.copyWith(note: note.text.trim(), excluded: excluded));
    if (category != t.category) {
      final n = await s.recategorize(t, category);
      if (n > 0 && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('同一商户的另外 $n 笔也改成了「$category」')));
      }
    }
  }

  /// 手动记一笔（现金等账单里没有的）
  Future<void> _manual(Txn? initial) async {
    final s = c.store;
    var person = initial?.person ?? (c.scope == Person.her ? Person.her : Person.me);
    var type = initial?.type ?? TxnType.expense;
    var category = initial?.category ?? Categories.expense.first;
    final amount = TextEditingController(text: initial == null ? '' : yuan(initial.amountCents));
    final merchant = TextEditingController(text: initial?.counterparty ?? '');
    final note = TextEditingController(text: initial?.note ?? '');
    final time = TextEditingController(text: fmtFull(initial?.time ?? DateTime.now().millisecondsSinceEpoch));
    String? error;
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) {
          final cats = type == TxnType.expense ? Categories.expense : Categories.income;
          return AlertDialog(
            title: Text(initial == null ? '记一笔' : '编辑'),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: double.infinity,
                      child: SegmentedButton<int>(
                        showSelectedIcon: false,
                        segments: [
                          ButtonSegment(value: Person.me, label: Text(s.name(Person.me))),
                          ButtonSegment(value: Person.her, label: Text(s.name(Person.her))),
                        ],
                        selected: {person},
                        onSelectionChanged: (v) => set(() => person = v.first),
                      ),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: SegmentedButton<TxnType>(
                        showSelectedIcon: false,
                        segments: const [
                          ButtonSegment(value: TxnType.expense, label: Text('支出')),
                          ButtonSegment(value: TxnType.income, label: Text('收入')),
                        ],
                        selected: {type},
                        onSelectionChanged: (v) => set(() {
                          type = v.first;
                          category = (type == TxnType.expense ? Categories.expense : Categories.income).first;
                        }),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: amount,
                      autofocus: initial == null,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 36,
                        fontWeight: FontWeight.w800,
                        fontFeatures: tnum,
                        color: type == TxnType.expense ? Neon.text : incomeColor,
                      ),
                      decoration: const InputDecoration(prefixText: '¥ ', hintText: '0.00'),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: merchant,
                      decoration: const InputDecoration(labelText: '商户 / 对方'),
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final x in cats)
                          ChipSel(
                            '${Categories.emoji(x)} $x',
                            category == x,
                            () => set(() => category = x),
                            color: catColor(x),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: note,
                      decoration: const InputDecoration(labelText: '备注'),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: time,
                      decoration: const InputDecoration(labelText: '时间', hintText: '2026-11-23 12:30'),
                    ),
                    if (error != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(error!, style: const TextStyle(color: expenseColor)),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              if (initial != null)
                TextButton(
                  onPressed: () => Navigator.pop(ctx, 'delete'),
                  child: const Text('删除', style: TextStyle(color: expenseColor)),
                ),
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
              FilledButton(
                onPressed: () {
                  final cents = parseCents(amount.text);
                  final t = parseFull(time.text);
                  if (cents == null || cents <= 0) {
                    set(() => error = '请输入正确的金额');
                  } else if (t == null) {
                    set(() => error = '时间格式应为 2026-11-23 12:30');
                  } else {
                    Navigator.pop(ctx, 'save');
                  }
                },
                child: const Text('保存'),
              ),
            ],
          );
        },
      ),
    );
    if (action == 'delete' && initial != null) {
      await _remove([initial]);
    } else if (action == 'save') {
      await s.save(
        (initial ?? const Txn(source: Source.manual)).copyWith(
          person: person,
          type: type,
          amountCents: parseCents(amount.text),
          counterparty: merchant.text.trim(),
          category: category,
          catLocked: true,
          note: note.text.trim(),
          time: parseFull(time.text),
        ),
      );
    }
  }
}
