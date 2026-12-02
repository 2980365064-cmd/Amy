import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../ledger/categories.dart';
import '../../ledger/model.dart';
import '../../ledger/parser.dart';
import '../../ledger/service.dart';
import '../../ledger/store.dart';
import '../../theme.dart';

const expenseColor = Neon.red;
const incomeColor = Neon.green;

/// 分类颜色：每个分类固定一种柔和色，深色背景上彼此能区分开
const _catColors = {
  '餐饮': Color(0xFFE8A25C),
  '外卖': Color(0xFFEC8566),
  '咖啡饮品': Color(0xFFC99B7B),
  '零食': Color(0xFFE6C766),
  '买菜': Color(0xFF7CCB8A),
  '超市日用': Color(0xFF62C4B6),
  '交通': Color(0xFF6AA7EC),
  '打车': Color(0xFF8E98F0),
  '购物': Color(0xFFE47FB2),
  '数码': Color(0xFF9DAAC6),
  '服饰美妆': Color(0xFFD889D6),
  '娱乐': Color(0xFFB08AEC),
  '订阅会员': Color(0xFF9B7FE0),
  '住房': Color(0xFF52B4DE),
  '水电通讯': Color(0xFF7DD3E2),
  '医疗': Color(0xFFEC7A7A),
  '学习': Color(0xFF9ACD6A),
  '旅行': Color(0xFF52D2B0),
  '快递物流': Color(0xFFC9AF78),
  '人情红包': Color(0xFFE8666E),
  '转账': Color(0xFF8C9DBA),
  '其他': Color(0xFF7A869E),
  '工资': Color(0xFF5FD39A),
  '红包': Color(0xFFE8666E),
  '理财': Color(0xFFE6C766),
  '其他收入': Color(0xFF7A869E),
};

Color catColor(String c) => _catColors[c] ?? Neon.textDim;

Color levelColor(Level l) => switch (l) {
  Level.need => const Color(0xFF6AA7EC),
  Level.flex => const Color(0xFFE6C766),
  Level.want => const Color(0xFFE47FB2),
};

Color personColor(int p) => p == Person.me ? Neon.cyan : Neon.pink;

String fmtFull(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
}

String fmtHm(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}

String fmtMdHm(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${d.month}月${d.day}日 ${fmtHm(ms)}';
}

int? parseFull(String s) {
  final m = RegExp(r'^(\d{4})-(\d{1,2})-(\d{1,2}) (\d{1,2}):(\d{2})$').firstMatch(s.trim());
  if (m == null) return null;
  final p = [for (var i = 1; i <= 5; i++) int.parse(m.group(i)!)];
  final d = DateTime(p[0], p[1], p[2], p[3], p[4]);
  if (d.month != p[1] || d.day != p[2]) return null;
  return d.millisecondsSinceEpoch;
}

String pctText(int part, int total) {
  if (total <= 0) return '';
  final p = part * 100 ~/ total;
  return p < 1 ? '<1%' : '$p%';
}

const tnum = [FontFeature.tabularFigures()];

/// 记账页的共享状态：视图（我/她/合并）、月份、分类筛选、计算结果、导入进度
class LedgerController extends ChangeNotifier implements ImportAsker {
  LedgerController() {
    store.addListener(_reload);
    _init();
  }

  final store = LedgerStore.instance;
  late final importer = LedgerImporter(store);
  int scope = Person.both;
  YM month = defaultLedgerMonth();
  String? catFilter;
  LedgerData? data;
  int tab = 0;

  // 导入
  bool busy = false;
  final results = <ImportOutcome>[];
  String? aiStatus;

  // AI 建议
  final aiResults = <String, List<String>>{};
  final aiLoading = <String>{};
  final aiErrors = <String, String>{};

  /// 导入时向用户提问（由页面里的弹窗回答）
  Future<String?> Function(String fileName, bool wrong)? askPassword;
  Future<int?> Function(Bill bill)? askOwner;

  Future<void> _init() async {
    await store.db;
    scope = store.scope;
    await _reload();
  }

  int _seq = 0;
  Future<void> _reload() async {
    final seq = ++_seq;
    final d = await computeLedger(scope, month);
    if (seq != _seq) return; // 期间又有变化，用最新的
    data = d;
    notifyListeners();
  }

  void setScope(int s) {
    scope = s;
    store.scope = s;
    _reload();
  }

  void setMonth(YM m) {
    month = m;
    _reload();
  }

  void setTab(int t) {
    tab = t;
    notifyListeners();
  }

