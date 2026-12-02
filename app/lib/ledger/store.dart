// 记账：本机 SQLite 存储 + 设置（移植自 auto-ledger/data/Repo.kt、core/Prefs.kt）
// 所有账单只存在这台设备上，不上传服务器。
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

import 'categories.dart';
import 'model.dart';

/// 一次导入的记录，用来显示"账单导到了哪天"
class ImportLog {
  ImportLog(
    this.id,
    this.person,
    this.source,
    this.owner,
    this.start,
    this.end,
    this.importedAt,
    this.added,
    this.updated,
    this.total,
  );
  final int id, person;
  final String source, owner;
  final int start, end, importedAt, added, updated, total;
}

class UpsertResult {
  UpsertResult(this.added, this.updated, this.unchanged);
  final int added, updated, unchanged;
}

class LedgerStore extends ChangeNotifier {
  LedgerStore._();
  static final instance = LedgerStore._();

  static const people = [Person.me, Person.her];
  static const sources = [Source.wechat, Source.alipay];

  Database? _db;
  late SharedPreferences _sp;
  int version = 0; // 数据变化计数，界面据此刷新

  void _bump() {
    version++;
    notifyListeners();
  }

  /// 设置变化（例如消费档位）后让界面重新计算
  void touch() => _bump();

  Future<Database> get db async {
    if (_db != null) return _db!;
    _sp = await SharedPreferences.getInstance();
    final path = p.join(await getDatabasesPath(), 'ledger.db');
    _db = await openDatabase(
      path,
      version: 1,
      onCreate: (db, _) async {
        await db.execute('''CREATE TABLE txn(
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          person INTEGER NOT NULL,
          source TEXT NOT NULL,
          order_id TEXT NOT NULL,
          time INTEGER NOT NULL,
          type TEXT NOT NULL,
          amount INTEGER NOT NULL,
          refund INTEGER NOT NULL DEFAULT 0,
          ref_order TEXT NOT NULL DEFAULT '',
          counterparty TEXT NOT NULL DEFAULT '',
          item TEXT NOT NULL DEFAULT '',
          raw_cat TEXT NOT NULL DEFAULT '',
          pay TEXT NOT NULL DEFAULT '',
          status TEXT NOT NULL DEFAULT '',
          category TEXT NOT NULL,
          cat_locked INTEGER NOT NULL DEFAULT 0,
          note TEXT NOT NULL DEFAULT '',
          excluded INTEGER NOT NULL DEFAULT 0,
          UNIQUE(person, source, order_id))''');
        await db.execute('CREATE INDEX idx_txn_time ON txn(time)');
        await db.execute('CREATE TABLE merchant_rule(merchant TEXT PRIMARY KEY, category TEXT NOT NULL)');
        await db.execute(
          'CREATE TABLE budget(scope INTEGER NOT NULL, category TEXT NOT NULL, cents INTEGER NOT NULL, PRIMARY KEY(scope, category))',
        );
        await db.execute('''CREATE TABLE import_log(
          id INTEGER PRIMARY KEY AUTOINCREMENT, person INTEGER, source TEXT, owner TEXT,
          start INTEGER, end_time INTEGER, imported_at INTEGER, added INTEGER, updated INTEGER, total INTEGER)''');
      },
    );
    return _db!;
  }

  // ------------------------------------------------------------------ 账单

  static Txn _toTxn(Map<String, Object?> r) => Txn(
    id: r['id'] as int,
    person: r['person'] as int,
    source: r['source'] as String,
    orderId: r['order_id'] as String,
    time: r['time'] as int,
    type: txnTypeFromName(r['type'] as String),
    amountCents: r['amount'] as int,
    refundCents: r['refund'] as int,
    refOrder: r['ref_order'] as String,
    counterparty: r['counterparty'] as String,
    item: r['item'] as String,
    rawCategory: r['raw_cat'] as String,
    payMethod: r['pay'] as String,
    status: r['status'] as String,
    category: r['category'] as String,
    catLocked: (r['cat_locked'] as int) != 0,
    note: r['note'] as String,
    excluded: (r['excluded'] as int) != 0,
  );

  static Map<String, Object?> _values(Txn t) => {
    'person': t.person,
    'source': t.source,
    'order_id': t.orderId,
    'time': t.time,
    'type': txnTypeName(t.type),
    'amount': t.amountCents,
    'refund': t.refundCents,
    'ref_order': t.refOrder,
    'counterparty': t.counterparty,
    'item': t.item,
    'raw_cat': t.rawCategory,
    'pay': t.payMethod,
    'status': t.status,
    'category': t.category,
    'cat_locked': t.catLocked ? 1 : 0,
    'note': t.note,
    'excluded': t.excluded ? 1 : 0,
  };

