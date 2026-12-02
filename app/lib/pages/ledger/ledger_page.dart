import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'common.dart';
import 'import_tab.dart';
import 'list_tab.dart';
import 'report_tab.dart';
import 'settings_tab.dart';

/// 记账（双人账单分析）。账单只存在本机。
class LedgerPage extends StatefulWidget {
  const LedgerPage({super.key});

  /// 从邮箱 / 文件管理“用 艾米 打开”账单时，原生层把文件拷到缓存目录后通过这个通道传路径
  static const incoming = MethodChannel('amy/incoming');

  /// 外部打开的文件路径（主页面切到记账页后处理）
  static final pending = ValueNotifier<List<String>>([]);

  @override
  State<LedgerPage> createState() => _LedgerPageState();
}

class _LedgerPageState extends State<LedgerPage> with SingleTickerProviderStateMixin {
  final c = LedgerController();
  late final tabs = TabController(length: 4, vsync: this);

  @override
  void initState() {
    super.initState();
    c.askPassword = (name, wrong) => askZipPassword(context, name, wrong);
    c.askOwner = (bill) => askBillOwner(context, bill);
    c.addListener(_sync);
    tabs.addListener(() {
      if (tabs.index != c.tab) c.setTab(tabs.index);
    });
    LedgerPage.pending.addListener(_takePending);
    WidgetsBinding.instance.addPostFrameCallback((_) => _takePending());
  }

  void _sync() {
    if (tabs.index != c.tab) tabs.animateTo(c.tab);
    if (mounted) setState(() {});
  }

  Future<void> _takePending() async {
    final paths = LedgerPage.pending.value;
    if (paths.isEmpty) return;
    LedgerPage.pending.value = [];
    final files = <(String, Uint8List)>[];
    for (final p in paths) {
      final f = File(p);
      if (await f.exists()) {
        files.add((p.split('/').last, await f.readAsBytes()));
        unawaited(f.delete().then((_) {}, onError: (_) {}));
      }
    }
    await c.runImport(files);
  }

  @override
  void dispose() {
    LedgerPage.pending.removeListener(_takePending);
    c.removeListener(_sync);
    c.dispose();
    tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // 底部导航已经写着“记账”，顶部只放子页签，省出空间
      appBar: AppBar(
        toolbarHeight: 0,
        bottom: TabBar(
          controller: tabs,
          tabs: const [
            Tab(text: '总结'),
            Tab(text: '明细'),
            Tab(text: '导入'),
            Tab(text: '设置'),
          ],
        ),
      ),
      body: TabBarView(controller: tabs, children: [ReportTab(c), ListTab(c), ImportTab(c), LedgerSettingsTab(c)]),
    );
  }
}
