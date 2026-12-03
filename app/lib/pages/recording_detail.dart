import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';

import '../api.dart';
import '../state.dart';
import '../theme.dart';
import '../widgets/report_view.dart';
import 'record_page.dart' show SpeakerPicker, statusText;

class RecordingDetailPage extends StatefulWidget {
  const RecordingDetailPage({super.key, required this.id});
  final String id;
  @override
  State<RecordingDetailPage> createState() => _RecordingDetailPageState();
}

class _RecordingDetailPageState extends State<RecordingDetailPage> {
  Json? rec;
  List<Json> templates = [];
  Timer? _poll;

  // ---- 回听：报告里的 [00:12:34] 点一下从这里播放
  AudioPlayer? player;
  String? playerErr;
  bool get hasAudio => rec != null && rec!['audio_deleted'] != 1 && (rec!['tracks'] as Map?)?.isNotEmpty == true;

  Api get api => AppState.instance.api!;

  @override
  void initState() {
    super.initState();
    _load();
    api.templates().then((t) => mounted ? setState(() => templates = t) : null).catchError((_) => null);
  }

  @override
  void dispose() {
    _poll?.cancel();
    player?.dispose();
    super.dispose();
  }

  bool get busy => rec != null && !['done', 'failed'].contains(rec!['status']);

  Future<void> _load() async {
    final r = await guard(context, () => api.recording(widget.id));
    if (r == null || !mounted) return;
    final wasBusy = busy;
    setState(() => rec = r);
    _poll?.cancel();
    if (busy) _poll = Timer(const Duration(seconds: 4), _load);
    // 刚处理完：刷新各处数据
    if (wasBusy && !busy) AppState.instance.changed();
  }

  static final _tsRe = RegExp(r'`?[\[<](?:(\d{1,2}):)?(\d{1,2}):(\d{2})[\]>]`?');

  /// 把报告里的 [00:12:34] 变成可点的链接
  String _linkify(String md) => md.replaceAllMapped(_tsRe, (m) {
    final sec = int.parse(m[1] ?? '0') * 3600 + int.parse(m[2]!) * 60 + int.parse(m[3]!);
    return ' [${_fmtSec(sec)}](ts:$sec)';
  });