  /// 全部记录（统计需要看前后几个月，数据量不大，直接全读）
  Future<List<Txn>> all() async => (await (await db).query('txn', orderBy: 'time DESC')).map(_toTxn).toList();

  Future<bool> hasData() async => (await (await db).rawQuery('SELECT 1 FROM txn LIMIT 1')).isNotEmpty;

  /// 手动记账 / 编辑
  Future<int> save(Txn t) async {
    final d = await db;
    int id;
    if (t.id == 0) {
      final tt = t.orderId.isEmpty ? t.copyWith(orderId: 'm-${DateTime.now().microsecondsSinceEpoch}') : t;
      id = await d.insert('txn', _values(tt));
    } else {
      await d.update('txn', _values(t), where: 'id=?', whereArgs: [t.id]);
      id = t.id;
    }
    _bump();
    return id;
  }

  Future<void> delete(int id) async {
    await (await db).delete('txn', where: 'id=?', whereArgs: [id]);
    _bump();
  }

  /// 导入：按 (人, 来源, 交易单号) 去重。
  /// 已存在的记录更新金额、状态、退款等账单字段；用户改过的分类、备注、"不计入"保持不变。
  Future<UpsertResult> upsert(List<Txn> records, String Function(Txn) categorize) async {
    var added = 0, updated = 0, same = 0;
    await (await db).transaction((tx) async {
      for (final r in records) {
        final rows = await tx.query(
          'txn',
          where: 'person=? AND source=? AND order_id=?',
          whereArgs: [r.person, r.source, r.orderId],
        );
        final old = rows.isEmpty ? null : _toTxn(rows.first);
        if (old == null) {
          await tx.insert('txn', _values(r.copyWith(category: categorize(r))));
          added++;
        } else {
          final merged = r.copyWith(
            id: old.id,
            category: old.catLocked || !Categories.isUnknown(old.category) ? old.category : categorize(r),
            catLocked: old.catLocked,
            note: old.note,
            excluded: old.excluded,
          );
          if (merged.sameAs(old)) {
            same++;
            continue;
          }
          await tx.update('txn', _values(merged), where: 'id=?', whereArgs: [old.id]);
          updated++;
        }
      }
    });
    _bump();
    return UpsertResult(added, updated, same);
  }

  /// 未识别分类、且用户没改过的记录（交给 AI）
  Future<List<Txn>> unknownCategory() async => (await (await db).query(
    'txn',
    where: 'cat_locked=0 AND category IN (?, ?)',
    whereArgs: [Categories.other, Categories.otherIn],
  )).map(_toTxn).toList();

  Future<void> setCategories(Map<int, String> map) async {
    if (map.isEmpty) return;
    await (await db).transaction((tx) async {
      for (final e in map.entries) {
        await tx.update('txn', {'category': e.value}, where: 'id=? AND cat_locked=0', whereArgs: [e.key]);
      }
    });
    _bump();
  }

  /// 用户改了一笔的分类：这一笔锁定，同一商户、同收支方向、没手动改过的记录一起改，并记住规则。
  /// 返回一起改了多少笔。
  Future<int> recategorize(Txn t, String category) async {
    final d = await db;
    await d.update('txn', {'category': category, 'cat_locked': 1}, where: 'id=?', whereArgs: [t.id]);
    var n = 0;
    if (t.counterparty.trim().isNotEmpty && t.counterparty != '/') {
      n = await d.update(
        'txn',
        {'category': category},
        where: 'counterparty=? AND type=? AND cat_locked=0 AND id<>?',
        whereArgs: [t.counterparty, txnTypeName(t.type), t.id],
      );
      await setRule(t.counterparty, category);
    }
    _bump();
    return n;
  }

  Future<void> deletePerson(int person) async {
    final d = await db;
    await d.delete('txn', where: 'person=?', whereArgs: [person]);
    await d.delete('import_log', where: 'person=?', whereArgs: [person]);
    _bump();
  }

  // ------------------------------------------------------------------ 商户规则

  Future<Map<String, String>> rules() async => {
    for (final r in await (await db).query('merchant_rule')) r['merchant'] as String: r['category'] as String,
  };

  Future<void> setRule(String merchant, String category) async => (await db).insert('merchant_rule', {
    'merchant': merchant,
    'category': category,
  }, conflictAlgorithm: ConflictAlgorithm.replace);

  // ------------------------------------------------------------------ 预算

  Future<Map<String, int>> budgets(int scope) async => {
    for (final r in await (await db).query('budget', where: 'scope=?', whereArgs: [scope]))
      r['category'] as String: r['cents'] as int,
  };

