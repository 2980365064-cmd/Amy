// 记账：解析微信 / 支付宝导出的个人对账账单（移植自 auto-ledger/core/BillParser.kt）
// - 微信：xlsx（新版）或 csv（旧版），UTF-8
// - 支付宝：csv，GBK 编码
// 按表头名称找列，兼容新旧几种格式。
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:fast_gbk/fast_gbk.dart';
import 'package:xml/xml.dart';

import 'model.dart';

class BillException implements Exception {
  BillException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 解析出来的一份账单
class Bill {
  Bill(this.source, this.owner, this.ownerKey, this.start, this.end, this.records, this.skipped);
  final String source;

  /// 账单主人（微信昵称 / 支付宝姓名）
  final String owner;

  /// 识别账单主人的唯一标识，记住它对应"我"还是"她"
  final String ownerKey;
  final int? start;
  final int? end;
  final List<Txn> records;

  /// 跳过的记录数（不计收支、失败、关闭等）
  final int skipped;
}

class BillParser {
  static bool isZip(List<int> b) => b.length > 4 && b[0] == 0x50 && b[1] == 0x4B;

  /// 是 xlsx 而不是普通压缩包
  static bool isXlsx(List<int> b) {
    if (!isZip(b)) return false;
    try {
      final a = ZipDecoder().decodeBytes(b);
      return a.files.any((f) => f.name == '[Content_Types].xml' || f.name.startsWith('xl/'));
    } catch (_) {
      return false; // 加密压缩包读不了目录内容 → 不是 xlsx
    }
  }

  static Bill parse(Uint8List bytes) {
    final List<List<String>> rows;
    if (isZip(bytes)) {
      if (!isXlsx(bytes)) throw BillException('这是压缩包，需要先解压');
      rows = readXlsx(bytes);
    } else {
      rows = readCsv(decode(bytes));
    }
    return parseRows(rows);
  }

  // ------------------------------------------------------------------ 读文件

  static String decode(List<int> b) {
    if (b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) {
      return utf8.decode(b.sublist(3));
    }
    try {
      return utf8.decode(b);
    } on FormatException {
      return gbk.decode(b);
    }
  }

  /// 支持引号和引号内逗号、换行的 CSV 读取
  static List<List<String>> readCsv(String text) {
    final rows = <List<String>>[];
    var row = <String>[];
    final cell = StringBuffer();
    var quoted = false;
    var i = 0;
    while (i < text.length) {
      final c = text[i];
      if (quoted) {
        if (c == '"') {
          if (i + 1 < text.length && text[i + 1] == '"') {
            cell.write('"');
            i++;
          } else {
            quoted = false;
          }
        } else {
          cell.write(c);
        }
      } else {
        switch (c) {
          case '"':
            quoted = true;
          case ',':
            row.add(cell.toString());
            cell.clear();
          case '\r':
            break;
          case '\n':
            row.add(cell.toString());
            cell.clear();
            rows.add(row);
            row = <String>[];
          default:
            cell.write(c);
        }
      }
      i++;
    }
    if (cell.isNotEmpty || row.isNotEmpty) {
      row.add(cell.toString());
      rows.add(row);
    }
    return rows;
  }

  static List<List<String>> readXlsx(List<int> bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    List<int>? shared;
    final sheets = <String, List<int>>{};
    for (final f in archive.files) {
      if (f.name == 'xl/sharedStrings.xml') {
        shared = f.content;
      } else if (f.name.startsWith('xl/worksheets/sheet') && f.name.endsWith('.xml')) {
        sheets[f.name] = f.content;
      }
    }
    final names = sheets.keys.toList()..sort();
    final sheet = sheets['xl/worksheets/sheet1.xml'] ?? (names.isEmpty ? null : sheets[names.first]);
    if (sheet == null) throw BillException('表格里没有工作表');

    final strings = <String>[];
    if (shared != null) {
      final doc = XmlDocument.parse(utf8.decode(shared, allowMalformed: true));
      for (final si in doc.findAllElements('si')) {
        strings.add(_textOf(si));
      }
    }
    final doc = XmlDocument.parse(utf8.decode(sheet, allowMalformed: true));
    final rows = <List<String>>[];
    for (final r in doc.findAllElements('row')) {
      final row = <String>[];
      for (final c in r.findAllElements('c')) {
        final col = _colIndex(c.getAttribute('r') ?? '');
        while (col > row.length) {
          row.add('');
        }
        final vEl = c.findAllElements('v').firstOrNull;
        final v = vEl?.innerText ?? '';
        final String value;
        switch (c.getAttribute('t')) {
          case 's':
            final k = int.tryParse(v) ?? -1;
            value = k >= 0 && k < strings.length ? strings[k] : '';
          case 'inlineStr':
            final isEl = c.findAllElements('is').firstOrNull;
            value = isEl == null ? '' : _textOf(isEl);
          default:
            value = v;
        }
        if (col >= 0 && col < row.length) {
          row[col] = value;
        } else {
          row.add(value);
        }
      }
      rows.add(row);
    }
    return rows;
  }

