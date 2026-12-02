import 'package:flutter/material.dart';

import '../../api.dart';
import '../../ledger/analytics.dart';
import '../../ledger/categories.dart';
import '../../ledger/model.dart';
import '../../ledger/service.dart';
import '../../theme.dart';
import 'common.dart';

class ReportTab extends StatefulWidget {
  const ReportTab(this.c, {super.key});
  final LedgerController c;
  @override
  State<ReportTab> createState() => _ReportTabState();
}

class _ReportTabState extends State<ReportTab> {
  bool allCats = false, allTop = false, moreInsights = false;
  LedgerController get c => widget.c;

  @override
  Widget build(BuildContext context) {
    final d = c.data;
    final r = d?.report;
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
        if (d == null || r == null)
          const Padding(
            padding: EdgeInsets.all(40),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (d.all.isEmpty)
          _empty()
        else ...[
          if (d.gaps.isNotEmpty) _gaps(d.gaps),
          _overview(r),
          if (r.expense > 0) ...[
            Fold('report.saving', '可以省的钱', child: _saving(r)),
            Fold('report.categories', '钱去哪了', child: _categories(r)),
            Fold('report.insights', '本月观察', folded: true, child: _insights(r)),
          ],
          Fold('report.budget', '预算', folded: true, child: _budgets(r)),
          if (r.topTxns.isNotEmpty)
            Fold('report.top', '大额支出', folded: true, summary: '最大一笔 ${cny(r.topTxns.first.net)}', child: _top(r)),
          Fold('report.trend', '近 6 个月', folded: true, child: _trend(r)),
          if (r.expense > 0) Fold('report.habits', '消费习惯', folded: true, child: _habits(r)),
          if (r.incomeCats.isNotEmpty)
            Fold(
              'report.income',
              '收入',
              folded: true,
              summary: '${r.incomeCats.length} 类 · ${cny(r.income)}',
              child: GlassCard(
                child: Column(
                  children: [
                    for (final ic in r.incomeCats)
                      MiniRow(category: ic.category, title: ic.category, sub: '${ic.count} 笔', amount: cny(ic.amount)),
                  ],
                ),
              ),
            ),
          if (r.unmatchedRefund > 0)
            Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Text(
                '另有 ${cny(r.unmatchedRefund)} 退款的原订单未导入，暂未计入',
                style: const TextStyle(fontSize: 12, color: Neon.textDim),
              ),
            ),
        ],
      ],
    );
  }

  Widget _empty() => GlassCard(
    padding: const EdgeInsets.all(20),
    child: Column(
      children: [
        const Text('📥', style: TextStyle(fontSize: 32)),
        const SizedBox(height: 10),
        const Text('还没有账单', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
        const SizedBox(height: 18),
        FilledButton(onPressed: () => c.setTab(2), child: const Text('去导入账单')),
      ],
    ),
  );

  Widget _gaps(List<String> gaps) => GlassCard(
    glowColor: Neon.amber,
    onTap: () => c.setTab(2),
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [for (final g in gaps) Text(g, style: const TextStyle(fontSize: 13, color: Neon.amber))],
          ),
        ),
        const Text('去导入 ›', style: TextStyle(color: Neon.amber, fontSize: 13)),
      ],
    ),
  );

  Widget _stat(String label, String value, Color color) => Expanded(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 12, color: Neon.textDim)),
        Text(
          value,
          maxLines: 1,
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: color, fontFeatures: tnum),
        ),
      ],
    ),
  );

  Widget _overview(Report r) {
    final s = c.store;
    String? meta;
    if (r.isCurrent && r.days >= 3) {
      meta = '预计全月 ${cny(r.projected)}';
    } else if (r.avg3 != null) {
      meta = '前三月平均 ${cny(r.avg3!)}';
    }
    final bal = r.income - r.expense;
    final me = (r.byPerson[0] ?? 0).clamp(0, 1 << 50), her = (r.byPerson[1] ?? 0).clamp(0, 1 << 50);
    final tot = (me + her) < 1 ? 1 : me + her;
    return GlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('${r.month.month}月支出', style: const TextStyle(color: Neon.textDim)),
              ),
              if (!r.isCurrent && r.prevKnown && r.prevExpense > 0) _delta(r.expense, r.prevExpense),
            ],
          ),
          Text(
            cny(r.expense),
            style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w700, fontFeatures: tnum),
          ),
          if (meta != null) Text(meta, style: const TextStyle(fontSize: 13, color: Neon.textDim)),
          const SizedBox(height: 12),
          Row(
            children: [
              _stat('收入', cny(r.income), incomeColor),
              _stat('结余', cny(bal), bal >= 0 ? Neon.text : expenseColor),
              _stat('日均支出', cny(r.dailyAvg), Neon.text),
            ],
          ),
          if (c.scope == 2 && r.expense > 0) ...[
            const SizedBox(height: 18),
            StackBar([(personColor(0), me), (personColor(1), her)], height: 6),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${s.name(0)} ${cny(me)}（${me * 100 ~/ tot}%）',
                    style: const TextStyle(fontSize: 12, color: Neon.textDim),
                  ),
                ),
                Text(
                  '${s.name(1)} ${cny(her)}（${her * 100 ~/ tot}%）',
                  style: const TextStyle(fontSize: 12, color: Neon.textDim),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _delta(int cur, int prev) {
    final p = (cur - prev) * 100 ~/ prev;
    final up = p >= 0;
    return Text(
      '${up ? '↑' : '↓'} ${p.abs()}% 较上月',
      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: up ? expenseColor : incomeColor),
    );
  }

  Widget _saving(Report r) {
    final total = r.levels.values.where((v) => v > 0).fold(0, (a, b) => a + b);
    final tot = total < 1 ? 1 : total;
    final want = (r.levels[Level.want] ?? 0) < 0 ? 0 : (r.levels[Level.want] ?? 0);
    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                cny(want),
                style: TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w800,
                  color: levelColor(Level.want),
                  fontFeatures: tnum,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    '可省 · 占 ${want * 100 ~/ tot}%',
                    style: const TextStyle(fontSize: 13, color: Neon.textDim),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          StackBar([for (final l in Level.values) (levelColor(l), (r.levels[l] ?? 0) < 0 ? 0 : r.levels[l]!)]),
          const SizedBox(height: 8),
          Row(
            children: [
              for (final l in Level.values)
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(shape: BoxShape.circle, color: levelColor(l)),
                          ),
                          const SizedBox(width: 5),
                          Text(
                            '${l.label} ${(r.levels[l] ?? 0).clamp(0, 1 << 50) * 100 ~/ tot}%',
                            style: const TextStyle(fontSize: 12, color: Neon.textDim),
                          ),
                        ],
                      ),
                      Text(
                        cny((r.levels[l] ?? 0).clamp(0, 1 << 50)),
                        maxLines: 1,
                        style: const TextStyle(fontWeight: FontWeight.w600, fontFeatures: tnum),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          if (r.frequent.isNotEmpty) ...[
            hairline(),
            _miniHeader('小额高频', ''),
            for (final m in r.frequent.take(3))
              MiniRow(
                category: m.category,
                title: m.name,
                sub: '${m.count} 次 · 平均 ${cny(m.amount ~/ m.count)}',
                amount: cny(m.amount),
              ),
          ],
          if (r.subscriptions.isNotEmpty) ...[
            hairline(),
            _miniHeader('订阅和固定扣款', '每月 ${cny(sumOf(r.subscriptions, (s) => s.amount))}'),
            for (final s in r.subscriptions.take(4))
              MiniRow(
                category: s.category,
                title: s.name,
                sub: s.months >= 2 ? '已连续 ${s.months} 个月' : s.category,
                amount: cny(s.amount),
              ),
          ],
        ],
      ),
    );
  }

  Widget _miniHeader(String t, String sub) => Padding(
    padding: const EdgeInsets.only(top: 6, bottom: 2),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(t, style: const TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(width: 8),
        if (sub.isNotEmpty)
          Expanded(
            child: Text(
              sub,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: Neon.textDim),
            ),
          ),
      ],
    ),
  );

  Widget _insights(Report r) {
    final s = c.store;
    final key = reviewKey(c.scope, c.month, r);
    final ai = c.aiResults[key] ?? s.aiReview(key);
    final loading = c.aiLoading.contains(key);
    final err = c.aiErrors[key];
    final list = moreInsights ? r.insights : r.insights.take(3).toList();
    final scopeName = c.scope == 2 ? '两人合并' : s.name(c.scope);

    Future<void> gen() async {
      c.aiLoading.add(key);
      c.aiErrors.remove(key);
      setState(() {});
      try {
        final api = await Api.fromSettings();
        if (api == null) throw ApiException('还没连接艾米服务器');
        final items = await api.ledgerReview(summaryJson(r, scopeName));
        c.aiResults[key] = items;
        await s.setAiReview(key, items);
      } catch (e) {
        c.aiErrors[key] = '生成失败：$e';
      }
      c.aiLoading.remove(key);
      if (mounted) setState(() {});
    }

    return GlassCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final t in list) Bullet(t),
          if (r.insights.length > 3)
            InkWell(
              onTap: () => setState(() => moreInsights = !moreInsights),
              child: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  moreInsights ? '收起' : '还有 ${r.insights.length - 3} 条 ›',
                  style: const TextStyle(color: Neon.cyan, fontSize: 13),
                ),
              ),
            ),
          if (s.aiEnabled) ...[
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                color: Neon.glass,
                border: Border.all(color: Neon.line),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'AI 省钱建议',
                          style: TextStyle(fontWeight: FontWeight.w700, color: Neon.cyan),
                        ),
                      ),
                      if (ai != null && !loading)
                        InkWell(
                          onTap: gen,
                          child: const Text('重新生成', style: TextStyle(color: Neon.cyan, fontSize: 13)),
                        ),
                    ],
                  ),
                  if (loading)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: Text('分析中…', style: TextStyle(fontSize: 13, color: Neon.textDim)),
                    )
                  else if (ai != null)
                    for (final t in ai) Bullet(t)
                  else ...[
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(onPressed: gen, child: const Text('生成建议')),
                    ),
                  ],
                  if (err != null) Text(err, style: const TextStyle(fontSize: 12, color: expenseColor)),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _categories(Report r) {
    final cats = r.cats.where((x) => x.amount > 0).toList();
    final max = cats.isEmpty ? 1 : cats.map((x) => x.amount).reduce((a, b) => a > b ? a : b);
    final shown = allCats ? cats : cats.take(6).toList();
    return GlassCard(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        children: [
          for (final x in shown)
            InkWell(
              onTap: () {
                c.filterCategory(x.category);
                c.setTab(1);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                child: Row(
                  children: [
                    CatIcon(x.category, size: 32),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        children: [
                          Row(
                            children: [
                              Text(x.category, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                              Expanded(
                                child: Text(
                                  '  ${x.count}笔 · ${pctText(x.amount, r.expense)}',
                                  style: const TextStyle(fontSize: 12, color: Neon.textDim),
                                ),
                              ),
                              Text(
                                cny(x.amount),
                                style: const TextStyle(fontWeight: FontWeight.w700, fontFeatures: tnum),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Expanded(child: ProgressLine(x.amount / max, color: catColor(x.category), height: 4)),
                              SizedBox(
                                width: 78,
                                child: Text(
                                  !r.prevKnown
                                      ? ''
                                      : x.prev <= 0
                                      ? '新增'
                                      : (x.amount >= x.prev
                                            ? '↑${cny(x.amount - x.prev)}'
                                            : '↓${cny(x.prev - x.amount)}'),
                                  textAlign: TextAlign.end,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontFeatures: tnum,
                                    color: x.prev <= 0
                                        ? Neon.textDim
                                        : (x.amount > x.prev ? expenseColor : incomeColor),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (cats.length > 6)
            TextButton(
              onPressed: () => setState(() => allCats = !allCats),
              child: Text(allCats ? '收起' : '展开全部 ${cats.length} 项'),
            ),
        ],
      ),
    );
  }

  Widget _budgets(Report r) {
    if (r.budgets.isEmpty) {
      return GlassCard(
        onTap: () => _budgetDialog(r),
        child: const Row(
          children: [
            Expanded(
              child: Text('设置每月预算', style: TextStyle(fontWeight: FontWeight.w600)),
            ),
            Icon(Icons.chevron_right, color: Neon.textDim),
          ],
        ),
      );
    }
    final elapsed = r.isCurrent ? r.days / r.month.lengthOfMonth : 1.0;
    return GlassCard(
      onTap: () => _budgetDialog(r),
      child: Column(
        children: [
          for (final b in r.budgets) ...[
            Builder(
              builder: (_) {
                final ratio = b.spent / b.budget;
                final color = ratio > 1 ? expenseColor : (ratio > elapsed + .1 ? Neon.amber : incomeColor);
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              b.category == Analytics.total ? '总支出' : '${Categories.emoji(b.category)} ${b.category}',
                              style: const TextStyle(fontWeight: FontWeight.w600),
                            ),
                          ),
                          Text(
                            '${cny(b.spent)} / ${cny(b.budget)}',
                            style: const TextStyle(fontSize: 13, color: Neon.textDim, fontFeatures: tnum),
                          ),
                        ],
                      ),
                      const SizedBox(height: 7),
                      ProgressLine(ratio, color: color, height: 6),
                      const SizedBox(height: 5),
                      Text(
                        ratio > 1
                            ? '已超支 ${cny(b.spent - b.budget)}'
                            : r.isCurrent
                            ? '剩 ${cny(b.budget - b.spent)} · 日均 ${cny((b.budget - b.spent) ~/ (r.month.lengthOfMonth - r.days + 1))}'
                            : '结余 ${cny(b.budget - b.spent)}',
                        style: TextStyle(fontSize: 12, color: ratio > 1 ? expenseColor : Neon.textDim),
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(onPressed: () => _budgetDialog(r), child: const Text('调整')),
          ),
        ],
      ),
    );
  }

  Widget _top(Report r) {
    final s = c.store;
    final list = allTop ? r.topTxns : r.topTxns.take(5).toList();
    return GlassCard(
      child: Column(
        children: [
          for (final f in list)
            MiniRow(
              category: f.category,
              title: f.merchant,
              sub: '${c.scope == 2 ? '${s.name(f.txn.person)} · ' : ''}${f.category} · ${fmtMdHm(f.time)}',
              amount: cny(f.net),
            ),
          if (r.topTxns.length > 5)
            TextButton(
              onPressed: () => setState(() => allTop = !allTop),
              child: Text(allTop ? '收起' : '展开全部 ${r.topTxns.length} 项'),
            ),
        ],
      ),
    );
  }

  Widget _trend(Report r) {
    final max = r.trend.map((t) => t.expense > t.income ? t.expense : t.income).fold(1, (a, b) => a > b ? a : b);
    String short(int c) => c >= 1000000 ? '${(c / 1000000).toStringAsFixed(1)}万' : '${c ~/ 100}';
    return GlassCard(
      child: Column(
        children: [
          SizedBox(
            height: 130,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (final t in r.trend)
                  Expanded(
                    child: InkWell(
                      onTap: () => c.setMonth(t.month),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Text(
                            t.expense > 0 ? short(t.expense) : '',
                            maxLines: 1,
                            style: TextStyle(fontSize: 10, color: t.month == r.month ? Neon.text : Neon.textDim),
                          ),
                          const SizedBox(height: 3),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              _bar(
                                86 * (t.expense / max).clamp(.01, 1.0),
                                12,
                                expenseColor.withValues(alpha: t.month == r.month ? 1 : .45),
                                t.month == r.month,
                              ),
                              const SizedBox(width: 2),
                              _bar(
                                86 * (t.income / max).clamp(.01, 1.0),
                                6,
                                incomeColor.withValues(alpha: t.month == r.month ? .9 : .4),
                                false,
                              ),
                            ],
                          ),
                          const SizedBox(height: 5),
                          Text(
                            '${t.month.month}月',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: t.month == r.month ? FontWeight.w800 : FontWeight.w400,
                              color: t.month == r.month ? Neon.cyan : Neon.text,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          const Row(
            children: [
              _Dot(expenseColor),
              Text(' 支出   ', style: TextStyle(fontSize: 11, color: Neon.textDim)),
              _Dot(incomeColor),
              Text(' 收入', style: TextStyle(fontSize: 11, color: Neon.textDim)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _bar(double h, double w, Color color, bool glow) => Container(
    width: w,
    height: h,
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(4),
      boxShadow: glow ? Neon.glow(color, blur: 10) : null,
    ),
  );

  Widget _habits(Report r) => GlassCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            _kv('工作日日均', cny(r.weekdayAvg)),
            _kv('周末日均', cny(r.weekendAvg)),
            _kv('深夜 22 点后', '${r.lateNightCount} 笔 ${cny(r.lateNightSum)}'),
          ],
        ),
        const SizedBox(height: 16),
        const Text('每日支出', style: TextStyle(fontSize: 12, color: Neon.textDim)),
        const SizedBox(height: 8),
        _Heatmap(r),
      ],
    ),
  );

  Widget _kv(String k, String v) => Expanded(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(k, style: const TextStyle(fontSize: 12, color: Neon.textDim)),
        Text(
          v,
          maxLines: 1,
          style: const TextStyle(fontWeight: FontWeight.w700, fontFeatures: tnum),
        ),
      ],
    ),
  );

  // ---------------------------------------------------------------- 弹窗

  Future<void> _budgetDialog(Report r) async {
    final s = c.store;
    final existing = await s.budgets(c.scope);
    final ctrls = <String, TextEditingController>{};
    final cats = <String>{
      Analytics.total,
      ...r.cats.where((x) => x.amount > 0).map((x) => x.category),
      ...existing.keys,
    }.toList();
    for (final k in cats) {
      final v = existing[k];
      ctrls[k] = TextEditingController(text: v == null ? '' : yuanShort(v));
    }
    if (!mounted) return;
    final who = c.scope == 2 ? '两人合计' : s.name(c.scope);
    final ok = await neonDialog<bool>(
      context,
      title: '每月预算 · $who',
      body: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final k in cats)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(k == Analytics.total ? '💰 总支出' : '${Categories.emoji(k)} $k'),
                          Text(
                            '本月 ${cny(k == Analytics.total ? r.expense : (r.cats.where((x) => x.category == k).firstOrNull?.amount ?? 0))}',
                            style: const TextStyle(fontSize: 11, color: Neon.textDim),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(
                      width: 120,
                      child: TextField(
                        controller: ctrls[k],
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(hintText: '不设', isDense: true, prefixText: '¥ '),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('保存')),
      ],
    );
    if (ok == true) {
      for (final k in cats) {
        await s.setBudget(c.scope, k, parseCents(ctrls[k]!.text) ?? 0);
      }
    }
  }
}

class _Dot extends StatelessWidget {
  const _Dot(this.color);
  final Color color;
  @override
  Widget build(BuildContext context) => Container(
    width: 8,
    height: 8,
    decoration: BoxDecoration(shape: BoxShape.circle, color: color),
  );
}

/// 日历热力图：颜色越亮花得越多
class _Heatmap extends StatefulWidget {
  const _Heatmap(this.r);
  final Report r;
  @override
  State<_Heatmap> createState() => _HeatmapState();
}

class _HeatmapState extends State<_Heatmap> {
  int? picked;

  @override
  void didUpdateWidget(covariant _Heatmap old) {
    super.didUpdateWidget(old);
    if (old.r.month != widget.r.month) picked = null;
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.r;
    final first = r.month.atDay(1).weekday % 7; // 周日 = 0
    final max = r.daily.fold(1, (a, b) => a > b ? a : b);
    final cells = [...List.filled(first, -1), ...List.generate(r.daily.length, (i) => i)];
    while (cells.length % 7 != 0) {
      cells.add(-1);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            for (final w in '日一二三四五六'.split(''))
              Expanded(
                child: Center(
                  child: Text(w, style: const TextStyle(fontSize: 10, color: Neon.textDim)),
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        for (var i = 0; i < cells.length; i += 7)
          Padding(
            padding: const EdgeInsets.only(bottom: 3),
            child: Row(
              children: [
                for (final d in cells.sublist(i, i + 7))
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2),
                      child: AspectRatio(
                        aspectRatio: 1.6,
                        child: d < 0
                            ? const SizedBox()
                            : Builder(
                                builder: (_) {
                                  final v = r.daily[d];
                                  final a = v <= 0 ? 0.0 : .15 + .85 * (v / max);
                                  return InkWell(
                                    onTap: () => setState(() => picked = d),
                                    child: Container(
                                      alignment: Alignment.center,
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(6),
                                        color: v <= 0
                                            ? Neon.glass
                                            : Neon.cyan.withValues(alpha: a * .8),
                                        border: picked == d ? Border.all(color: Neon.text) : null,
                                      ),
                                      child: Text(
                                        '${d + 1}',
                                        style: TextStyle(fontSize: 10, color: a > .6 ? Colors.white : Neon.textDim),
                                      ),
                                    ),
                                  );
                                },
                              ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        if (picked != null)
          Text(
            '${r.month.month}月${picked! + 1}日 支出 ${cny(r.daily[picked!])}',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
      ],
    );
  }
}
