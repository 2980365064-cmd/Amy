import 'dart:io';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../pages/books_page.dart' show openInBrowser;
import '../theme.dart';

/// 在艾米里直接看网页：Claude 文件预览、书架报告。
/// 书架有密码：第一次弹窗输入，之后记住自动填。
Future<void> openInApp(BuildContext context, String url, {String title = ''}) => Navigator.push(
  context,
  MaterialPageRoute(builder: (_) => WebViewPage(url: url, title: title)),
);

class WebViewPage extends StatefulWidget {
  const WebViewPage({super.key, required this.url, this.title = ''});
  final String url, title;
  @override
  State<WebViewPage> createState() => _WebViewPageState();
}

class _WebViewPageState extends State<WebViewPage> {
  static const _kUser = 'shelf_user', _kPass = 'shelf_pass', _kWide = 'web_wide';
  /// 宽版：按电脑宽度排版再缩小到一屏（和手机浏览器打开一样，表格、图表不挤）；窄版：网页自己的手机排版
  static const _desktopWidth = 1100;
  late final WebViewController ctl;
  bool wide = true;
  int progress = 0;
  String? pageTitle;
  bool authTried = false; // 记住的密码已经试过一次还要求输入 → 说明密码不对，改成弹窗

  @override
  void initState() {
    super.initState();
    ctl = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.white)
      ..enableZoom(true)
      ..setNavigationDelegate(
        NavigationDelegate(
          onProgress: (p) => mounted ? setState(() => progress = p) : null,
          onPageFinished: (_) async {
            await _applyWidth();
            final t = await ctl.getTitle();
            if (mounted && t != null && t.isNotEmpty) setState(() => pageTitle = t);
          },
          onHttpAuthRequest: _auth,
        ),
      )
      ..loadRequest(Uri.parse(widget.url));
    SharedPreferences.getInstance().then((p) {
      final w = p.getBool(_kWide) ?? true;
      if (w != wide && mounted) {
        setState(() => wide = w);
        _applyWidth();
      }
    });
  }

  /// 宽版：页面按 1100 宽排版，再用 CSS zoom 正好缩到屏幕宽（不会左右拖），双指仍可放大；窄版：网页自己的手机排版
  Future<void> _applyWidth() async {
    if (!Platform.isAndroid && !Platform.isIOS) return; // Mac 窗口本来就宽
    await ctl.runJavaScript('''
      (function(){
        var m = document.querySelector('meta[name=viewport]');
        if (!m) { m = document.createElement('meta'); m.name = 'viewport'; document.head.appendChild(m); }
        m.setAttribute('content', 'width=device-width, initial-scale=1, maximum-scale=6');
        var z = $wide ? Math.min(1, window.innerWidth / $_desktopWidth) : 1;
        document.documentElement.style.zoom = z;
        if ($wide) document.documentElement.style.minWidth = '${_desktopWidth}px';
      })();
    ''').catchError((_) {});
  }

  Future<void> _toggleWide() async {
    setState(() => wide = !wide);
    (await SharedPreferences.getInstance()).setBool(_kWide, wide);
    await ctl.reload(); // 重新加载，缩放比例跟着重算
  }

  Future<void> _auth(HttpAuthRequest req) async {
    final prefs = await SharedPreferences.getInstance();
    final user = prefs.getString(_kUser), pass = prefs.getString(_kPass);
    if (user != null && pass != null && !authTried) {
      authTried = true;
      req.onProceed(WebViewCredential(user: user, password: pass));
      return;
    }
    if (!mounted) return req.onCancel();
    final u = TextEditingController(text: user ?? ''), p = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('书架密码'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          if (authTried) const Text('密码不对，请重新输入', style: TextStyle(color: Colors.redAccent)),
          TextField(controller: u, decoration: const InputDecoration(labelText: '账号')),
          TextField(controller: p, obscureText: true, autofocus: true, decoration: const InputDecoration(labelText: '密码')),
          const SizedBox(height: 8),
          const Text('只需输入一次，艾米会记住', style: TextStyle(color: Neon.textDim, fontSize: 12)),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('确定')),
        ],
      ),
    );
    if (ok != true) return req.onCancel();
    await prefs.setString(_kUser, u.text.trim());
    await prefs.setString(_kPass, p.text);
    authTried = true;
    req.onProceed(WebViewCredential(user: u.text.trim(), password: p.text));
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) async {
      if (didPop) return;
      if (await ctl.canGoBack()) {
        ctl.goBack(); // 网页里点进去的，先在网页里返回
      } else if (context.mounted) {
        Navigator.pop(context);
      }
    },
    child: Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Text(pageTitle ?? widget.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 17)),
        actions: [
          if (Platform.isAndroid || Platform.isIOS)
            IconButton(
              tooltip: wide ? '切到窄版（手机排版）' : '切到宽版（电脑排版）',
              onPressed: _toggleWide,
              icon: Icon(wide ? Icons.stay_current_portrait : Icons.desktop_windows_outlined),
            ),
          IconButton(tooltip: '刷新', icon: const Icon(Icons.refresh), onPressed: () => ctl.reload()),
          IconButton(
            tooltip: '在浏览器打开',
            icon: const Icon(Icons.open_in_browser),
            onPressed: () async {
              final url = (await ctl.currentUrl()) ?? widget.url;
              if (mounted) openInBrowser(context, url);
            },
          ),
        ],
        bottom: progress < 100
            ? PreferredSize(
                preferredSize: const Size.fromHeight(2),
                child: LinearProgressIndicator(value: progress / 100, minHeight: 2),
              )
            : null,
      ),
      body: WebViewWidget(controller: ctl),
    ),
  );
}