  static String _textOf(XmlElement e) => e.findAllElements('t').map((t) => t.innerText).join();

  static int _colIndex(String ref) {
    var n = 0;
    var seen = false;
    for (final ch in ref.codeUnits) {
      if (ch >= 0x41 && ch <= 0x5A) {
        n = n * 26 + (ch - 0x41 + 1);
        seen = true;
      } else {
        break;
      }
    }
    return seen ? n - 1 : -1;
  }

  // ------------------------------------------------------------------ 解析

  static Bill parseRows(List<List<String>> rows) {
    final hi = rows.indexWhere((r) =>
        r.any((c) => c.trim() == '交易时间' || c.trim() == '交易创建时间') && r.any((c) => c.contains('金额')));
    if (hi < 0) throw BillException('没找到账单表头，请确认是微信或支付宝导出的「用于个人对账」账单');
    final meta = rows.take(hi).map((r) => r.join(' ')).join('\n');
    final header = rows[hi].map((c) => c.trim()).toList();
    final data = rows.skip(hi + 1).where((r) => r.any((c) => c.trim().isNotEmpty)).toList();
    final wechat = meta.contains('微信') || (header.contains('当前状态') && header.contains('交易类型'));
    final (start, end) = _period(meta);
    return wechat ? _parseWechat(meta, header, data, start, end) : _parseAlipay(meta, header, data, start, end);
  }

  static (int?, int?) _period(String meta) {
    int? find(String label) {
      final m = RegExp('$label[：:]\\s*\\[?([0-9\\-/ :]+)\\]?').firstMatch(meta);
      return m == null ? null : parseTime(m.group(1)!);
    }

    final s = find('起始时间');
    var e = find('终止时间');
    final exported = find('导出时间');
    // 终止时间可能写到当天 23:59:59，实际只导出到"导出时间"
    if (e != null && exported != null && exported < e) e = exported;
    return (s, e);
  }

  static int _idx(List<String> h, List<String> names) {
    for (final n in names) {
      final i = h.indexWhere((x) => x == n);
      if (i >= 0) return i;
    }
    for (final n in names) {
      final i = h.indexWhere((x) => x.startsWith(n));
      if (i >= 0) return i;
    }
    return -1;
  }

  static String _at(List<String> r, int i) => i >= 0 && i < r.length ? r[i].trim() : '';

  static final _ymdHms = RegExp(r'^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2})(?::(\d{2}))?$');
  static final _slash = RegExp(r'^(\d{4})/(\d{1,2})/(\d{1,2}) (\d{1,2}):(\d{2})(?::(\d{2}))?$');

  /// 解析时间（北京时间）→ 毫秒时间戳
  static int? parseTime(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    // xlsx 里的时间是 Excel 序列号（1899-12-30 起的天数）
    final d = double.tryParse(s);
    if (d != null && d > 20000 && d < 80000) {
      final sec = ((d - 25569.0) * 86400.0).round();
      return (sec - 8 * 3600) * 1000;
    }
    final m = _ymdHms.firstMatch(s) ?? _slash.firstMatch(s);
    if (m == null) return null;
    final p = [for (var i = 1; i <= 6; i++) int.parse(m.group(i) ?? '0')];
    final dt = DateTime.utc(p[0], p[1], p[2], p[3], p[4], p[5]);
    // 拒绝 2 月 30 日这种非法日期
    if (dt.month != p[1] || dt.day != p[2] || p[3] > 23 || p[4] > 59 || p[5] > 59) return null;
    return dt.millisecondsSinceEpoch - 8 * 3600 * 1000;
  }

  static final _refundAmount = RegExp(r'已退款\s*[（(]?\s*[¥￥]?\s*([0-9][0-9,]*(?:\.[0-9]{1,2})?)');

