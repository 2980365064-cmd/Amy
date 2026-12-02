import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../overlay.dart';
import '../api.dart';
import '../reminders.dart';
import '../state.dart';
import '../theme.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final url = TextEditingController();
  final token = TextEditingController();
  List<String>? missing;
  bool? batteryOk;
  int? scheduled;

  @override
  void initState() {
    super.initState();
    Settings.load().then((s) {
      url.text = s.$1;
      token.text = s.$2;
    });
    _checkPerms();
  }

  Future<void> _checkPerms() async {
    final m = <String>[];
    if (Platform.isAndroid) {
      final a = Reminders.plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()!;
      if (await a.areNotificationsEnabled() != true) m.add('通知权限');
      if (await a.canScheduleExactNotifications() != true) m.add('闹钟和提醒（精确时间）');
      batteryOk = await FlutterForegroundTask.isIgnoringBatteryOptimizations;
    }
    final pending = await Reminders.plugin.pendingNotificationRequests();
    if (mounted) {
      setState(() {
        missing = m;
        scheduled = pending.length;
      });
    }
  }

  Future<void> _save() async {
    await Settings.save(url.text, token.text);
    final api = await Api.fromSettings(refresh: true);
    if (api == null) {
      if (mounted) showMsg(context, '请填写地址和令牌');
      return;
    }
    if (!mounted) return;
    final ok = await guard(context, api.health);
    if (ok == true) {
      await AppState.instance.load();
      await AppState.instance.changed();
      if (mounted) showMsg(context, '连接成功');
      _checkPerms();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: neonAppBar('设置'),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const SectionLabel('服务器'),
          TextField(
            controller: url,
            decoration: const InputDecoration(labelText: '地址，如 https://your-server.example.com/amy'),
          ),
          TextField(
            controller: token,
            decoration: const InputDecoration(labelText: '令牌'),
            obscureText: true,
          ),
          const SizedBox(height: 12),
          FilledButton(onPressed: _save, child: const Text('保存并测试连接')),
          const SizedBox(height: 8),
          if (AppState.instance.api != null) ...[
            const SectionLabel('花费'),
            const _UsageCard(),
          ],
          if (Platform.isAndroid) ...[
            const SectionLabel('悬浮窗'),
            FutureBuilder<bool>(
              future: AmyOverlay.enabled,
              builder: (context, snap) => StatefulBuilder(
                builder: (context, set) {
                  var on = snap.data ?? false;
                  return SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('屏幕边上的快捷入口'),
                    subtitle: const Text('在任何界面都能一键记待办、录会议、问 Claude；需要允许“显示在其他应用上层”'),
                    value: on,
                    onChanged: (v) async {
                      final r = await AmyOverlay.setEnabled(v);
                      if (context.mounted) setState(() {});
                      on = r;
                    },
                  );
                },
              ),
            ),
          ],
          const SectionLabel('提醒'),
          const SizedBox(height: 8),
          if (missing != null && missing!.isNotEmpty)
            Card(
              color: Theme.of(context).colorScheme.errorContainer,
              child: ListTile(
                leading: const Icon(Icons.warning_amber),
                title: Text('缺少权限：${missing!.join('、')}'),
                subtitle: const Text('没有这些权限，待办提醒可能不弹或不准时'),
                trailing: TextButton(
                  onPressed: () async {
                    await Reminders.requestPermissions();
                    _checkPerms();
                  },
                  child: const Text('去开启'),
                ),
              ),
            ),
          if (Platform.isAndroid && batteryOk == false)
            Card(
              child: ListTile(
                leading: const Icon(Icons.battery_alert),
                title: const Text('请把艾米设为“电池无限制”'),
                subtitle: const Text(
                  '小米/华为/OPPO/vivo 默认会限制后台，导致提醒延迟或不弹。'
                  '另外建议在系统设置里给艾米打开“自启动”和“锁屏显示通知”。',
                ),
                trailing: TextButton(
                  onPressed: () async {
                    await FlutterForegroundTask.requestIgnoreBatteryOptimization();
                    _checkPerms();
                  },
                  child: const Text('去设置'),
                ),
              ),
            ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.alarm),
            title: Text('本机已预约 ${scheduled ?? '-'} 条提醒'),
            trailing: TextButton(
              onPressed: () async {
                final n = await guard(context, Reminders.syncFromServer);
                if (n != null && context.mounted) showMsg(context, '已同步，预约了 $n 条提醒');
                _checkPerms();
              },
              child: const Text('立即同步'),
            ),
          ),
          OutlinedButton.icon(
            icon: const Icon(Icons.notifications_active_outlined),
            label: const Text('10 秒后发一条测试通知'),
            onPressed: () async {
              await Reminders.testNotification();
              if (context.mounted) showMsg(context, '10 秒后会弹出通知，可以先锁屏试试');
            },
          ),
        ],
      ),
    );
  }
}

/// 从主页右上角进入的设置页（带霓虹背景）
class SettingsScaffold extends StatelessWidget {
  const SettingsScaffold({super.key});
  @override
  Widget build(BuildContext context) => const SettingsPage();
}


/// 艾米调用百炼的估算花费：本月 / 今天 / 上月，点开看按用途分
class _UsageCard extends StatefulWidget {
  const _UsageCard();
  @override
  State<_UsageCard> createState() => _UsageCardState();
}

class _UsageCardState extends State<_UsageCard> {
  Json? u;
  bool open = false;

  @override
  void initState() {
    super.initState();
    AppState.instance.api?.usage().then((r) {
      if (mounted) setState(() => u = r);
    }).catchError((_) {});
  }

  String _y(num v) => '¥${v.toStringAsFixed(2)}';

  @override
  Widget build(BuildContext context) {
    final u = this.u;
    final items = ((u?['items'] ?? []) as List).cast<Json>();
    return GlassCard(
      padding: EdgeInsets.zero,
      margin: const EdgeInsets.only(bottom: 8),
      child: Column(children: [
        ListTile(
          leading: const Icon(Icons.payments_outlined),
          title: Text(u == null ? '加载中…' : '本月 ${_y(u['month'])}'),
          subtitle: u == null ? null : Text('今天 ${_y(u['today'])} · 上月 ${_y(u['last_month'])}'),
          trailing: items.isEmpty ? null : Icon(open ? Icons.expand_less : Icons.expand_more),
          onTap: items.isEmpty ? null : () => setState(() => open = !open),
        ),
        if (open) ...[
          for (final i in items)
            ListTile(
              dense: true,
              title: Text(i['name']),
              subtitle: Text(i['minutes'] > 0 ? '${i['calls']} 次 · ${i['minutes']} 分钟' : '${i['calls']} 次'),
              trailing: Text(_y(i['cost'])),
            ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Text('按阿里云百炼公开单价估算，实际以阿里云账单为准', style: TextStyle(fontSize: 11, color: Neon.textDim)),
          ),
        ],
      ]),
    );
  }
}