  Future<void> setBudget(int scope, String category, int cents) async {
    final d = await db;
    if (cents <= 0) {
      await d.delete('budget', where: 'scope=? AND category=?', whereArgs: [scope, category]);
    } else {
      await d.insert('budget', {
        'scope': scope,
        'category': category,
        'cents': cents,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    _bump();
  }

  // ------------------------------------------------------------------ 导入记录

  Future<void> logImport(ImportLog l) async {
    await (await db).insert('import_log', {
      'person': l.person,
      'source': l.source,
      'owner': l.owner,
      'start': l.start,
      'end_time': l.end,
      'imported_at': l.importedAt,
      'added': l.added,
      'updated': l.updated,
      'total': l.total,
    });
    _bump();
  }

  Future<List<ImportLog>> imports() async => [
    for (final r in await (await db).rawQuery('SELECT * FROM import_log ORDER BY imported_at DESC LIMIT 50'))
      ImportLog(
        r['id'] as int,
        r['person'] as int,
        r['source'] as String,
        r['owner'] as String,
        r['start'] as int,
        r['end_time'] as int,
        r['imported_at'] as int,
        r['added'] as int,
        r['updated'] as int,
        r['total'] as int,
      ),
  ];

  static String covKey(int person, String source) => '$person|$source';

  /// 每个人每个来源，已导入账单覆盖到的最晚时间
  Future<Map<String, int>> coverage() async => {
    for (final r in await (await db).rawQuery(
      'SELECT person, source, MAX(end_time) AS v FROM import_log GROUP BY person, source',
    ))
      covKey(r['person'] as int, r['source'] as String): r['v'] as int,
  };

  /// 每个人每个来源，已导入账单覆盖到的最早时间
  Future<Map<String, int>> coverageStart() async => {
    for (final r in await (await db).rawQuery(
      'SELECT person, source, MIN(start) AS v FROM import_log GROUP BY person, source',
    ))
      covKey(r['person'] as int, r['source'] as String): r['v'] as int,
  };

  // ------------------------------------------------------------------ 设置（本机）

  static const _p = 'ledger.';

  bool get aiEnabled => _sp.getBool('${_p}ai_enabled') ?? false;
  set aiEnabled(bool v) => _sp.setBool('${_p}ai_enabled', v);

  String name(int person) => switch (person) {
    Person.me => _sp.getString('${_p}name_0') ?? '我',
    Person.her => _sp.getString('${_p}name_1') ?? '她',
    _ => '合并',
  };

  Future<void> setName(int person, String v) async {
    if (v.trim().isEmpty) {
      await _sp.remove('${_p}name_$person');
    } else {
      await _sp.setString('${_p}name_$person', v.trim());
    }
    _bump();
  }

  /// 账单主人（微信昵称 / 支付宝账号）→ 我 / 她
  int? ownerOf(String key) => _sp.getInt('${_p}owner:$key');
  Future<void> setOwner(String key, int person) => _sp.setInt('${_p}owner:$key', person);

  /// 当前查看的视图：0 我，1 她，2 合并
  int get scope => _sp.getInt('${_p}scope') ?? Person.both;
  set scope(int v) => _sp.setInt('${_p}scope', v);

  Level level(String cat) => Level.byName(_sp.getString('${_p}level:$cat') ?? '') ?? Categories.defaultLevel(cat);
  Future<void> setLevel(String cat, Level l) => _sp.setString('${_p}level:$cat', l.name);
  Map<String, Level> levelMap() => {for (final c in Categories.expense) c: level(c)};

  String get lastNotifiedMonth => _sp.getString('${_p}notified_month') ?? '';
  set lastNotifiedMonth(String v) => _sp.setString('${_p}notified_month', v);

  List<String>? aiReview(String key) {
    final s = _sp.getString('${_p}review:$key');
    return s == null ? null : (jsonDecode(s) as List).cast<String>();
  }

  Future<void> setAiReview(String key, List<String> v) => _sp.setString('${_p}review:$key', jsonEncode(v));

  /// 页面分区折叠状态（记住用户上次的选择）
  bool folded(String key, {bool def = false}) => _sp.getBool('${_p}fold:$key') ?? def;
  Future<void> setFolded(String key, bool v) => _sp.setBool('${_p}fold:$key', v);

  /// 批量设置“已删除”（不计入）；导入的账单删除后重新导入也不会回来
  Future<void> setExcluded(Iterable<int> ids, bool v) async {
    final d = await db;
    final list = ids.toList();
    if (list.isEmpty) return;
    await d.update(
      'txn',
      {'excluded': v ? 1 : 0},
      where: 'id IN (${List.filled(list.length, '?').join(',')})',
      whereArgs: list,
    );
    _bump();
  }
}
