// 记账：统计口径与月报（移植自 auto-ledger/core/Analytics.kt）
import 'categories.dart';
import 'model.dart';

typedef LevelOf = Level Function(String category);

/// 统计口径下的一笔收支：退款已冲抵，双人合并时已剔除两人之间的转账。
/// type 为 refund 的是找不到原订单的退款，不计入收支。
class Flow {
  Flow(this.txn, this.type, this.net, this.category);
  final Txn txn;
  final TxnType type;
  final int net;
  final String category;
  int get time => txn.time;
  String get merchant => txn.merchant.isEmpty ? category : txn.merchant;
}

class CatStat {
  CatStat(this.category, this.amount, this.count, this.prev, this.level);
  final String category;
  final int amount, count, prev;
  final Level level;
}

class MerchantStat {
  MerchantStat(this.name, this.amount, this.count, this.category);
  final String name;
  final int amount, count;
  final String category;
}

class Subscription {
  Subscription(this.name, this.amount, this.months, this.category);
  final String name;
  final int amount, months;
  final String category;
}

class BudgetStat {
  BudgetStat(this.category, this.budget, this.spent);
  final String category;
  final int budget, spent;
}

class TrendPoint {
  TrendPoint(this.month, this.expense, this.income);
  final YM month;
  final int expense, income;
}

class Report {
  Report({
    required this.month,
    required this.expense,
    required this.income,
    required this.count,
    required this.days,
    required this.prevExpense,
    required this.prevKnown,
    required this.avg3,
    required this.cats,
    required this.incomeCats,
    required this.levels,
    required this.topTxns,
    required this.topMerchants,
    required this.frequent,
    required this.subscriptions,
    required this.lateNightCount,
    required this.lateNightSum,
    required this.weekdayAvg,
    required this.weekendAvg,
    required this.daily,
    required this.trend,
    required this.byPerson,
    required this.budgets,
    required this.unmatchedRefund,
    this.insights = const [],
    this.projected = 0,
  });

  final YM month;
  final int expense, income, count;

  /// 统计天数：本月算到今天，过去的月份算整月
  final int days;
  final int prevExpense;

  /// 上个月账单是否完整（不完整时不做环比）
  final bool prevKnown;

  /// 前三个月平均支出（有数据的月份）
  final int? avg3;
  final List<CatStat> cats, incomeCats;
  final Map<Level, int> levels;
  final List<Flow> topTxns;
  final List<MerchantStat> topMerchants, frequent;
  final List<Subscription> subscriptions;
  final int lateNightCount, lateNightSum, weekdayAvg, weekendAvg;

  /// 每天的支出，下标 0 = 1 号
  final List<int> daily;
  final List<TrendPoint> trend;
  final Map<int, int> byPerson;
  final List<BudgetStat> budgets;

  /// 原订单不在已导入范围内的退款，未计入
  final int unmatchedRefund;
  List<String> insights;

  /// 按目前的速度，本月预计支出（房租和千元以上的大额不按天外推）
  int projected;

  int get dailyAvg => days > 0 ? expense ~/ days : 0;
  bool get isCurrent => days >= 1 && days < month.lengthOfMonth;
}

class Analytics {
  static const total = '*';

