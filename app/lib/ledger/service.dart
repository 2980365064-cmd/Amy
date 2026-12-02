// 记账：导入流程、视图计算、AI（走艾米服务器）、月度总结通知
// 移植自 auto-ledger/data/Importer.kt、MonthlyWorker.kt、ui/MainActivity.kt(compute/coverageGaps)、core/AiClient.kt
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../api.dart';
import 'analytics.dart';
import 'categories.dart';
import 'model.dart';
import 'parser.dart';
import 'store.dart';

class ImportOutcome {
  ImportOutcome(this.ok, this.title, this.detail);
  final bool ok;
  final String title, detail;
}

/// 导入时需要问用户的事：返回 null 表示取消
abstract class ImportAsker {
  Future<String?> password(String fileName, bool wrong);
  Future<int?> owner(Bill bill);
}

class LedgerImporter {
  LedgerImporter(this.store);
  final LedgerStore store;

  static bool _billFile(String name) {
    final n = name.toLowerCase();
    return n.endsWith('.csv') || n.endsWith('.xlsx');
  }

  Future<List<ImportOutcome>> importBytes(String name, Uint8List bytes, ImportAsker ask) async {
    List<(String, Uint8List)> files;
    try {
      if (BillParser.isZip(bytes) && !BillParser.isXlsx(bytes)) {
        final r = await _unzip(name, bytes, ask);
        if (r == null) return [ImportOutcome(false, name, '已取消')];
        files = r;
      } else {
        files = [(name, bytes)];
      }
    } catch (e) {
      return [ImportOutcome(false, name, '解压失败：$e')];
    }
    if (files.isEmpty) return [ImportOutcome(false, name, '压缩包里没有找到 csv / xlsx 账单')];

    final out = <ImportOutcome>[];
    for (final (fname, data) in files) {
      try {
        out.add(await _importBill(BillParser.parse(data), ask));
      } on BillException catch (e) {
        out.add(ImportOutcome(false, fname, e.message));
      } catch (e) {
        out.add(ImportOutcome(false, fname, '无法识别：$e'));
      }
    }
    return out;
  }

  /// 解压微信 / 支付宝发到邮箱的加密压缩包
  Future<List<(String, Uint8List)>?> _unzip(String name, Uint8List bytes, ImportAsker ask) async {
    String? password;
    var wrong = false;
    while (true) {
      try {
        final archive = ZipDecoder().decodeBytes(bytes, password: password);
        final out = <(String, Uint8List)>[];
        for (final f in archive.files) {
          if (!f.isFile || !_billFile(f.name)) continue;
          final data = f.readBytes();
          if (data == null) throw ArchivePasswordException('需要密码');
          out.add((f.name.split('/').last, data));
        }
        return out;
      } on ArchivePasswordException {
        password = await ask.password(name, wrong);
        if (password == null) return null;
        password = password.trim();
        wrong = true; // 下一次再失败就提示“密码不对”
      } on ArchiveMacException {
        password = await ask.password(name, true);
        if (password == null) return null;
        password = password.trim();
      }
    }
  }

  Future<ImportOutcome> _importBill(Bill bill, ImportAsker ask) async {
    final src = Source.label(bill.source);
    if (bill.records.isEmpty) return ImportOutcome(false, '$src · ${bill.owner}', '账单里没有收支记录');
    var person = store.ownerOf(bill.ownerKey);
    if (person == null) {
      person = await ask.owner(bill);
      if (person == null) return ImportOutcome(false, '$src · ${bill.owner}', '已取消');
      await store.setOwner(bill.ownerKey, person);
    }
    final rules = await store.rules();
    final r = await store.upsert(
      [for (final t in bill.records) t.copyWith(person: person)],
      (t) => rules[t.counterparty] ?? Categories.guess(t),
    );
    final times = bill.records.map((t) => t.time);
    final start = bill.start ?? times.reduce((a, b) => a < b ? a : b);
    final end = bill.end ?? times.reduce((a, b) => a > b ? a : b);
    await store.logImport(ImportLog(
        0, person, bill.source, bill.owner, start, end, DateTime.now().millisecondsSinceEpoch, r.added, r.updated,
        bill.records.length));
    String md(int ms) {
      final d = DateTime.fromMillisecondsSinceEpoch(ms);
      return '${d.month}月${d.day}日';
    }

    final parts = [
      '新增 ${r.added} 笔',
      if (r.updated > 0) '更新 ${r.updated} 笔',
      if (r.unchanged > 0) '${r.unchanged} 笔已存在',
    ];
    return ImportOutcome(true, '${store.name(person)}的$src账单', '${md(start)} – ${md(end)} · ${parts.join('，')}');
  }

