import 'dart:io';
import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;
import 'package:workmanager/workmanager.dart';

import 'api.dart';
import 'ledger/service.dart';
import 'ledger/store.dart';

/// 生日提醒：用系统通知。
///
/// 做法：从服务器拉取生日后，在本机用精确闹钟预约通知，断网也会按时弹出；
/// 安卓上再用 WorkManager 每 15 分钟后台同步一次，别的设备新加的生日也能及时预约上。
class Reminders {
  static final plugin = FlutterLocalNotificationsPlugin();
  static bool _inited = false;

  static const _todoChannel = AndroidNotificationChannel(
    'amy_todo', '待办提醒',
    description: '待办到点提醒',
    importance: Importance.max, // max 才会弹出横幅（heads-up）
  );
  static const _birthdayChannel = AndroidNotificationChannel(
    'amy_birthday', '生日提醒',
    description: '家人生日提前提醒',
    importance: Importance.high,
  );
  static const _monthlyChannel = AndroidNotificationChannel(
    'amy_ledger_monthly', '月度账单总结',
    description: '每月 1 号推送上个月的账单总结',
    importance: Importance.high,
  );
  static const _reportChannel = AndroidNotificationChannel(
    'amy_report', '录音报告',
    description: '录音的报告生成好了',
    importance: Importance.high,
  );
  static const _syncTask = 'amy-sync';