  String _fmtSec(int sec) {
    final h = sec ~/ 3600, m = sec % 3600 ~/ 60, s = sec % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(s)}' : '${two(m)}:${two(s)}';
  }

  Future<void> _jump(int sec) async {
    if (!hasAudio) return _showContext(sec);
    try {
      if (player == null) {
        final tracks = (rec!['tracks'] as Map).keys.toList();
        final (url, headers) = api.audioSource(widget.id, tracks.contains('mic') ? 'mic' : tracks.first);
        final p = AudioPlayer();
        p.positionStream.listen((_) => mounted ? setState(() {}) : null);
        p.playerStateStream.listen((_) => mounted ? setState(() {}) : null);
        await p.setAudioSource(AudioSource.uri(Uri.parse(url), headers: headers));
        player = p;
      }
      await player!.seek(Duration(seconds: (sec - 2).clamp(0, 1 << 30))); // 往前留 2 秒
      player!.play();
      setState(() => playerErr = null);
    } catch (e) {
      setState(() => playerErr = '$e');
      _showContext(sec);
    }
  }

  List<Json> get _segs => ((rec?['transcript'] as List?) ?? []).cast<Json>();

  /// 当前播放到的那句原文
  Json? _segAt(double sec) {
    Json? cur;
    for (final s in _segs) {
      if ((s['start'] as num) <= sec) {
        cur = s;
      } else {
        break;
      }
    }
    return cur;
  }

  /// 没有音频（已过期删除）时：弹出这个时间点前后的原文
  void _showContext(int sec) {
    final near = _segs.where((s) => (s['end'] as num) >= sec - 20 && (s['start'] as num) <= sec + 40).toList();
    showModalBottomSheet(
      context: context,
      builder: (_) => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(hasAudio ? '播放失败，先看原文：${playerErr ?? ''}' : '原始音频已过期删除，这是 ${_fmtSec(sec)} 前后的原文',
              style: const TextStyle(color: Neon.textDim, fontSize: 12)),
          const SizedBox(height: 8),
          for (final s in near) _segTile(s, highlight: (s['start'] as num) <= sec && (s['end'] as num) >= sec),
        ],
      ),
    );
  }

  Widget _segTile(Json s, {bool highlight = false}) {
    final sec = (s['start'] as num).toInt();
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: highlight ? const EdgeInsets.all(6) : EdgeInsets.zero,
      decoration: highlight
          ? BoxDecoration(color: Neon.cyan.withValues(alpha: .12), borderRadius: BorderRadius.circular(6))
          : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${s['speaker']}  ${_fmtSec(sec)}',
            style: TextStyle(fontSize: 12, color: s['speaker'] == '我' ? Neon.cyan : Neon.violet, fontWeight: FontWeight.w600)),
        SelectableText(s['text']),
      ]),
    );
  }

  Widget _playerBar() {
    final p = player!;
    final pos = p.position;
    final dur = p.duration ?? Duration.zero;
    final seg = _segAt(pos.inMilliseconds / 1000);
    return Material(
      color: Neon.surface,
      child: SafeArea(
        top: false,
        child: Container(
          decoration: const BoxDecoration(border: Border(top: BorderSide(color: Neon.line))),
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            if (seg != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Text('${seg['speaker']}：${seg['text']}',
                    maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, height: 1.5)),
              ),
            Row(children: [
              IconButton(
                icon: const Icon(Icons.replay_10),
                onPressed: () => p.seek(pos - const Duration(seconds: 10)),
              ),
              IconButton(
                icon: Icon(p.playing ? Icons.pause_circle : Icons.play_circle, color: Neon.cyan, size: 32),
                onPressed: () => p.playing ? p.pause() : p.play(),
              ),
              Expanded(
                child: Slider(
                  value: pos.inMilliseconds.clamp(0, dur.inMilliseconds).toDouble(),
                  max: dur.inMilliseconds.toDouble().clamp(1, double.infinity),
                  onChanged: (v) => p.seek(Duration(milliseconds: v.round())),
                ),
              ),
              Text('${_fmtSec(pos.inSeconds)}/${_fmtSec(dur.inSeconds)}', style: const TextStyle(fontSize: 11)),
              IconButton(
                icon: const Icon(Icons.close, size: 20),
                onPressed: () {
                  p.dispose();
                  setState(() => player = null);
                },
              ),
            ]),
          ]),
        ),
      ),
    );
  }

  Future<void> _regenerate({String? template, bool retranscribe = false, int? speakerCount}) async {
    await guard(
      context,
      () => api.regenerate(widget.id, template: template, retranscribe: retranscribe, speakerCount: speakerCount),
    );
    _load();
  }

  /// 重新转写：可以指定参会人数（说话人分错时用）
  Future<void> _retranscribe() async {
    int? n = rec!['speaker_count'];
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('重新转写'),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('说话人分错了？告诉艾米一共几个人参会，会分得更准。转写完会重新生成报告。'),
            const SizedBox(height: 12),
            SpeakerPicker(value: n, onChanged: (v) => set(() => n = v)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('重新转写')),
          ],
        ),
      ),
    );
    if (ok == true) _regenerate(retranscribe: true, speakerCount: n ?? 0);
  }

  Future<void> _rename() async {
    final ctl = TextEditingController(text: rec!['title']);
    final t = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('修改标题'),
        content: TextField(controller: ctl, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: const Text('保存')),
        ],
      ),
    );
    if (t == null || t.isEmpty || !mounted) return;
    await guard(context, () => api.patchRecording(widget.id, {'title': t}));
    _load();
  }

  /// 把录音归到某个客户档案下（或移出）
  Future<void> _assignClient() async {
    final list = await guard(context, () => api.clients());
    if (list == null || !mounted) return;
    final cur = rec!['client_id'];
    final picked = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: const Text('归到哪个客户'),
        children: [
          for (final cl in list)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, cl['id'] as String),
              child: Row(children: [
                Icon(cl['id'] == cur ? Icons.check_circle : Icons.business_outlined, size: 20),
                const SizedBox(width: 12),
                Expanded(child: Text(cl['name'])),
              ]),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(c, '+new'),
            child: const Row(children: [Icon(Icons.add, size: 20), SizedBox(width: 12), Text('新建客户…')]),
          ),
          if (cur != null)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, ''),
              child: const Row(children: [Icon(Icons.link_off, size: 20), SizedBox(width: 12), Text('移出客户档案')]),
            ),
        ],
      ),
    );
    if (picked == null || picked == cur || !mounted) return;
    var cid = picked;
    if (picked == '+new') {
      final ctl = TextEditingController();
      final name = await showDialog<String>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('新建客户'),
          content: TextField(controller: ctl, autofocus: true, decoration: const InputDecoration(hintText: '客户名称')),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: const Text('创建')),
          ],
        ),
      );
      if (name == null || name.isEmpty || !mounted) return;
      final created = await guard(context, () => api.createClient(name));
      if (created == null || !mounted) return;
      cid = created['id'];
    }
    final ok = await guard(context, () => api.patchRecording(widget.id, {'client_id': cid}));
    if (ok == null || !mounted) return;
    showMsg(context, cid.isEmpty ? '已移出客户档案' : '已归档，艾米会把这次沟通并进客户档案');
    _load();
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('删除这条录音？'),
        content: const Text('音频、转写稿和报告都会删除，从里面提取的待办会保留。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('删除')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await guard(context, () => api.deleteRecording(widget.id));
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final r = rec;
    final retro = r?['report'] != null && !busy && splitReport(r!['report']).$2.any(isRetro);
    return DefaultTabController(
      key: ValueKey(retro),
      length: retro ? 3 : 2,
      child: Scaffold(
        appBar: AppBar(
          title: Text(r?['title'] ?? ''),
          bottom: TabBar(tabs: [
            const Tab(text: '报告'),
            if (retro) const Tab(text: '复盘'),
            const Tab(text: '转写稿'),
          ]),
          actions: [
            if (r?['report'] != null)
              IconButton(
                tooltip: '复制报告',
                icon: const Icon(Icons.copy),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: r!['report']));
                  showMsg(context, '报告已复制，可以直接粘贴到企业微信');
                },
              ),
            if (r != null)
              PopupMenuButton<String>(
                enabled: !busy,
                onSelected: (v) {
                  if (v == 'rename') _rename();
                  if (v == 'client') _assignClient();
                  if (v == 'retranscribe') _retranscribe();
                  if (v == 'delete') _delete();
                  if (v.startsWith('tpl:')) _regenerate(template: v.substring(4));
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'rename', child: Text('修改标题')),
                  PopupMenuItem(value: 'client', child: Text(r['client_id'] == null ? '归到客户…' : '更换客户…')),
                  for (final t in templates)
                    PopupMenuItem(value: 'tpl:${t['id']}', child: Text('用「${t['name']}」重新生成')),
                  if (r['audio_deleted'] != 1) const PopupMenuItem(value: 'retranscribe', child: Text('重新转写')),
                  const PopupMenuItem(value: 'delete', child: Text('删除')),
                ],
              ),
          ],
        ),
        body: r == null
            ? const Center(child: CircularProgressIndicator())
            : TabBarView(children: [_report(r), if (retro) _retro(r), _transcript(r)]),
        bottomNavigationBar: player == null ? null : _playerBar(),
      ),
    );
  }

  Widget _statusBox(Json r) {
    if (r['status'] == 'failed') {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.error_outline, size: 48),
            const SizedBox(height: 12),
            Text('处理失败：${r['error'] ?? ''}', textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton(onPressed: () => _regenerate(), child: const Text('重试')),
          ]),
        ),
      );
    }
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const CircularProgressIndicator(),
        const SizedBox(height: 16),
        Text('${statusText[r['status']]}…长录音可能需要几分钟'),
      ]),
    );
  }

  static const _tplName = {
    'client': '客户沟通', 'team': '团队沟通', 'brainstorm': '头脑风暴', 'meeting': '通用会议', 'interview': '面谈',
    'auto': '自动识别',
  };

  void _tapLink(String _, String? href, String _) {
    if (href != null && href.startsWith('ts:')) _jump(int.parse(href.substring(3)));
  }

  Widget _header(Json r, String? title) {
    final started = DateTime.parse(r['started_at'] ?? r['created_at']).toLocal();
    final dur = r['duration_sec'] == null ? null : Duration(seconds: (r['duration_sec'] as num).round());
    Widget chip(IconData i, String t, [Color c = Neon.textDim]) => Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(i, size: 14, color: c),
      const SizedBox(width: 4),
      Text(t, style: TextStyle(fontSize: 12.5, color: c)),
    ]);
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Neon.cyan.withValues(alpha: .35)),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Neon.cyan.withValues(alpha: .12), Neon.violet.withValues(alpha: .06)],
        ),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title ?? r['title'], style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800, height: 1.4)),
        const SizedBox(height: 10),
        Wrap(spacing: 14, runSpacing: 6, children: [
          chip(Icons.event, '${started.month}月${started.day}日 ${started.hour.toString().padLeft(2, '0')}:${started.minute.toString().padLeft(2, '0')}'),
          if (dur != null) chip(Icons.schedule, '${dur.inMinutes} 分钟'),
          chip(Icons.label_outline, _tplName[r['template']] ?? r['template'], Neon.cyan),
          if (r['client_name'] != null) chip(Icons.business, r['client_name'], Neon.amber),
          if (hasAudio) chip(Icons.play_circle_outline, '点青色时间可回听', Neon.green),
        ]),
      ]),
    );
  }

  Widget _report(Json r) {
    if (r['report'] == null || busy) return _statusBox(r);
    final (title, sections) = splitReport(r['report']);
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 32),
      children: [
        _header(r, title),
        for (final s in sections.where((s) => !isRetro(s))) SectionCard(section: s, md: _linkify, onTapLink: _tapLink),
      ],
    );
  }

  Widget _retro(Json r) {
    final s = splitReport(r['report']).$2.firstWhere(isRetro);
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 32),
      children: [RetroView(section: s, md: _linkify, onTapLink: _tapLink)],
    );
  }

  Widget _transcript(Json r) {
    final segs = (r['transcript'] as List?)?.cast<Json>();
    if (segs == null) return _statusBox(r);
    if (segs.isEmpty) return const Center(child: Text('没有识别到语音'));
    final cur = player == null ? null : _segAt(player!.position.inMilliseconds / 1000);
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: segs.length,
      itemBuilder: (_, i) {
        final s = segs[i];
        return InkWell(
          onTap: hasAudio ? () => _jump((s['start'] as num).toInt() + 2) : null,
          child: _segTile(s, highlight: identical(s, cur)),
        );
      },
    );
  }
}