  /// 用 AI 给没认出分类的商户分类。只发商户名和商品说明，不发金额、时间。返回分好的笔数。
  Future<int> aiClassify() async {
    if (!store.aiEnabled) return 0;
    final api = await Api.fromSettings();
    if (api == null) throw ApiException('还没连接艾米服务器');
    final unknown = await store.unknownCategory();
    if (unknown.isEmpty) return 0;
    // 同一商户只问一次
    final groups = groupBy(unknown, (Txn t) {
      final item = t.item.length > 30 ? t.item.substring(0, 30) : t.item;
      return '${t.type == TxnType.income ? 1 : 0}\u0000${t.merchant}\u0000$item';
    }).entries.toList();
    final result = <int, String>{};
    for (var s = 0; s < groups.length; s += 40) {
      final chunk = groups.sublist(s, s + 40 > groups.length ? groups.length : s + 40);
      final lines = <String>[];
      for (var i = 0; i < chunk.length; i++) {
        final k = chunk[i].key.split('\u0000');
        lines.add('${i + 1}|${k[0] == '1' ? '收入' : '支出'}|${k[1].replaceAll('|', ' ')}|${k[2].replaceAll('|', ' ')}');
      }
      Map<String, dynamic> o;
      try {
        o = await api.ledgerClassify(lines);
      } catch (_) {
        continue;
      }
      for (var i = 0; i < chunk.length; i++) {
        final cat = '${o['${i + 1}'] ?? ''}';
        final isIncome = chunk[i].key.startsWith('1');
        final type = isIncome ? TxnType.income : TxnType.expense;
        if (Categories.valid(cat, type) && !Categories.isUnknown(cat)) {
          for (final t in chunk[i].value) {
            result[t.id] = cat;
          }
        }
      }
    }
    await store.setCategories(result);
    return result.length;
  }
}

// ------------------------------------------------------------------ 视图计算

/// 当前视图（人 + 月份）下算好的数据，各页面共用
class LedgerData {
  LedgerData(this.all, this.flows, this.report, this.coupleIds, this.gaps);
  final List<Txn> all;
  final List<Flow> flows;
  final Report report;

  /// 合并视图里被当成两人互转剔除的记录
  final Set<int> coupleIds;
  final List<String> gaps;
}

/// 月初几天默认看上个月的总结
YM defaultLedgerMonth() {
  final today = DateTime.now();
  return today.day <= 5 ? YM.of(today).minus(1) : YM.of(today);
}

Future<LedgerData> computeLedger(int scope, YM month) async {
  final store = LedgerStore.instance;
  final all = await store.all();
  final scoped = scope == Person.both ? all : all.where((t) => t.person == scope).toList();
  final flows = Analytics.flows(scoped, merged: scope == Person.both);
  Set<int> couple = {};
  if (scope == Person.both) {
    final kept = flows.map((f) => f.txn.id).toSet();
    couple = Analytics.flows(scoped, merged: false).map((f) => f.txn.id).where((id) => !kept.contains(id)).toSet();
  }
  final starts = Map.of(await store.coverageStart())
    ..removeWhere((k, _) => scope != Person.both && !k.startsWith('$scope|'));
  final dataStart = starts.isEmpty ? null : localDate(starts.values.reduce((a, b) => a > b ? a : b));
  final report = Analytics.report(month, flows,
      budgets: await store.budgets(scope), level: store.level, dataStart: dataStart);
  return LedgerData(all, flows, report, couple, await coverageGaps(scope, month, starts));
}

/// 提示哪些人的哪类账单还没导全
Future<List<String>> coverageGaps(int scope, YM month, Map<String, int> starts) async {
  final store = LedgerStore.instance;
  final cov = await store.coverage();
  if (cov.isEmpty) return [];
  final today = dateOnly(DateTime.now());
  final people = scope == Person.both ? LedgerStore.people : [scope];
  final yesterday = today.subtract(const Duration(days: 1));
  final target = month.atEndOfMonth.isBefore(yesterday) ? month.atEndOfMonth : yesterday;
  if (month.atDay(1).isAfter(today)) return [];
  final out = <String>[];
  for (final p in people) {
    final mine = {for (final e in cov.entries) if (e.key.startsWith('$p|')) e.key: e.value};
    if (mine.isEmpty) {
      out.add('还没有导入${store.name(p)}的账单');
      continue;
    }
    for (final src in LedgerStore.sources) {
      final end = mine[LedgerStore.covKey(p, src)];
      if (end == null) continue;
      final d = localDate(end);
      // 本月：落后 3 天以上才提示
      final stale = month == YM.of(today) ? d.isBefore(today.subtract(const Duration(days: 3))) : d.isBefore(target);
      if (stale) out.add('${store.name(p)}的${Source.label(src)}账单只导到 ${d.month}月${d.day}日');
      final s0 = starts[LedgerStore.covKey(p, src)];
      if (s0 != null) {
        final s = localDate(s0);
        if (s.isAfter(month.atDay(1)) && !s.isAfter(month.atEndOfMonth)) {
          out.add('${store.name(p)}的${Source.label(src)}账单从 ${s.month}月${s.day}日开始，之前的还没导入');
        }
      }
    }
  }
  return out;
}