  static Future<void> init({void Function(NotificationResponse)? onTap}) async {
    if (_inited) return;
    tzdata.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation('Asia/Shanghai'));
    await plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        macOS: DarwinInitializationSettings(
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
        ),
      ),
      onDidReceiveNotificationResponse: (r) {
        if (r.actionId != null) {
          handleAction(r);
        } else {
          onTap?.call(r);
        }
      },
      onDidReceiveBackgroundNotificationResponse: notificationBackgroundHandler,
    );
    final android = plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    await android?.createNotificationChannel(_todoChannel);
    await android?.createNotificationChannel(_birthdayChannel);
    await android?.createNotificationChannel(_monthlyChannel);
    await android?.createNotificationChannel(_reportChannel);
    _inited = true;
  }

  /// 请求通知和精确闹钟权限。返回缺失的权限说明（空列表表示都有了）。
  /// [openSettings] 为 false 时不跳转系统设置页（App 启动时用，避免每次都弹）。
  static Future<List<String>> requestPermissions({bool openSettings = true}) async {
    final missing = <String>[];
    if (Platform.isAndroid) {
      final android = plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()!;
      if (await android.requestNotificationsPermission() == false) missing.add('通知权限');
      if (await android.canScheduleExactNotifications() != true) {
        if (!openSettings) return [...missing, '闹钟和提醒（精确时间）'];
        await android.requestExactAlarmsPermission();
        if (await android.canScheduleExactNotifications() != true) missing.add('闹钟和提醒（精确时间）');
      }
    } else if (Platform.isMacOS) {
      final mac = plugin.resolvePlatformSpecificImplementation<MacOSFlutterLocalNotificationsPlugin>()!;
      final ok = await mac.requestPermissions(alert: true, sound: true, badge: true);
      if (ok != true) missing.add('通知权限');
    }
    return missing;
  }

  static Future<void> registerBackgroundSync() async {
    if (!Platform.isAndroid) return;
    await Workmanager().initialize(backgroundSyncDispatcher);
    await Workmanager().registerPeriodicTask(
      _syncTask, _syncTask,
      frequency: const Duration(minutes: 15),
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
    );
  }

  // ---------------------------------------------------------------- 预约

  static NotificationDetails _details(AndroidNotificationChannel ch, {bool actions = false}) =>
      NotificationDetails(
        android: AndroidNotificationDetails(
          ch.id, ch.name,
          channelDescription: ch.description,
          importance: ch.importance,
          priority: Priority.max,
          category: AndroidNotificationCategory.reminder,
          visibility: NotificationVisibility.public,
          actions: actions
              ? const [
                  AndroidNotificationAction('done', '完成'),
                  AndroidNotificationAction('snooze', '10 分钟后'),
                ]
              : null,
        ),
        macOS: const DarwinNotificationDetails(presentAlert: true, presentSound: true, presentBanner: true),
      );

  /// 稳定的通知 id（同一个待办每次同步都是同一个 id）。
  static int notifId(String key) {
    var h = 0x811c9dc5;
    for (final c in key.codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0x7fffffff;
    }
    return h;
  }

  /// 用最新数据重新预约所有提醒。
  static Future<int> reschedule(List<Json> birthdays) async {
    await plugin.cancelAllPendingNotifications();
    final now = tz.TZDateTime.now(tz.local);
    var count = 0;
    final mode = await _scheduleMode();

    for (final b in birthdays) {
      if (b['deleted'] == 1 || b['next_date'] == null) continue;
      final next = DateTime.parse(b['next_date']);
      final days = (b['remind_days'] as List?)?.cast<int>() ?? const [7, 1, 0];
      for (final d in days) {
        final day = next.subtract(Duration(days: d));
        final at = tz.TZDateTime(tz.local, day.year, day.month, day.day, 9);
        if (!at.isAfter(now)) continue;
        final who = b['name'];
        final when = d == 0 ? '今天' : d == 1 ? '明天' : '$d 天后';
        final lunar = b['lunar_text'] != null ? '（${b['lunar_text']}）' : '';
        final age = b['age'] != null ? '，${b['age']} 岁' : '';
        await plugin.zonedSchedule(
          id: notifId('bday:${b['id']}:$d'),
          scheduledDate: at,
          notificationDetails: _details(_birthdayChannel),
          androidScheduleMode: mode,
          title: '🎂 $when是$who的生日$lunar',
          body: [
            '${next.month}月${next.day}日$age',
            if ((b['note'] ?? '').isNotEmpty) '备注：${b['note']}',
            if (d >= 3) '该准备礼物了',
          ].join('\n'),
          payload: 'birthday:${b['id']}',
        );
        count++;
      }
    }
    return count;
  }

  static Future<AndroidScheduleMode> _scheduleMode() async {
    if (!Platform.isAndroid) return AndroidScheduleMode.exactAllowWhileIdle;
    final android = plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    final exact = await android?.canScheduleExactNotifications() ?? false;
    // 没给精确闹钟权限时退化为非精确（可能晚几分钟），总比不提醒好
    return exact ? AndroidScheduleMode.exactAllowWhileIdle : AndroidScheduleMode.inexactAllowWhileIdle;
  }

  /// 从服务器拉最新数据并重新预约。前台、后台都调用它。
  static Future<int?> syncFromServer() async {
    final api = await Api.fromSettings();
    if (api == null) return null;
    await checkReports(api).catchError((e) => debugPrint('报告检查失败: $e'));
    return reschedule(await api.birthdays());
  }

  /// 刚上传的录音：先记下来，App 关掉后后台同步也能在它出报告时通知
  static Future<void> watchReport(String id) async {
    final prefs = await SharedPreferences.getInstance();
    final l = prefs.getStringList('amy_reports_watching') ?? [];
    if (!l.contains(id)) await prefs.setStringList('amy_reports_watching', [...l, id]);
  }

  /// 录音报告生成好了就推一条通知（点开直接进报告）。
  /// 记住上次看到「处理中」的录音，下次同步发现它变成 done 就通知。
  static Future<void> checkReports(Api api) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload(); // 后台 isolate 和前台共用，读最新的
    final watching = (prefs.getStringList('amy_reports_watching') ?? []).toSet();
    final recs = await api.recordings();
    final next = <String>{};
    for (final r in recs) {
      final id = r['id'] as String;
      final status = r['status'];
      if (status != 'done' && status != 'failed') {
        next.add(id);
      } else if (watching.contains(id)) {
        final ok = status == 'done';
        await plugin.show(
          id: notifId('rec:$id'),
          title: ok ? '报告好了：${r['title']}' : '录音处理失败：${r['title']}',
          body: ok
              ? (r['client_name'] != null ? '已归到「${r['client_name']}」，点开查看报告' : '点开查看报告')
              : '点开重试',
          notificationDetails: NotificationDetails(
            android: AndroidNotificationDetails(
              _reportChannel.id, _reportChannel.name,
              channelDescription: _reportChannel.description,
              importance: Importance.high,
              priority: Priority.high,
            ),
            macOS: const DarwinNotificationDetails(presentAlert: true, presentBanner: true, presentSound: true),
          ),
          payload: 'rec:$id',
        );
      }
    }
    await prefs.setStringList('amy_reports_watching', next.toList());
  }

  /// 立即弹一条通知（月度账单总结用）
  static Future<void> showNow(String title, String body, {String payload = 'ledger:'}) async {
    await init();
    await plugin.show(
      id: 1001,
      title: title,
      body: body,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          _monthlyChannel.id, _monthlyChannel.name,
          channelDescription: _monthlyChannel.description,
          importance: Importance.high,
          priority: Priority.high,
          styleInformation: BigTextStyleInformation(body),
        ),
        macOS: const DarwinNotificationDetails(presentAlert: true, presentBanner: true, presentSound: true),
      ),
      payload: payload,
    );
  }

  /// 每月 1–3 号推送上月账单总结（每月只推一次）
  static Future<void> checkLedgerMonthly() async {
    final month = await monthlyDue();
    if (month == null) return;
    final (title, body) = await monthlySummary(month);
    await showNow(title, body);
    LedgerStore.instance.lastNotifiedMonth = month.toString();
  }

  static Future<void> testNotification() async {
    await plugin.zonedSchedule(
      id: 1,
      scheduledDate: tz.TZDateTime.now(tz.local).add(const Duration(seconds: 10)),
      notificationDetails: _details(_todoChannel),
      androidScheduleMode: await _scheduleMode(),
      title: '艾米提醒：这是一条测试通知',
      body: '能看到这条，说明提醒可以正常弹出',
    );
  }

  // ---------------------------------------------------------------- 通知按钮

  static Future<void> handleAction(NotificationResponse r) async {
    // 待办功能已删除；旧版本预约的待办通知上的按钮点了不做任何事
  }
}

