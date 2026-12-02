import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../api.dart';
import '../state.dart';
import '../theme.dart';

/// 权限模式：每个会话单独设置
const claudeModes = {'read': ('只读', '只能看文件、搜索'), 'edit': ('可改文件', '能读写项目里的文件'), 'full': ('可执行命令', '还能在 Mac 上执行终端命令')};

Color _modeColor(String m) => switch (m) {
  'read' => Neon.green,
  'full' => Neon.red,
  _ => Neon.cyan,
};

/// 会话列表：在手机上跟 Mac 上的 Claude Code 对话
class ClaudePage extends StatefulWidget {
  const ClaudePage({super.key});
  @override
  State<ClaudePage> createState() => _ClaudePageState();
}

class _ClaudePageState extends State<ClaudePage> {
  Api? get api => AppState.instance.api;
  List<Json> sessions = [];
  bool online = false;
  List<String> projects = [];
  String? error;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    _load();
    timer = Timer.periodic(const Duration(seconds: 15), (_) => _load());
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final a = api;
    if (a == null) return setState(() => error = '还没连接服务器，请先到设置里填写');
    try {
      final st = await a.claudeStatus();
      final ss = await a.claudeSessions();
      if (!mounted) return;
      setState(() {
        online = st['online'] == true;
        projects = (st['projects'] as List).cast<String>();
        sessions = ss;
        error = null;
      });
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  Future<void> _new() async {
    if (projects.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Mac 不在线，拿不到项目列表。请确认 Mac 开机且已联网')));
      return;
    }
    var project = projects.contains('amy') ? 'amy' : projects.first;
    var mode = 'edit';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: const Text('新对话'),
          content: SizedBox(
            width: 400,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('在哪个项目里', style: TextStyle(fontSize: 12, color: Neon.textDim)),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final p in projects)
                        ChoiceChip(label: Text(p), selected: project == p, onSelected: (_) => set(() => project = p)),
                    ],
                  ),
                  const SizedBox(height: 14),
                  const Text('Claude 能做什么', style: TextStyle(fontSize: 12, color: Neon.textDim)),
                  for (final e in claudeModes.entries)
                    RadioListTile<String>(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: e.key,
                      groupValue: mode,
                      onChanged: (v) => set(() => mode = v!),
                      title: Text(e.value.$1, style: TextStyle(color: _modeColor(e.key))),
                      subtitle: Text(e.value.$2),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('开始')),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final s = await api!.claudeCreateSession(project, mode);
      if (!mounted) return;
      await Navigator.push(context, MaterialPageRoute(builder: (_) => ClaudeChatPage(s)));
      _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _delete(Json s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除这个对话？'),
        content: Text(s['title'].toString().isEmpty ? '（未命名）' : s['title']),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('删除')),
        ],
      ),
    );
    if (ok != true) return;
    await api!.claudeDeleteSession(s['id']);
    _load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Claude'),
      actions: [
        Padding(
          padding: const EdgeInsets.only(right: 16),
          child: Row(
            children: [
              Icon(Icons.circle, size: 9, color: online ? Neon.green : Neon.textDim),
              const SizedBox(width: 6),
              Text(online ? 'Mac 在线' : 'Mac 离线', style: const TextStyle(fontSize: 13, color: Neon.textDim)),
            ],
          ),
        ),
      ],
    ),
    floatingActionButton: FloatingActionButton(onPressed: _new, child: const Icon(Icons.add)),
    body: RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 90),
        children: [
          if (error != null)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(error!, style: const TextStyle(color: Neon.red)),
            ),
          if (!online && error == null)
            const GlassCard(
              child: Text(
                'Mac 离线：Mac 需要开机、联网，并运行着艾米的 Claude 桥接服务。离线时发出的消息会排队，Mac 上线后自动执行。',
                style: TextStyle(fontSize: 13, color: Neon.textDim),
              ),
            ),
          if (sessions.isEmpty && error == null)
            const Padding(
              padding: EdgeInsets.all(40),
              child: Center(
                child: Text('点右下角 ＋ 开始一个对话', style: TextStyle(color: Neon.textDim)),
              ),
            ),
          for (final s in sessions)
            GlassCard(
              onTap: () async {
                await Navigator.push(context, MaterialPageRoute(builder: (_) => ClaudeChatPage(s)));
                _load();
              },
              child: InkWell(
                onLongPress: () => _delete(s),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            s['title'].toString().isEmpty ? '（新对话）' : s['title'],
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${s['project']} · ${claudeModes[s['mode']]?.$1 ?? s['mode']} · ${_ago(s['updated_at'])}',
                            style: TextStyle(fontSize: 12, color: _modeColor(s['mode'])),
                          ),
                        ],
                      ),
                    ),
                    const Icon(Icons.chevron_right, color: Neon.textDim),
                  ],
                ),
              ),
            ),
          if (sessions.isNotEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Center(
                child: Text('长按删除对话', style: TextStyle(fontSize: 11, color: Neon.textDim)),
              ),
            ),
        ],
      ),
    ),
  );
}

String _ago(String? iso) {
  final t = iso == null ? null : DateTime.tryParse(iso);
  if (t == null) return '';
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return '刚刚';
  if (d.inHours < 1) return '${d.inMinutes} 分钟前';
  if (d.inDays < 1) return '${d.inHours} 小时前';
  final l = t.toLocal();
  return '${l.month}月${l.day}日';
}

