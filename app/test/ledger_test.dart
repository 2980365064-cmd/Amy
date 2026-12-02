// 记账核心逻辑测试：移植自 auto-ledger 的 BillParserTest，
// 并用桌面上的真实账单与 Kotlin 原版的输出逐行对比（文件不存在时跳过）。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:amy/ledger/analytics.dart';
import 'package:amy/ledger/categories.dart';
import 'package:amy/ledger/model.dart';
import 'package:amy/ledger/parser.dart';
import 'package:fast_gbk/fast_gbk.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Excel 序列号时间', () {
    // 46349.46549768518 = 2026-11-23 11:10:19（北京时间）
    expect(BillParser.parseTime('46349.46549768518'), BillParser.parseTime('2026-11-23 11:10:19'));
  });

  test('金额解析', () {
    expect(parseCents('1,234.565'), 123457);
    expect(parseCents('¥30'), 3000);
    expect(parseCents('0.004'), 0);
    expect(parseCents('abc'), isNull);
    expect(yuan(123456), '1234.56');
    expect(yuanShort(500), '5');
    expect(cny(123400), '¥1,234');
    expect(cny(-1250), '-¥12.50');
  });

  test('支付宝 csv（合成数据）', () {
    const csv = '''姓名：张三
支付宝账户：13800000000
起始时间：[2026-10-01 00:00:00]    终止时间：[2026-10-31 23:59:59]
导出时间：[2026-11-01 10:00:00]
------------------------支付宝支付科技有限公司  电子客户回单------------------------
交易时间,交易分类,交易对方,对方账号,商品说明,收/支,金额,收/付款方式,交易状态,交易订单号,商家订单号,备注,
2026-10-05 12:00:00,餐饮美食,某餐厅,a@b,午饭,支出,30.00,余额,交易成功,A1\t,M1\t,,
2026-10-06 12:00:00,退款,某餐厅,a@b,退款-午饭,不计收支,10.00,余额,退款成功,A1_xx\t,M1\t,,
2026-10-07 12:00:00,投资理财,余额宝,a@b,余额宝-自动转入,不计收支,100.00,余额,交易成功,A2\t,\t,,
2026-10-08 12:00:00,餐饮美食,淘宝闪购,a@b,凉皮外卖订单,不计收支,25.00,支付宝小荷包(旅行),交易成功,A3\t,\t,,
2026-10-09 12:00:00,文化休闲,某影院,a@b,电影票,支出,40.00,余额,交易关闭,A4\t,\t,,''';
    final b = BillParser.parse(Uint8List.fromList(gbk.encode(csv)));
    expect(b.source, Source.alipay);
    expect(b.owner, '张三');
    expect(b.ownerKey, 'alipay:13800000000');
    expect(b.records.length, 3);
    expect(b.records[1].type, TxnType.refund);
    expect(b.records[1].refOrder, 'A1');
    expect(b.records[2].type, TxnType.expense); // 小荷包消费
    final txns = [
      for (var i = 0; i < b.records.length; i++)
        b.records[i].copyWith(id: i + 1, category: Categories.guess(b.records[i]))
    ];
    expect(txns[2].category, '外卖');
    final flows = Analytics.flows(txns, merged: false);
    expect(sumOf(flows.where((f) => f.type == TxnType.expense), (f) => f.net), 2000 + 2500);
  });

  test('合并视图抵消两人互转', () {
    final t0 = BillParser.parseTime('2026-10-05 12:00:00')!;
    final txns = [
      Txn(id: 1, person: Person.me, source: Source.wechat, orderId: 'x1', time: t0, amountCents: 52000,
          rawCategory: '转账', category: '转账'),
      Txn(id: 2, person: Person.her, source: Source.wechat, orderId: 'x2', time: t0 + 3600000,
          type: TxnType.income, amountCents: 52000, rawCategory: '转账', category: '转账'),
      Txn(id: 3, person: Person.her, source: Source.wechat, orderId: 'x3', time: t0, amountCents: 3000, category: '外卖'),
    ];
    expect(Analytics.flows(txns, merged: true).length, 1);
    expect(Analytics.flows(txns, merged: false).length, 3);
  });

  test('真实账单与 Kotlin 原版输出一致', () {
    final home = Platform.environment['HOME']!;
    final dir = Directory('$home/Desktop');
    final refPath = Platform.environment['LEDGER_REF'];
    final files = dir.existsSync()
        ? (dir.listSync().whereType<File>().where((f) {
            final n = f.uri.pathSegments.last;
            return (n.startsWith('微信支付账单') || n.startsWith('支付宝交易明细')) &&
                (n.endsWith('.xlsx') || n.endsWith('.csv'));
          }).toList()
          ..sort((a, b) => a.path.compareTo(b.path)))
        : <File>[];
    if (files.isEmpty || refPath == null) {
      markTestSkipped('没有真实账单或参考输出');
      return;
    }
    final lines = <String>[];
    var id = 0;
    final all = <Txn>[];
    for (final f in files) {
      final b = BillParser.parse(f.readAsBytesSync());
      lines.add('== ${f.uri.pathSegments.last}: source=${b.source} key=${b.ownerKey} '
          'records=${b.records.length} skipped=${b.skipped}');
      for (final t in b.records) {
        all.add(t.copyWith(id: ++id, category: Categories.guess(t)));
      }
    }
    final byType = groupBy(all, (Txn t) => '(${t.source}, ${txnTypeName(t.type)})');
    lines.add('{${byType.entries.map((e) => '${e.key}=${e.value.length}笔 ¥${yuan(sumOf(e.value, (Txn t) => t.amountCents))}').join(', ')}}');
    lines.add('未识别分类：[${all.where((t) => Categories.isUnknown(t.category)).map((t) => '${t.merchant}|${t.item.length > 20 ? t.item.substring(0, 20) : t.item}').join(', ')}]');
    final flows = Analytics.flows(all, merged: false);
    final r = Analytics.report(YM(2026, 11), flows,
        budgets: {Analytics.total: 300000}, today: DateTime(2026, 11, 23), dataStart: DateTime(2026, 10, 23));
    lines.add('11月 支出 ${yuan(r.expense)} 收入 ${yuan(r.income)} 笔数 ${r.count} 上月 ${yuan(r.prevExpense)}');
    for (final c in r.cats) {
      lines.add('  ${c.category} ${yuan(c.amount)} ${c.count}笔 上月${yuan(c.prev)} ${c.level.label}');
    }
    lines.add('档位 {${Level.values.map((l) => '${l.label}=${yuan(r.levels[l]!)}').join(', ')}}');
    lines.add('高频 [${r.frequent.map((m) => '${m.name} ${m.count}次 ${yuan(m.amount)}').join(', ')}]');
    lines.add('订阅 [${r.subscriptions.map((s) => 'Subscription(name=${s.name}, amount=${s.amount}, months=${s.months}, category=${s.category})').join(', ')}]');
    lines.add('深夜 ${r.lateNightCount} ${yuan(r.lateNightSum)}  工作日均 ${yuan(r.weekdayAvg)} 周末均 ${yuan(r.weekendAvg)}');
    lines.add('Top [${r.topTxns.take(5).map((f) => '${f.merchant} ${yuan(f.net)}').join(', ')}]');
    for (final s in r.insights) {
      lines.add('  · $s');
    }
    lines.add('孤立退款 [${flows.where((f) => f.net < 0).map((f) => '${f.merchant} ${yuan(f.net)} ${f.category}').join(', ')}]');

    final ref = const LineSplitter().convert(File(refPath).readAsStringSync());
    for (var i = 0; i < ref.length || i < lines.length; i++) {
      expect(i < lines.length ? lines[i] : '<缺少>', i < ref.length ? ref[i] : '<多出>', reason: '第 ${i + 1} 行不一致');
    }
  });
}