  /// 把原始记录变成统计口径的收支
  static List<Flow> flows(List<Txn> all, {required bool merged}) {
    final txns = all.where((t) => !t.excluded).toList();
    final expenses = txns.where((t) => t.type == TxnType.expense).toList();
    final byOrder = <String, Txn>{};
    for (final e in expenses) {
      byOrder['${e.person}\u0000${e.orderId}'] = e; // 后者覆盖前者，同 associateBy
    }
    final extraRefund = <int, int>{};
    final out = <Flow>[];

    for (final r in txns.where((t) => t.type == TxnType.refund)) {
      final orig = r.refOrder.isNotEmpty ? byOrder['${r.person}\u0000${r.refOrder}'] : null;
      if (orig != null) {
        extraRefund[orig.id] = (extraRefund[orig.id] ?? 0) + r.amountCents;
        continue;
      }
      // 微信：原交易的状态里已经写了退款金额，找到就不重复算
      if (r.source == Source.wechat && _wechatOriginal(r, expenses) != null) continue;
      // 原订单不在已导入范围内：单独列出，不冲减当月支出（导入更早的账单后会自动关联）
      out.add(Flow(r, TxnType.refund, r.amountCents, r.category));
    }
    for (final t in expenses) {
      final net = t.amountCents - t.refundCents - (extraRefund[t.id] ?? 0);
      if (net > 0) out.add(Flow(t, TxnType.expense, net, t.category));
    }
    for (final t in txns.where((t) => t.type == TxnType.income)) {
      out.add(Flow(t, TxnType.income, t.amountCents, t.category));
    }
    final result = merged ? removeCoupleTransfers(out) : out;
    return stableSorted(result, (a, b) => b.time.compareTo(a.time));
  }

  static Txn? _wechatOriginal(Txn r, List<Txn> expenses) => maxByOrNull(
        expenses.where((it) =>
            it.person == r.person &&
            it.source == Source.wechat &&
            it.refundCents > 0 &&
            it.time <= r.time &&
            r.time - it.time < 120 * 86400000 &&
            it.refundCents >= r.amountCents &&
            (r.counterparty == '' || r.counterparty == '/' || r.counterparty == it.counterparty)),
        (t) => t.time,
      );

  /// 合并视图：一人转给另一人的钱，一边是支出一边是收入，合起来看应该抵消。
  /// 按金额相同、48 小时内配对（转账要对方确认收款，时间可能差很久）。
  static List<Flow> removeCoupleTransfers(List<Flow> flows) {
    bool transferLike(Flow f) {
      final raw = f.txn.rawCategory;
      return raw.contains('转账') ||
          raw.contains('红包') ||
          f.category == Categories.transfer ||
          f.category == Categories.gift ||
          f.category == '红包';
    }

    final outs = flows.where((f) => f.type == TxnType.expense && f.net > 0 && transferLike(f));
    final ins = flows.where((f) => f.type == TxnType.income && transferLike(f)).toList();
    final removed = <Flow>{};
    for (final o in stableSorted(outs, (a, b) => a.time.compareTo(b.time))) {
      final m = minByOrNull(
        ins.where((it) =>
            it.txn.person != o.txn.person &&
            it.net == o.net &&
            it.time >= o.time - 600000 &&
            it.time - o.time < 48 * 3600000),
        (it) => (it.time - o.time).abs(),
      );
      if (m == null) continue;
      ins.remove(m);
      removed
        ..add(o)
        ..add(m);
    }
    return flows.where((f) => !removed.contains(f)).toList();
  }

  // ------------------------------------------------------------------ 月报

