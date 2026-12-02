import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api.dart';
import 'reminders.dart';

/// 全局状态：API 客户端、待确认数量、没传上去的录音。
class AppState extends ChangeNotifier {
  AppState._();
  static final instance = AppState._();

  Api? api;
  int pendingQuestions = 0;
  List<Json> pendingUploads = [];
  int dataVersion = 0; // 数据变了就 +1，各页面据此刷新

  Future<void> load() async {
    api = await Api.fromSettings(refresh: true);
    final p = await SharedPreferences.getInstance();
    pendingUploads = (jsonDecode(p.getString('pending_uploads') ?? '[]') as List).cast<Json>();
    notifyListeners();
    await refreshBadges();
  }

  Future<void> refreshBadges() async {
    if (api == null) return;
    try {
      pendingQuestions = (await api!.questions()).length;
      notifyListeners();
    } catch (_) {}
  }

  /// 待办/生日有变动：刷新页面 + 重新预约通知。
  Future<void> changed() async {
    dataVersion++;
    notifyListeners();
    await refreshBadges();
    try {
      await Reminders.syncFromServer();
    } catch (_) {}
  }

  Future<void> savePendingUploads() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('pending_uploads', jsonEncode(pendingUploads));
    notifyListeners();
  }
}

void showMsg(BuildContext context, Object msg) {
  final text = msg is ApiException ? msg.message : msg.toString().replaceFirst('Exception: ', '');
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
}

/// 执行一个请求，出错时弹提示。
Future<T?> guard<T>(BuildContext context, Future<T> Function() f) async {
  try {
    return await f();
  } catch (e) {
    if (context.mounted) showMsg(context, e);
    return null;
  }
}

class NotConfigured extends StatelessWidget {
  const NotConfigured({super.key});
  @override
  Widget build(BuildContext context) => const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('还没连接服务器。\n请先到「设置」里填写服务器地址和令牌。', textAlign: TextAlign.center),
        ),
      );
}