  void filterCategory(String? c) {
    catFilter = c;
    notifyListeners();
  }

  /// 依次导入多个文件
  Future<void> runImport(List<(String, Uint8List)> files) async {
    if (busy || files.isEmpty) return;
    busy = true;
    results.clear();
    aiStatus = null;
    tab = 2;
    notifyListeners();
    try {
      for (final (name, bytes) in files) {
        results.addAll(await importer.importBytes(name, bytes, this));
        notifyListeners();
      }
    } finally {
      busy = false;
      notifyListeners();
    }
    if (results.any((r) => r.ok) && store.aiEnabled) {
      aiStatus = '✨ AI 正在给没认出的商户分类…';
      notifyListeners();
      int n;
      try {
        n = await importer.aiClassify();
      } catch (_) {
        n = -1;
      }
      aiStatus = n > 0 ? '✨ AI 帮忙分好了 $n 笔' : (n == 0 ? null : 'AI 分类失败，可以稍后在明细里手动改');
      notifyListeners();
    }
  }

  @override
  Future<String?> password(String fileName, bool wrong) async => askPassword?.call(fileName, wrong);

  @override
  Future<int?> owner(Bill bill) async => askOwner?.call(bill);

  @override
  void dispose() {
    store.removeListener(_reload);
    super.dispose();
  }
}

// ------------------------------------------------------------------ 小组件

/// 我 / 她 / 合并
class ScopeBar extends StatelessWidget {
  const ScopeBar(this.c, {super.key});
  final LedgerController c;
  @override
  Widget build(BuildContext context) {
    final s = c.store;
    return SizedBox(
      height: 36,
      child: SegmentedButton<int>(
        showSelectedIcon: false,
        style: const ButtonStyle(
          visualDensity: VisualDensity.compact,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 6)),
        ),
        segments: [
          ButtonSegment(value: Person.me, label: Text(s.name(Person.me))),
          ButtonSegment(value: Person.her, label: Text(s.name(Person.her))),
          const ButtonSegment(value: Person.both, label: Text('合并')),
        ],
        selected: {c.scope},
        onSelectionChanged: (v) => c.setScope(v.first),
      ),
    );
  }
}

/// ‹ 11月 ›
class MonthPill extends StatelessWidget {
  const MonthPill(this.c, {super.key});
  final LedgerController c;
  @override
  Widget build(BuildContext context) {
    final now = YM.now();
    final m = c.month;
    final canNext = m.isBefore(now);
    return Container(
      height: 36,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        color: Neon.glass,
        border: Border.all(color: Neon.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.chevron_left, size: 20),
            onPressed: () => c.setMonth(m.minus(1)),
          ),
          Text(
            m.year == now.year ? '${m.month}月' : '${m.year}年${m.month}月',
            style: const TextStyle(fontWeight: FontWeight.w700, color: Neon.cyan),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.chevron_right, size: 20, color: canNext ? null : Neon.textDim.withValues(alpha: .3)),
            onPressed: canNext ? () => c.setMonth(m.plus(1)) : null,
          ),
        ],
      ),
    );
  }
}

class CatIcon extends StatelessWidget {
  const CatIcon(this.category, {super.key, this.size = 38});
  final String category;
  final double size;
  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: catColor(category).withValues(alpha: .30),
        border: Border.all(color: catColor(category).withValues(alpha: .55)),
      ),
      child: Text(Categories.emoji(category), style: TextStyle(fontSize: size * .45)),
    );
  }
}

class MiniRow extends StatelessWidget {
  const MiniRow({
    super.key,
    required this.category,
    required this.title,
    required this.sub,
    required this.amount,
    this.onTap,
  });
  final String category, title, sub, amount;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          CatIcon(category, size: 30),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14)),
                Text(
                  sub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: Neon.textDim),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            amount,
            style: const TextStyle(fontWeight: FontWeight.w700, fontFeatures: tnum),
          ),
        ],
      ),
    ),
  );
}

class Bullet extends StatelessWidget {
  const Bullet(this.text, {super.key, this.color = Neon.cyan});
  final String text;
  final Color color;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          margin: const EdgeInsets.only(top: 7, right: 10),
          width: 6,
          height: 6,
          decoration: BoxDecoration(shape: BoxShape.circle, color: color, boxShadow: Neon.glow(color, blur: 6)),
        ),
        Expanded(child: Text(text, style: const TextStyle(fontSize: 14, height: 1.5))),
      ],
    ),
  );
}