String fmtTime(DateTime t) {
  t = t.toLocal();
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(t.year, t.month, t.day);
  final diff = day.difference(today).inDays;
  final hm = '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  final dayStr = switch (diff) {
    0 => '今天',
    1 => '明天',
    2 => '后天',
    -1 => '昨天',
    _ => t.year == now.year ? '${t.month}月${t.day}日' : '${t.year}年${t.month}月${t.day}日',
  };
  return '$dayStr $hm';
}

/// 通知按钮在后台被点击（App 没开）时，在后台 isolate 里执行。
@pragma('vm:entry-point')
void notificationBackgroundHandler(NotificationResponse r) async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  try {
    tzdata.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation('Asia/Shanghai'));
    await Reminders.handleAction(r);
  } catch (e) {
    debugPrint('通知按钮处理失败: $e');
  }
}

/// WorkManager 后台定时同步。
@pragma('vm:entry-point')
void backgroundSyncDispatcher() {
  Workmanager().executeTask((task, input) async {
    try {
      tzdata.initializeTimeZones();
      tz.setLocalLocation(tz.getLocation('Asia/Shanghai'));
      await Reminders.init();
      try {
        await Reminders.checkLedgerMonthly();
      } catch (e) {
        debugPrint('月度总结检查失败: $e');
      }
      await Reminders.syncFromServer();
      return true;
    } catch (e) {
      debugPrint('后台同步失败: $e');
      return false;
    }
  });
}
