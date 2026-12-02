// 记账：数据模型（移植自 auto-ledger/core/Model.kt）

enum TxnType { expense, income, refund }

TxnType txnTypeFromName(String s) => switch (s.toUpperCase()) {
      'INCOME' => TxnType.income,
      'REFUND' => TxnType.refund,
      _ => TxnType.expense,
    };

String txnTypeName(TxnType t) => t.name.toUpperCase();

class Source {
  static const wechat = 'wechat';
  static const alipay = 'alipay';
  static const manual = 'manual';

  static String label(String s) => switch (s) {
        wechat => '微信',
        alipay => '支付宝',
        _ => '手动',
      };
}

/// 人：0 = 我，1 = 她。视图里 2 = 合并。
class Person {
  static const me = 0;
  static const her = 1;
  static const both = 2;
}

/// 一条账单记录（导入或手动记的）
class Txn {
  const Txn({
    this.id = 0,
    this.person = Person.me,
    this.source = Source.manual,
    this.orderId = '',
    this.time = 0,
    this.type = TxnType.expense,
    this.amountCents = 0,
    this.refundCents = 0,
    this.refOrder = '',
    this.counterparty = '',
    this.item = '',
    this.rawCategory = '',
    this.payMethod = '',
    this.status = '',
    this.category = '其他',
    this.catLocked = false,
    this.note = '',
    this.excluded = false,
  });

  final int id;
  final int person;
  final String source;

  /// 微信 / 支付宝的交易单号，用于重复导入时去重
  final String orderId;
  final int time; // 毫秒时间戳
  final TxnType type;
  final int amountCents;

  /// 账单里写明已退的金额（微信"已全额退款""已退款￥x"）
  final int refundCents;

  /// 退款记录对应的原订单号（支付宝）
  final String refOrder;
  final String counterparty;
  final String item;

  /// 支付宝的"交易分类"或微信的"交易类型"
  final String rawCategory;
  final String payMethod;
  final String status;
  final String category;

  /// 用户手动改过分类，重新导入时不覆盖
  final bool catLocked;
  final String note;

  /// 用户选择不计入统计
  final bool excluded;

  /// 用来显示和归并的商户名
  String get merchant => Merchant.name(counterparty, item);

  Txn copyWith({
    int? id,
    int? person,
    String? source,
    String? orderId,
    int? time,
    TxnType? type,
    int? amountCents,
    int? refundCents,
    String? refOrder,
    String? counterparty,
    String? item,
    String? rawCategory,
    String? payMethod,
    String? status,
    String? category,
    bool? catLocked,
    String? note,
    bool? excluded,
  }) =>
      Txn(
        id: id ?? this.id,
        person: person ?? this.person,
        source: source ?? this.source,
        orderId: orderId ?? this.orderId,
        time: time ?? this.time,
        type: type ?? this.type,
        amountCents: amountCents ?? this.amountCents,
        refundCents: refundCents ?? this.refundCents,
        refOrder: refOrder ?? this.refOrder,
        counterparty: counterparty ?? this.counterparty,
        item: item ?? this.item,
        rawCategory: rawCategory ?? this.rawCategory,
        payMethod: payMethod ?? this.payMethod,
        status: status ?? this.status,
        category: category ?? this.category,
        catLocked: catLocked ?? this.catLocked,
        note: note ?? this.note,
        excluded: excluded ?? this.excluded,
      );

  /// 值相等（导入时判断记录有没有变化）
  bool sameAs(Txn o) =>
      id == o.id &&
      person == o.person &&
      source == o.source &&
      orderId == o.orderId &&
      time == o.time &&
      type == o.type &&
      amountCents == o.amountCents &&
      refundCents == o.refundCents &&
      refOrder == o.refOrder &&
      counterparty == o.counterparty &&
      item == o.item &&
      rawCategory == o.rawCategory &&
      payMethod == o.payMethod &&
      status == o.status &&
      category == o.category &&
      catLocked == o.catLocked &&
      note == o.note &&
      excluded == o.excluded;
}

class Merchant {
  static const _empty = {'', '/', '-', '无'};

  static String name(String counterparty, String item) {
    final c = counterparty.trim();
    if (!_empty.contains(c)) return c;
    final i = item.trim();
    if (_empty.contains(i)) return '';
    return i.length > 24 ? i.substring(0, 24) : i;
  }
}

/// 分 → "1234.50"
String yuan(int cents) {
  final neg = cents < 0;
  final a = cents.abs();
  return '${neg ? '-' : ''}${a ~/ 100}.${(a % 100).toString().padLeft(2, '0')}';
}

