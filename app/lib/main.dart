import 'package:amy_actions/amy_actions.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'overlay.dart';
import 'pages/clients_page.dart';
import 'pages/claude_page.dart';
import 'pages/voice_input.dart';
import 'pages/birthdays_page.dart';
import 'pages/files_page.dart';
import 'pages/home_page.dart';
import 'pages/ledger/ledger_page.dart';
import 'ledger/store.dart';
import 'pages/record_page.dart';
import 'pages/recording_detail.dart';
import 'pages/questions_page.dart';
import 'reminders.dart';
import 'state.dart';
import 'theme.dart';

final navKey = GlobalKey<NavigatorState>();

/// 悬浮窗的入口（独立引擎）
@pragma('vm:entry-point')
void overlayMain() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const OverlayApp());
}

/// 悬浮窗快捷动作：todo 说一句 / record 录会议 / claude 问 Claude
void handleQuick(String action) {
  if (action.startsWith('navi:')) {
    AmyActions.run({'action': 'navigate', 'place': action.substring(5)}).catchError((_) => '');
    return;
  }
  switch (action) {
    case 'todo':
      tabIndex.value = 2;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final ctx = navKey.currentContext;
        if (ctx != null) showTextInput(ctx);
      });
    case 'record':
      tabIndex.value = 1;
    case 'record_toggle': // 通知栏开关 / 桌面小组件：没在录就开录，在录就停
      tabIndex.value = 1;
      recordToggle.value = true;
    case 'claude':
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => navKey.currentState?.push(MaterialPageRoute(builder: (_) => const ClaudePage())),
      );
  }
}

final tabIndex = ValueNotifier(0);

/// 点通知：记账 → 记账页，生日 → 打开生日页（生日不再单独占一个底部入口）
void _openFromNotification(String p) {
  if (p.startsWith('birthday:')) {
    tabIndex.value = 0;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => navKey.currentState?.push(MaterialPageRoute(builder: (_) => const BirthdaysPage())),
    );
  } else {
    if (p.startsWith('ledger:')) tabIndex.value = 3;
    if (p.startsWith('rec:')) {
      tabIndex.value = 1;
      final id = p.substring(4);
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => navKey.currentState?.push(MaterialPageRoute(builder: (_) => RecordingDetailPage(id: id))),
      );
    }
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isAndroid) FlutterForegroundTask.initCommunicationPort();
  await Reminders.init(
    onTap: (r) {
      final p = r.payload ?? '';
      _openFromNotification(p);
    },
  );
  final launch = await Reminders.plugin.getNotificationAppLaunchDetails();
  final p = launch?.notificationResponse?.payload;
  if (launch?.didNotificationLaunchApp == true && p != null) {
    _openFromNotification(p);
  }
  await AppState.instance.load();
  await LedgerStore.instance.db;
  // 从邮箱 / 文件管理“用 艾米 打开”账单
  LedgerPage.incoming.setMethodCallHandler((call) async {
    if (call.method == 'quick') {
      navKey.currentState?.popUntil((r) => r.isFirst);
      handleQuick(call.arguments as String);
    } else if (call.method == 'files') {
      LedgerPage.pending.value = [...LedgerPage.pending.value, ...(call.arguments as List).cast<String>()];
      tabIndex.value = 3;
    }
  });
  try {
    final initial = await LedgerPage.incoming.invokeMethod<List>('initial');
    if (initial != null && initial.isNotEmpty) {
      LedgerPage.pending.value = initial.cast<String>();
      tabIndex.value = 3;
    }
    final quick = await LedgerPage.incoming.invokeMethod<String>('initialQuick');
    if (quick != null) handleQuick(quick);
  } on MissingPluginException {
    // macOS 没有这个通道
  }
  runApp(const AmyApp());
  Reminders.checkLedgerMonthly().catchError((_) {});
  AmyOverlay.restore().catchError((_) {});
  // 启动后：权限、后台同步、预约提醒
  Reminders.requestPermissions(openSettings: false);
  Reminders.registerBackgroundSync().catchError((_) {});
  Reminders.syncFromServer().catchError((_) => null);
}

class AmyApp extends StatefulWidget {
  const AmyApp({super.key});
  @override
  State<AmyApp> createState() => _AmyAppState();
}

class _AmyAppState extends State<AmyApp> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    // 回到前台时同步一次（别的设备可能改过）
    if (s == AppLifecycleState.resumed) AppState.instance.changed();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '艾米',
      navigatorKey: navKey,
      debugShowCheckedModeBanner: false,
      theme: Neon.theme(),
      darkTheme: Neon.theme(),
      themeMode: ThemeMode.light,
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      builder: (context, child) => NeonBackground(child: child!),
      home: Platform.isAndroid ? const WithForegroundTask(child: Shell()) : const Shell(),
    );
  }
}

class Shell extends StatefulWidget {
  const Shell({super.key});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  @override
  Widget build(BuildContext context) {
    final st = AppState.instance;
    final pages = [
      HomePage(onOpenTab: (i) => tabIndex.value = i),
      const RecordPage(),
      const QuestionsPage(),
      const LedgerPage(),
      const FilesPage(),
      const ClientsPage(),
    ];
    return ListenableBuilder(
      listenable: Listenable.merge([tabIndex, st]),
      builder: (context, _) {
        final q = st.pendingQuestions;
        Widget todoIcon(IconData i) => Badge(isLabelVisible: q > 0, label: Text('$q'), child: Icon(i));
        final dests = [
          (const Icon(Icons.auto_awesome_outlined), const Icon(Icons.auto_awesome), '艾米'),
          (const Icon(Icons.graphic_eq), const Icon(Icons.graphic_eq), '录音'),
          (todoIcon(Icons.help_outline), todoIcon(Icons.help), '待确认'),
          (const Icon(Icons.account_balance_wallet_outlined), const Icon(Icons.account_balance_wallet), '记账'),
          (const Icon(Icons.folder_outlined), const Icon(Icons.folder), '文件'),
          (const Icon(Icons.business_outlined), const Icon(Icons.business), '客户'),
        ];
        // IndexedStack：切换页面时录音不中断
        final body = IndexedStack(index: tabIndex.value, children: pages);
        final wide = MediaQuery.of(context).size.width >= 700;
        if (wide) {
          return Scaffold(
            backgroundColor: Colors.transparent,
            body: Row(
              children: [
                NavigationRail(
                  selectedIndex: tabIndex.value,
                  onDestinationSelected: (i) => tabIndex.value = i,
                  labelType: NavigationRailLabelType.all,
                  leading: const Padding(padding: EdgeInsets.symmetric(vertical: 16), child: GlowText('AMY', size: 20)),
                  destinations: [
                    for (final d in dests) NavigationRailDestination(icon: d.$1, selectedIcon: d.$2, label: Text(d.$3)),
                  ],
                ),
                Container(width: 1, color: Neon.line),
                Expanded(child: body),
              ],
            ),
          );
        }
        return Scaffold(
          backgroundColor: Colors.transparent,
          body: body,
          bottomNavigationBar: DecoratedBox(
            decoration: const BoxDecoration(
              border: Border(top: BorderSide(color: Neon.line)),
            ),
            child: NavigationBar(
              selectedIndex: tabIndex.value,
              onDestinationSelected: (i) => tabIndex.value = i,
              destinations: [for (final d in dests) NavigationDestination(icon: d.$1, selectedIcon: d.$2, label: d.$3)],
            ),
          ),
        );
      },
    );
  }
}