  static Report report(
    YM month,
    List<Flow> flows, {
    Map<String, int> budgets = const {},
    DateTime? today,
    LevelOf level = Categories.defaultLevel,

    /// 已导入账单最早覆盖到的日期；早于它的月份数据不全，不拿来做对比
    DateTime? dataStart,
  }) {
    final now = dateOnly(today ?? DateTime.now());
    bool complete(YM m) => dataStart == null || !m.atDay(1).isBefore(dataStart);
    YM ym(Flow f) => YM.fromMs(f.time);

    final byMonth = groupBy(flows, ym);
    final cur = byMonth[month] ?? const <Flow>[];
    final exp = cur.where((f) => f.type == TxnType.expense).toList();
    final inc = cur.where((f) => f.type == TxnType.income).toList();
    final expense = sumOf(exp, (f) => f.net);
    final income = sumOf(inc, (f) => f.net);

    final prevKnown = complete(month.minus(1));
    final prevExp = prevKnown
        ? (byMonth[month.minus(1)] ?? const <Flow>[]).where((f) => f.type == TxnType.expense).toList()
        : <Flow>[];
    final prevExpense = sumOf(prevExp, (f) => f.net);
    final last3 = <int>[];
    for (var k = 1; k <= 3; k++) {
      final m = month.minus(k);
      if (!complete(m)) continue;
      final l = byMonth[m]?.where((f) => f.type == TxnType.expense).toList();
      if (l != null && l.isNotEmpty) last3.add(sumOf(l, (f) => f.net));
    }
    final avg3 = last3.isEmpty ? null : sumOf(last3, (v) => v) ~/ last3.length;

    final thisYm = YM.of(now);
    final days = month == thisYm ? now.day : (month.isAfter(thisYm) ? 0 : month.lengthOfMonth);

    final prevByCat = groupBy(prevExp, (Flow f) => f.category).map((k, l) => MapEntry(k, sumOf(l, (f) => f.net)));
    final cats = stableSorted(
      groupBy(exp, (Flow f) => f.category)
          .entries
          .map((e) => CatStat(e.key, sumOf(e.value, (f) => f.net), e.value.where((f) => f.net > 0).length,
              prevByCat[e.key] ?? 0, level(e.key)))
          .where((c) => c.amount != 0),
      (a, b) => b.amount.compareTo(a.amount),
    );
    final incomeCats = stableSorted(
      groupBy(inc, (Flow f) => f.category)
          .entries
          .map((e) => CatStat(e.key, sumOf(e.value, (f) => f.net), e.value.length, 0, Level.flex)),
      (a, b) => b.amount.compareTo(a.amount),
    );
    final levels = {for (final lv in Level.values) lv: sumOf(cats.where((c) => c.level == lv), (c) => c.amount)};

    final positive = exp.where((f) => f.net > 0).toList();
    final topTxns = stableSorted(positive, (a, b) => b.net.compareTo(a.net)).take(10).toList();
    final byMerchant = groupBy(positive, (Flow f) => f.merchant);
    final topMerchants = stableSorted(
      byMerchant.entries.map((e) {
        final byCat = groupBy(e.value, (Flow f) => f.category);
        final top = maxByOrNull(byCat.entries, (x) => x.value.length)!.key;
        return MerchantStat(e.key, sumOf(e.value, (f) => f.net), e.value.length, top);
      }),
      (a, b) => b.amount.compareTo(a.amount),
    ).take(8).toList();

    // 小额高频：单笔 50 元以内、一个月 4 次以上
    final frequent = stableSorted(
      groupBy(positive.where((f) => f.net <= 5000 && f.category != Categories.transfer), (Flow f) => f.merchant)
          .entries
          .where((e) => e.value.length >= 4)
          .map((e) => MerchantStat(e.key, sumOf(e.value, (f) => f.net), e.value.length, e.value.first.category)),
      (a, b) => b.amount.compareTo(a.amount),
    ).take(6).toList();

    final subscriptions = _subscriptions(month, flows, ym);

    DateTime local(Flow f) => DateTime.fromMillisecondsSinceEpoch(f.time);
    final late = positive.where((f) => local(f).hour >= 22 || local(f).hour < 4).toList();

    final daily = List<int>.filled(month.lengthOfMonth, 0);
    for (final f in exp) {
      daily[local(f).day - 1] += f.net;
    }
    var wdSum = 0, wdN = 0, weSum = 0, weN = 0;
    for (var d = 1; d <= days; d++) {
      final dow = month.atDay(d).weekday;
      if (dow >= 6) {
        weSum += daily[d - 1];
        weN++;
      } else {
        wdSum += daily[d - 1];
        wdN++;
      }
    }

    final trend = [
      for (var k = 5; k >= 0; k--)
        () {
          final m = month.minus(k);
          final l = byMonth[m] ?? const <Flow>[];
          return TrendPoint(m, sumOf(l.where((f) => f.type == TxnType.expense), (f) => f.net),
              sumOf(l.where((f) => f.type == TxnType.income), (f) => f.net));
        }(),
    ];

    final byPerson = groupBy(exp, (Flow f) => f.txn.person).map((k, l) => MapEntry(k, sumOf(l, (f) => f.net)));

    final spentByCat = {for (final c in cats) c.category: c.amount};
    final budgetStats = stableSorted(
      budgets.entries
          .where((e) => e.value > 0)
          .map((e) => BudgetStat(e.key, e.value, e.key == total ? expense : (spentByCat[e.key] ?? 0))),
      (a, b) {
        final ta = a.category != total ? 1 : 0, tb = b.category != total ? 1 : 0;
        if (ta != tb) return ta - tb;
        return (-a.spent / a.budget).compareTo(-b.spent / b.budget); // 超支比例高的在前
      },
    );

    final r = Report(
      month: month,
      expense: expense,
      income: income,
      count: exp.length + inc.length,
      days: days,
      prevExpense: prevExpense,
      prevKnown: prevKnown,
      avg3: avg3,
      cats: cats,
      incomeCats: incomeCats,
      levels: levels,
      topTxns: topTxns,
      topMerchants: topMerchants,
      frequent: frequent,
      subscriptions: subscriptions,
      lateNightCount: late.length,
      lateNightSum: sumOf(late, (f) => f.net),
      weekdayAvg: wdN > 0 ? wdSum ~/ wdN : 0,
      weekendAvg: weN > 0 ? weSum ~/ weN : 0,
      daily: daily,
      trend: trend,
      byPerson: byPerson,
      budgets: budgetStats,
      unmatchedRefund: sumOf(cur.where((f) => f.type == TxnType.refund), (f) => f.net),
    );
    if (r.isCurrent) {
      final oneOff = sumOf(positive.where((f) => f.category == '住房' || f.net >= 100000), (f) => f.net);
      r.projected = oneOff + (expense - oneOff) * month.lengthOfMonth ~/ days;
    } else {
      r.projected = expense;
    }
    r.insights = insights(r);
    return r;
  }