/// 去掉多余的 .00，用在概览里
String yuanShort(int cents) {
  final s = yuan(cents);
  return s.endsWith('.00') ? s.substring(0, s.length - 3) : s;
}

/// "1,234.567" / "¥12" → 分（四舍五入），无法解析返回 null
int? parseCents(String s) {
  final t = s.trim().replaceAll(',', '').replaceAll('¥', '').replaceAll('￥', '');
  final m = RegExp(r'^([+-]?)(\d*)(?:\.(\d*))?$').firstMatch(t);
  if (m == null) return null;
  final intPart = m.group(2) ?? '';
  final frac = m.group(3) ?? '';
  if (intPart.isEmpty && frac.isEmpty) return null;
  var cents = (int.tryParse(intPart.isEmpty ? '0' : intPart) ?? 0) * 100;
  final f = frac.padRight(3, '0');
  cents += int.parse(f.substring(0, 2));
  if (int.parse(f[2]) >= 5) cents += 1; // HALF_UP（按绝对值）
  return m.group(1) == '-' ? -cents : cents;
}

/// ¥1,234 / ¥12.50
String cny(int cents, {bool sign = false}) {
  final a = cents.abs();
  String group(int n) {
    final s = n.toString();
    final b = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
      b.write(s[i]);
    }
    return b.toString();
  }

  final body = a % 100 == 0 ? group(a ~/ 100) : '${group(a ~/ 100)}.${(a % 100).toString().padLeft(2, '0')}';
  final prefix = cents < 0 ? '-' : (sign && cents > 0 ? '+' : '');
  return '$prefix¥$body';
}

/// 年月
class YM implements Comparable<YM> {
  const YM(this.year, this.month);
  final int year, month;

  factory YM.of(DateTime d) => YM(d.year, d.month);
  factory YM.fromMs(int ms) => YM.of(DateTime.fromMillisecondsSinceEpoch(ms));
  factory YM.now() => YM.of(DateTime.now());
  static YM? parse(String s) {
    final m = RegExp(r'^(\d{4})-(\d{2})$').firstMatch(s);
    return m == null ? null : YM(int.parse(m.group(1)!), int.parse(m.group(2)!));
  }

  YM plus(int months) {
    final total = year * 12 + (month - 1) + months;
    return YM(total ~/ 12, total % 12 + 1);
  }

  YM minus(int months) => plus(-months);

  int get lengthOfMonth => DateTime(year, month + 1, 0).day;
  DateTime atDay(int d) => DateTime(year, month, d);
  DateTime get atEndOfMonth => DateTime(year, month, lengthOfMonth);

  bool isAfter(YM o) => compareTo(o) > 0;
  bool isBefore(YM o) => compareTo(o) < 0;

  @override
  int compareTo(YM o) => year != o.year ? year - o.year : month - o.month;
  @override
  bool operator ==(Object other) => other is YM && other.year == year && other.month == month;
  @override
  int get hashCode => year * 13 + month;
  @override
  String toString() => '$year-${month.toString().padLeft(2, '0')}';
}

DateTime dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);
DateTime localDate(int ms) => dateOnly(DateTime.fromMillisecondsSinceEpoch(ms));

/// 稳定排序（Dart 的 List.sort 不保证稳定，统计结果的先后顺序要和原版一致）
List<T> stableSorted<T>(Iterable<T> items, int Function(T a, T b) compare) {
  final indexed = items.toList().asMap().entries.toList();
  indexed.sort((a, b) {
    final c = compare(a.value, b.value);
    return c != 0 ? c : a.key - b.key;
  });
  return [for (final e in indexed) e.value];
}

/// 保持插入顺序的分组（同 Kotlin groupBy）
Map<K, List<T>> groupBy<T, K>(Iterable<T> items, K Function(T) key) {
  final m = <K, List<T>>{};
  for (final i in items) {
    m.putIfAbsent(key(i), () => []).add(i);
  }
  return m;
}

int sumOf<T>(Iterable<T> items, int Function(T) f) => items.fold(0, (s, i) => s + f(i));

/// 第一个最大值（同 Kotlin maxByOrNull）
T? maxByOrNull<T>(Iterable<T> items, num Function(T) f) {
  T? best;
  num? bv;
  for (final i in items) {
    final v = f(i);
    if (bv == null || v > bv) {
      best = i;
      bv = v;
    }
  }
  return best;
}

/// 第一个最小值（同 Kotlin minByOrNull）
T? minByOrNull<T>(Iterable<T> items, num Function(T) f) {
  T? best;
  num? bv;
  for (final i in items) {
    final v = f(i);
    if (bv == null || v < bv) {
      best = i;
      bv = v;
    }
  }
  return best;
}