// ------------------------------------------------------------------ AI 建议

/// 给 AI 的月度汇总：只含分类金额、商户名和次数，不含单笔明细
String summaryJson(Report r, String scopeName) {
  final m = <String, Object?>{
    '月份': r.month.toString(),
    '视角': scopeName,
    '统计天数': r.days,
    '总支出': yuan(r.expense),
    '总收入': yuan(r.income),
    '上月支出': yuan(r.prevExpense),
    if (r.avg3 != null) '前三月平均支出': yuan(r.avg3!),
    '分类': [
      for (final c in r.cats)
        {'分类': c.category, '金额': yuan(c.amount), '笔数': c.count, '上月': yuan(c.prev), '档位': c.level.label},
    ],
    '花钱最多的商户': [for (final x in r.topMerchants) {'商户': x.name, '金额': yuan(x.amount), '次数': x.count}],
    '小额高频': [for (final x in r.frequent) {'商户': x.name, '金额': yuan(x.amount), '次数': x.count}],
    '订阅和固定扣款': [for (final s in r.subscriptions) {'商户': s.name, '金额': yuan(s.amount)}],
    '深夜消费': {'笔数': r.lateNightCount, '金额': yuan(r.lateNightSum)},
    '工作日日均': yuan(r.weekdayAvg),
    '周末日均': yuan(r.weekendAvg),
    if (r.budgets.isNotEmpty)
      '预算': [
        for (final b in r.budgets)
          {'分类': b.category == Analytics.total ? '总预算' : b.category, '预算': yuan(b.budget), '已花': yuan(b.spent)},
      ],
  };
  return jsonEncode(m);
}

String reviewKey(int scope, YM month, Report r) => '$scope:$month:${r.expense}:${r.count}';

// ------------------------------------------------------------------ 月度总结

/// 账单没导全的人和来源，例如 "她的支付宝（到 10月25日）"
Future<List<String>> monthGaps(YM month) async {
  final store = LedgerStore.instance;
  final out = <String>[];
  for (final e in (await store.coverage()).entries) {
    final d = localDate(e.value);
    if (d.isBefore(month.atEndOfMonth)) {
      final parts = e.key.split('|');
      out.add('${store.name(int.parse(parts[0]))}的${Source.label(parts[1])}（到 ${d.month}月${d.day}日）');
    }
  }
  return out;
}

/// 上个月的总结文案（每月 1–3 号推送）
Future<(String, String)> monthlySummary(YM month) async {
  final store = LedgerStore.instance;
  final flows = Analytics.flows(await store.all(), merged: true);
  final r = Analytics.report(month, flows, budgets: await store.budgets(Person.both), level: store.level);
  final gaps = await monthGaps(month);
  final b = StringBuffer('两人共支出 ¥${yuanShort(r.expense)}');
  if (r.prevExpense > 0) {
    final p = (r.expense - r.prevExpense) * 100 ~/ r.prevExpense;
    b.write('，比上月${p >= 0 ? '多 $p%' : '少 ${-p}%'}');
  }
  if (r.cats.isNotEmpty) b.write('。花得最多的是${r.cats.first.category} ¥${yuanShort(r.cats.first.amount)}');
  if (gaps.isNotEmpty) b.write('\n⚠️ 账单还没导全：${gaps.join('、')}。导入后总结会自动更新');
  return ('${month.month}月账单总结', b.toString());
}

/// 该不该推送上月总结：每月 1–3 号、还没推过、且有数据
Future<YM?> monthlyDue() async {
  final store = LedgerStore.instance;
  await store.db;
  final today = DateTime.now();
  final last = YM.of(today).minus(1);
  if (today.day > 3 || store.lastNotifiedMonth == last.toString() || !await store.hasData()) return null;
  return last;
}