  static const _subWords = ['会员', '包月', '包年', '连续包', '续费', '订阅'];

  /// 订阅和固定扣款：订阅类关键词，或者连续 3 个月同一商户、金额几乎不变
  static List<Subscription> _subscriptions(YM month, List<Flow> flows, YM Function(Flow) ym) {
    final window = {for (var k = 0; k <= 5; k++) month.minus(k)};
    final hist = flows.where((f) => f.type == TxnType.expense && f.net > 0 && window.contains(ym(f)));
    final res = <Subscription>[];
    const routine = {'餐饮', '外卖', '买菜', '超市日用', '交通', '打车', Categories.transfer};
    for (final e in groupBy(hist, (Flow f) => f.merchant).entries) {
      final l = e.value;
      final thisMonth = l.where((f) => ym(f) == month).toList();
      if (thisMonth.isEmpty) continue;
      final months = l.map(ym).toSet();
      final keyword = l.any((f) => f.category == '订阅会员' || _subWords.any((w) => f.txn.item.contains(w)));
      final perMonth = groupBy(l, ym);
      final nets = l.map((f) => f.net);
      final mn = nets.reduce((a, b) => a < b ? a : b), mx = nets.reduce((a, b) => a > b ? a : b);
      final steady = months.length >= 3 &&
          perMonth.values.every((x) => x.length == 1) &&
          mx - mn <= (100 > mn ~/ 20 ? 100 : mn ~/ 20) &&
          !routine.contains(l.first.category);
      if (keyword || steady) {
        res.add(Subscription(e.key, sumOf(thisMonth, (f) => f.net), months.length, thisMonth.first.category));
      }
    }
    return stableSorted(res, (a, b) => b.amount.compareTo(a.amount));
  }