/// 单个对话
class ClaudeChatPage extends StatefulWidget {
  const ClaudeChatPage(this.session, {super.key});
  final Json session;
  @override
  State<ClaudeChatPage> createState() => _ClaudeChatPageState();
}

class _ClaudeChatPageState extends State<ClaudeChatPage> {
  Api get api => AppState.instance.api!;
  late Json s = widget.session;
  List<Json> msgs = [];
  final input = TextEditingController();
  final scroll = ScrollController();
  Timer? timer;
  bool sending = false;

  bool get busy => msgs.any((m) => m['status'] == 'pending' || m['status'] == 'running');

  @override
  void initState() {
    super.initState();
    _load(jump: true);
    timer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (busy) _load();
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  Future<void> _load({bool jump = false}) async {
    try {
      final m = await api.claudeMessages(s['id']);
      if (!mounted) return;
      final grew = m.length != msgs.length || (m.isNotEmpty && msgs.isNotEmpty && m.last['text'] != msgs.last['text']);
      setState(() => msgs = m);
      if (jump || grew) _toBottom();
    } catch (_) {}
  }

  void _toBottom() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (scroll.hasClients) scroll.jumpTo(scroll.position.maxScrollExtent);
  });

  Future<void> _send() async {
    final text = input.text.trim();
    if (text.isEmpty || busy || sending) return;
    setState(() => sending = true);
    try {
      await api.claudeSend(s['id'], text);
      input.clear();
      await _load(jump: true);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
    if (mounted) setState(() => sending = false);
  }

  Future<void> _changeMode() async {
    final m = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Claude 能做什么'),
        children: [
          for (final e in claudeModes.entries)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, e.key),
              child: Row(
                children: [
                  Icon(
                    s['mode'] == e.key ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                    size: 18,
                    color: _modeColor(e.key),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(e.value.$1, style: TextStyle(color: _modeColor(e.key))),
                        Text(e.value.$2, style: const TextStyle(fontSize: 12, color: Neon.textDim)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
    if (m == null || m == s['mode']) return;
    final r = await api.claudePatchSession(s['id'], {'mode': m});
    if (mounted) setState(() => s = r);
  }

  @override
  Widget build(BuildContext context) {
    final mode = s['mode'] as String;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(s['title'].toString().isEmpty ? '新对话' : s['title'], maxLines: 1, overflow: TextOverflow.ellipsis),
            Text(s['project'], style: const TextStyle(fontSize: 12, color: Neon.textDim)),
          ],
        ),
        actions: [
          TextButton.icon(
            onPressed: _changeMode,
            icon: Icon(Icons.shield_outlined, size: 16, color: _modeColor(mode)),
            label: Text(claudeModes[mode]?.$1 ?? mode, style: TextStyle(color: _modeColor(mode))),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: ListView.builder(
              controller: scroll,
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              itemCount: msgs.length,
              itemBuilder: (_, i) => _bubble(msgs[i]),
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 8, 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: input,
                      minLines: 1,
                      maxLines: 6,
                      textInputAction: TextInputAction.newline,
                      decoration: InputDecoration(hintText: busy ? 'Claude 正在处理…' : '给 Claude 发消息', isDense: true),
                    ),
                  ),
                  const SizedBox(width: 6),
                  IconButton.filled(
                    onPressed: busy || sending ? null : _send,
                    icon: sending
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.arrow_upward),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _bubble(Json m) {
    final mine = m['role'] == 'user';
    final status = m['status'] as String;
    final text = (m['text'] ?? '') as String;
    final progress = (m['progress'] ?? '') as String;
    final active = status == 'pending' || status == 'running';
    if (mine) {
      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * .8),
          margin: const EdgeInsets.symmetric(vertical: 6),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(color: Neon.cyan.withValues(alpha: .16), borderRadius: BorderRadius.circular(14)),
          child: SelectableText(text),
        ),
      );
    }
    final steps = progress.split('\n').where((l) => l.trim().isNotEmpty).toList();
    return GlassCard(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (steps.isNotEmpty)
            Theme(
              data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                dense: true,
                title: Text(
                  '执行了 ${steps.length} 步${active ? ' · ${steps.last}' : ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: Neon.textDim),
                ),
                children: [
                  for (final l in steps)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        l,
                        style: const TextStyle(fontSize: 11, color: Neon.textDim, fontFamily: 'monospace'),
                      ),
                    ),
                ],
              ),
            ),
          if (text.isNotEmpty)
            MarkdownBody(data: text, selectable: true)
          else if (active)
            Text(status == 'pending' ? '排队中，等 Mac 接收…' : 'Claude 正在思考…', style: const TextStyle(color: Neon.textDim)),
          if (active || status == 'failed' || status == 'cancelled')
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                children: [
                  if (active) ...[
                    const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 1.5)),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text('处理中', style: TextStyle(fontSize: 12, color: Neon.textDim)),
                    ),
                    TextButton(
                      onPressed: () => api.claudeCancel(m['id']).then((_) => _load()),
                      child: const Text('停止'),
                    ),
                  ] else
                    Text(
                      status == 'failed' ? '出错了' : '已停止',
                      style: TextStyle(fontSize: 12, color: status == 'failed' ? Neon.red : Neon.textDim),
                    ),
                ],
              ),
            ),
          if (!active && text.isNotEmpty)
            Align(
              alignment: Alignment.centerRight,
              child: IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: '复制',
                icon: const Icon(Icons.copy, size: 16, color: Neon.textDim),
                onPressed: () => Clipboard.setData(ClipboardData(text: text)),
              ),
            ),
        ],
      ),
    );
  }
}