  static Bill _parseWechat(String meta, List<String> header, List<List<String>> data, int? start, int? end) {
    final iTime = _idx(header, ['交易时间']);
    final iType = _idx(header, ['交易类型']);
    final iParty = _idx(header, ['交易对方']);
    final iItem = _idx(header, ['商品']);
    final iDir = _idx(header, ['收/支']);
    final iAmt = _idx(header, ['金额(元)', '金额（元）', '金额']);
    final iPay = _idx(header, ['支付方式']);
    final iStatus = _idx(header, ['当前状态']);
    final iOrder = _idx(header, ['交易单号']);
    final iNote = _idx(header, ['备注']);

    final nick = RegExp(r'微信昵称[：:]\s*\[([^\]]*)]').firstMatch(meta)?.group(1)?.trim() ?? '';
    final out = <Txn>[];
    var skipped = 0;
    for (final r in data) {
      final time = parseTime(_at(r, iTime));
      final amount = parseCents(_at(r, iAmt));
      final status = _at(r, iStatus);
      final rawType = _at(r, iType);
      final dir = _at(r, iDir);
      if (time == null || amount == null || amount <= 0 || ['失败', '已关闭', '已撤销'].any(status.contains)) {
        skipped++;
        continue;
      }
      final TxnType type;
      if (dir == '收入' && rawType.contains('退款')) {
        type = TxnType.refund;
      } else if (dir == '支出') {
        type = TxnType.expense;
      } else if (dir == '收入') {
        type = TxnType.income;
      } else {
        skipped++; // 中性交易：充值、提现、零钱通、信用卡还款
        continue;
      }
      int refund;
      if (type != TxnType.expense) {
        refund = 0;
      } else if (status.contains('全额退款') || status.contains('对方已退还') || status.contains('已退还')) {
        refund = amount;
      } else {
        final g = _refundAmount.firstMatch(status)?.group(1);
        refund = g == null ? 0 : (parseCents(g) ?? 0);
      }
      final noteRaw = _at(r, iNote);
      final note = noteRaw == '/' ? '' : noteRaw;
      final order = _at(r, iOrder);
      final item = _at(r, iItem);
      out.add(Txn(
        source: Source.wechat,
        orderId: order.isEmpty ? 'wx-$time-$amount' : order,
        time: time,
        type: type,
        amountCents: amount,
        refundCents: refund > amount ? amount : refund,
        counterparty: _at(r, iParty),
        item: note.isNotEmpty ? '$item $note' : item,
        rawCategory: rawType,
        payMethod: _at(r, iPay),
        status: status,
      ));
    }
    return Bill(Source.wechat, nick.isEmpty ? '微信用户' : nick, 'wechat:$nick', start, end, out, skipped);
  }

  static Bill _parseAlipay(String meta, List<String> header, List<List<String>> data, int? start, int? end) {
    final iTime = _idx(header, ['交易时间', '交易创建时间', '付款时间']);
    final iCat = _idx(header, ['交易分类', '类型']);
    final iParty = _idx(header, ['交易对方']);
    final iItem = _idx(header, ['商品说明', '商品名称']);
    final iDir = _idx(header, ['收/支']);
    final iAmt = _idx(header, ['金额', '金额（元）', '金额(元)']);
    final iPay = _idx(header, ['收/付款方式']);
    final iStatus = _idx(header, ['交易状态']);
    final iOrder = _idx(header, ['交易订单号', '交易号']);
    final iRefund = _idx(header, ['成功退款（元）', '成功退款(元)', '成功退款']);

    final name = RegExp(r'姓名[：:]\s*\[?([^\]\n]+?)\]?\s*(?:\n|$)').firstMatch(meta)?.group(1)?.trim() ?? '';
    final account = RegExp(r'(?:支付宝账户|账号)[：:]\s*\[?([^\]\s]+)\]?').firstMatch(meta)?.group(1)?.trim() ?? '';

    final out = <Txn>[];
    var skipped = 0;
    for (final r in data) {
      final time = parseTime(_at(r, iTime));
      final amount = parseCents(_at(r, iAmt));
      final status = _at(r, iStatus);
      final dir = _at(r, iDir);
      final cat = _at(r, iCat);
      final party = _at(r, iParty);
      final item = _at(r, iItem);
      final pay = _at(r, iPay);
      if (time == null || amount == null || amount <= 0 || ['关闭', '失败', '撤销'].any(status.contains)) {
        skipped++;
        continue;
      }
      final isRefund = cat == '退款' || status.contains('退款成功') || item.startsWith('退款');
      final TxnType type;
      if (isRefund && dir != '支出') {
        type = TxnType.refund;
      } else if (dir == '支出') {
        type = TxnType.expense;
      } else if (dir == '收入') {
        type = TxnType.income;
      } else if (pay.contains('小荷包') &&
          !party.contains('小荷包') &&
          !item.contains('小荷包') &&
          cat != '投资理财' &&
          cat != '账户存取') {
        // 用"小荷包"付的钱支付宝记成不计收支，但它是真实消费
        type = TxnType.expense;
      } else {
        skipped++; // 余额宝、充值提现、还款等
        continue;
      }
      final order = _at(r, iOrder);
      var refund = 0;
      if (type == TxnType.expense) {
        refund = parseCents(_at(r, iRefund)) ?? 0;
        if (refund > amount) refund = amount;
      }
      out.add(Txn(
        source: Source.alipay,
        orderId: order.isEmpty ? 'ali-$time-$amount' : order,
        time: time,
        type: type,
        amountCents: amount,
        refundCents: refund,
        // 退款单号形如 "原订单号_xxxx"
        refOrder: type == TxnType.refund ? order.split('_').first : '',
        counterparty: party,
        item: item,
        rawCategory: cat,
        payMethod: pay,
        status: status,
      ));
    }
    final key = account.isEmpty ? name : account;
    final owner = name.isNotEmpty ? name : (account.isNotEmpty ? account : '支付宝用户');
    return Bill(Source.alipay, owner, 'alipay:$key', start, end, out, skipped);
  }
}