  static int _pct(int a, int b) => b == 0 ? 0 : (a - b) * 100 ~/ b;

  /// 本地规则生成的观察，不依赖 AI
  static List<String> insights(Report r) {
    if (r.expense <= 0) return [];
    final out = <String>[];
    if (r.isCurrent && r.days >= 7) {
      out.add('按目前的速度，本月预计花 ¥${yuanShort(r.projected)}'
          '${r.prevExpense > 0 ? '，上月是 ¥${yuanShort(r.prevExpense)}' : ''}');
    }
    if (r.prevExpense > 0 && r.days == r.month.lengthOfMonth) {
      final p = _pct(r.expense, r.prevExpense);
      out.add(p >= 0
          ? '总支出比上月多 ¥${yuanShort(r.expense - r.prevExpense)}（+$p%）'
          : '总支出比上月少 ¥${yuanShort(r.prevExpense - r.expense)}（$p%），继续保持');
    }
    final up = maxByOrNull(
        r.cats.where((c) => c.prev >= 5000 && c.amount - c.prev >= 10000 && _pct(c.amount, c.prev) >= 20),
        (c) => c.amount - c.prev);
    if (up != null) {
      out.add('「${up.category}」涨得最多：比上月多 ¥${yuanShort(up.amount - up.prev)}（+${_pct(up.amount, up.prev)}%）');
    }
    final fresh = maxByOrNull(
        r.cats.where((c) => c.prev == 0 && c.amount >= 30000 && r.prevExpense > 0 && r.prevKnown), (c) => c.amount);
    if (fresh != null) out.add('新出现的大头：「${fresh.category}」¥${yuanShort(fresh.amount)}，上个月没有');
    final want = r.levels[Level.want] ?? 0;
    if (want * 20 >= r.expense) {
      out.add('「可省」类花了 ¥${yuanShort(want)}，占 ${want * 100 ~/ r.expense}%，这部分是最容易省下来的');
    }
    if (r.frequent.isNotEmpty) {
      final f = r.frequent.first;
      out.add('「${f.name}」${f.count} 次共 ¥${yuanShort(f.amount)}，单笔不多但加起来不少');
    }
    for (final c in const ['外卖', '咖啡饮品', '打车']) {
      final s = r.cats.where((x) => x.category == c && x.count >= 6).firstOrNull;
      if (s != null) out.add('$c ${s.count} 次，共 ¥${yuanShort(s.amount)}，平均每次 ¥${yuanShort(s.amount ~/ s.count)}');
    }
    if (r.subscriptions.length >= 2) {
      out.add('有 ${r.subscriptions.length} 项订阅 / 固定扣款，本月 ¥${yuanShort(sumOf(r.subscriptions, (s) => s.amount))}，看看有没有不用的');
    }
    if (r.lateNightCount >= 3) {
      out.add('深夜（22 点后）消费 ${r.lateNightCount} 笔共 ¥${yuanShort(r.lateNightSum)}，冲动消费多发生在这个时段');
    }
    if (r.topTxns.isNotEmpty) {
      final t = r.topTxns.first;
      if (t.net * 100 ~/ r.expense >= 30) {
        out.add('最大一笔「${t.merchant}」¥${yuanShort(t.net)} 占了本月支出的 ${t.net * 100 ~/ r.expense}%');
      }
    }
    if (r.weekdayAvg > 0 && r.weekendAvg > r.weekdayAvg * 2) {
      out.add('周末日均 ¥${yuanShort(r.weekendAvg)}，是工作日的 ${r.weekendAvg ~/ r.weekdayAvg} 倍');
    }
    for (final b in r.budgets.where((b) => b.spent > b.budget)) {
      final name = b.category == total ? '总预算' : '「${b.category}」预算';
      out.add('$name 超支 ¥${yuanShort(b.spent - b.budget)}');
    }
    return out;
  }
}