/// 分段横条（必要/弹性/可省、两人占比）
class StackBar extends StatelessWidget {
  const StackBar(this.parts, {super.key, this.height = 8});
  final List<(Color, int)> parts;
  final double height;
  @override
  Widget build(BuildContext context) {
    final pos = parts.where((p) => p.$2 > 0).toList();
    return ClipRRect(
      borderRadius: BorderRadius.circular(height),
      child: SizedBox(
        height: height,
        child: pos.isEmpty
            ? Container(color: Neon.line)
            : Row(
                children: [
                  for (final p in pos)
                    Expanded(
                      flex: p.$2,
                      child: Container(color: p.$1),
                    ),
                ],
              ),
      ),
    );
  }
}

/// 单色进度条
class ProgressLine extends StatelessWidget {
  const ProgressLine(this.ratio, {super.key, required this.color, this.height = 5});
  final double ratio;
  final Color color;
  final double height;
  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(height),
    child: SizedBox(
      height: height,
      child: Stack(
        children: [
          Container(color: Neon.line),
          FractionallySizedBox(
            widthFactor: ratio.clamp(.02, 1.0),
            child: Container(
              decoration: BoxDecoration(color: color, boxShadow: Neon.glow(color, blur: 6, opacity: .6)),
            ),
          ),
        ],
      ),
    ),
  );
}

Widget hairline() => Container(height: 1, color: Neon.line, margin: const EdgeInsets.symmetric(vertical: 6));

/// 带标题的确认 / 表单弹窗
Future<T?> neonDialog<T>(
  BuildContext context, {
  required String title,
  String? sub,
  required Widget body,
  List<Widget>? actions,
}) => showDialog<T>(
  context: context,
  builder: (c) => AlertDialog(
    title: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        if (sub != null) Text(sub, style: const TextStyle(fontSize: 12, color: Neon.textDim)),
      ],
    ),
    content: SizedBox(width: 420, child: body),
    actions: actions,
  ),
);

class ChipSel extends StatelessWidget {
  const ChipSel(this.label, this.selected, this.onTap, {super.key, this.color = Neon.cyan, this.dot = false});
  final String label;
  final bool dot;
  final bool selected;
  final VoidCallback onTap;
  final Color color;
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(18),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        color: selected ? color.withValues(alpha: .18) : Colors.transparent,
        border: Border.all(color: selected ? color.withValues(alpha: .8) : Neon.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dot)
            Container(
              width: 7,
              height: 7,
              margin: const EdgeInsets.only(right: 6),
              decoration: BoxDecoration(shape: BoxShape.circle, color: color),
            ),
          Text(label, style: TextStyle(fontSize: 13, color: selected ? Colors.white : Neon.text)),
        ],
      ),
    ),
  );
}

/// 把异步结果包一层：失败时弹提示
Future<void> runSafe(BuildContext context, Future<void> Function() f) async {
  try {
    await f();
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }
}

Timer? debounce(Timer? t, VoidCallback f) {
  t?.cancel();
  return Timer(const Duration(milliseconds: 250), f);
}

/// 可折叠分区：标题行点击展开/收起，状态持久保存
class Fold extends StatefulWidget {
  const Fold(this.id, this.title, {super.key, required this.child, this.folded = false, this.summary, this.trailing});
  final String id;
  final String title;
  final Widget child;
  final bool folded; // 默认是否收起
  final String? summary; // 收起时显示在标题右侧的一句话
  final Widget? trailing;
  @override
  State<Fold> createState() => _FoldState();
}

class _FoldState extends State<Fold> {
  final s = LedgerStore.instance;
  late bool folded = s.folded(widget.id, def: widget.folded);

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      InkWell(
        onTap: () {
          setState(() => folded = !folded);
          s.setFolded(widget.id, folded);
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(2, 14, 2, 6),
          child: Row(
            children: [
              Container(width: 2, height: 12, color: Neon.cyan),
              const SizedBox(width: 8),
              Text(
                widget.title,
                style: const TextStyle(
                  color: Neon.textDim,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                  letterSpacing: .5,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: folded && widget.summary != null
                    ? Text(
                        widget.summary!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 12, color: Neon.textDim),
                      )
                    : const SizedBox.shrink(),
              ),
              ?widget.trailing,
              Icon(folded ? Icons.expand_more : Icons.expand_less, size: 18, color: Neon.textDim),
            ],
          ),
        ),
      ),
      AnimatedSize(
        duration: const Duration(milliseconds: 180),
        alignment: Alignment.topCenter,
        child: folded ? const SizedBox(width: double.infinity) : widget.child,
      ),
    ],
  );
}
