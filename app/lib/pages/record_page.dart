import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../api.dart';
import '../recorder.dart';
import '../reminders.dart';
import '../state.dart';
import '../theme.dart';
import 'clients_page.dart';
import 'recording_detail.dart';

const statusText = {
  'uploaded': '排队中',
  'transcribing': '转写中',
  'summarizing': '生成报告中',
  'done': '已完成',
  'failed': '失败',
};

/// 通知栏开关 / 桌面小组件点一下：没在录就开录，在录就停。
/// 置 true 表示有一次待处理的切换；冷启动时录音页还没建好，建好后再处理。
final recordToggle = ValueNotifier(false);

class RecordPage extends StatefulWidget {
  const RecordPage({super.key});
  @override
  State<RecordPage> createState() => _RecordPageState();
}

class _RecordPageState extends State<RecordPage> {
  final rec = MeetingRecorder();
  final st = AppState.instance;
  /// 录音方式：自动识别（团队沟通/头脑风暴）或客户会议（必须先选客户）
  bool clientMode = false;
  Json? client;
  int? speakers; // 参会人数，null = 自动判断
  bool systemAudio = MeetingRecorder.supportsSystemAudio;
  List<Json> recordings = [];
  bool loading = false;
  double? uploadProgress;
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    rec.addListener(_onChange);
    st.addListener(_onChange);
    recordForClient.addListener(_fromClientPage);
    recordToggle.addListener(_toggle);
    WidgetsBinding.instance.addPostFrameCallback((_) => _toggle());
    _load();
  }

  /// 从客户详情点「录会议」过来
  void _fromClientPage() {
    final c = recordForClient.value;
    if (c == null || rec.recording) return;
    recordForClient.value = null;
    setState(() {
      clientMode = true;
      client = c;
    });
  }

  bool _toggling = false;
  Future<void> _toggle() async {
    if (_toggling || !recordToggle.value) return;
    recordToggle.value = false;
    _toggling = true;
    try {
      if (rec.recording) {
        await _stop();
      } else {
        // 一键开录：不弹选客户，直接按自动识别录（录完可在详情页「归到客户」）
        clientMode = false;
        await _start();
      }
    } finally {
      _toggling = false;
    }
  }

  Future<void> _chooseClient() async {
    final c = await pickClient(context);
    if (c != null && mounted) {
      setState(() {
        client = c;
        clientMode = true;
      });
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    rec.removeListener(_onChange);
    st.removeListener(_onChange);
    recordForClient.removeListener(_fromClientPage);
    recordToggle.removeListener(_toggle);
    rec.dispose();
    super.dispose();
  }

  void _onChange() => mounted ? setState(() {}) : null;

  Future<void> _load() async {
    final api = st.api;
    if (api == null) return;
    setState(() => loading = true);
    try {
      recordings = await api.recordings();
    } catch (e) {
      if (mounted) showMsg(context, e);
    }
    if (mounted) setState(() => loading = false);
    // 有处理中的就定时刷新
    _poll?.cancel();
    if (recordings.any((r) => !['done', 'failed'].contains(r['status']))) {
      _poll = Timer(const Duration(seconds: 5), _load);
    }
    // 前台时也顺手检查：在别的页面也能收到「报告好了」
    if (Platform.isAndroid) Reminders.checkReports(api).catchError((_) {});
    _retryPending();
  }

  Future<void> _start() async {
    if (clientMode && client == null) {
      await _chooseClient();
      if (client == null) return;
    }
    try {
      await rec.start(systemAudio: systemAudio);
      if (rec.systemError != null && mounted) {
        showMsg(context, '系统声音没录上（${rec.systemError}），这次只录麦克风。'
            '请在「系统设置 → 隐私与安全性 → 屏幕与系统录音」里允许艾米。');
      }
    } catch (e) {
      if (mounted) showMsg(context, e);
    }
  }

  Future<void> _stop() async {
    final started = rec.startedAt!;
    final duration = rec.elapsed;
    final (mic, sys) = await rec.stop();
    if (!mounted) return;
    final cl = clientMode ? client : null;
    final title = await _askTitle(started, cl);
    if (title == null) {
      // 用户选择丢弃
      await File(mic).delete().catchError((_) => File(mic));
      if (sys != null) await File(sys).delete().catchError((_) => File(sys));
      return;
    }
    final job = {
      'title': title,
      'template': cl != null ? 'client' : 'auto',
      'client_id': cl?['id'],
      'speaker_count': speakers,
      'source': Platform.isMacOS ? 'mac' : 'android',
      'started_at': started.toIso8601String(),
      'duration_sec': duration.inMilliseconds / 1000,
      'mic': mic,
      'system': sys,
    };
    st.pendingUploads.add(job);
    await st.savePendingUploads();
    await _upload(job);
  }

  Future<String?> _askTitle(DateTime started, Json? cl) {
    final ctl = TextEditingController(
        text: '${started.month}月${started.day}日 ${started.hour.toString().padLeft(2, '0')}:'
            '${started.minute.toString().padLeft(2, '0')} ${cl?['name'] ?? '自动识别'}');
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: const Text('录音完成'),
        content: TextField(controller: ctl, autofocus: true, decoration: const InputDecoration(labelText: '会议标题')),
        actions: [
          TextButton(
            onPressed: () async {
              final ok = await showDialog<bool>(
                context: c,
                builder: (c2) => AlertDialog(
                  title: const Text('确定丢弃这段录音？'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(c2, false), child: const Text('取消')),
                    TextButton(onPressed: () => Navigator.pop(c2, true), child: const Text('丢弃')),
                  ],
                ),
              );
              if (ok == true && c.mounted) Navigator.pop(c);
            },
            child: const Text('丢弃'),
          ),
          FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: const Text('上传并生成报告')),
        ],
      ),
    );
  }

  bool _uploading = false;

  Future<void> _upload(Json job) async {
    final api = st.api;
    if (api == null || _uploading) return;
    _uploading = true;
    setState(() => uploadProgress = 0);
    try {
      final up = await api.uploadRecording(
        title: job['title'],
        template: job['template'],
        source: job['source'],
        startedAt: DateTime.parse(job['started_at']),
        durationSec: (job['duration_sec'] as num).toDouble(),
        micPath: job['mic'],
        systemPath: job['system'],
        clientId: job['client_id'],
        speakerCount: job['speaker_count'],
        onProgress: (p) => mounted ? setState(() => uploadProgress = p) : null,
      );
      if (Platform.isAndroid && up['id'] != null) Reminders.watchReport(up['id']).catchError((_) {});
      st.pendingUploads.removeWhere((j) => j['mic'] == job['mic']);
      await st.savePendingUploads();
      // 上传成功后删除本机文件，省空间（服务器保留 30 天）
      for (final p in [job['mic'], job['system']]) {
        if (p != null) await File(p).delete().catchError((_) => File(p));
      }
      if (mounted) showMsg(context, '已上传，艾米正在转写和写报告');
    } catch (e) {
      if (mounted) showMsg(context, '上传失败，录音已保存在本机，稍后会自动重试。（$e）');
    } finally {
      _uploading = false;
      if (mounted) setState(() => uploadProgress = null);
    }
    _load();
  }

  Future<void> _retryPending() async {
    for (final job in List.of(st.pendingUploads)) {
      if (!File(job['mic']).existsSync()) {
        st.pendingUploads.remove(job);
        await st.savePendingUploads();
        continue;
      }
      await _upload(job);
      if (st.pendingUploads.contains(job)) break; // 还是失败就先不试了
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: neonAppBar('录音'),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            GlassCard(
              glowColor: rec.recording ? Neon.pink : null,
              padding: const EdgeInsets.all(16),
              child: Column(children: [
                  Text(rec.recording ? fmtDuration(rec.elapsed) : '00:00',
                      style: TextStyle(
                        fontSize: 36,
                        fontWeight: FontWeight.w300,
                        letterSpacing: 2,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: rec.recording ? Neon.red : Neon.text,
                      )),
                  const SizedBox(height: 12),
                  LinearProgressIndicator(value: rec.recording && !rec.paused ? rec.level : 0),
                  if (rec.recording)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(rec.paused
                          ? '已暂停'
                          : rec.withSystemAudio
                              ? '正在录：麦克风（我）+ 系统声音（对方）'
                              : '正在录：麦克风'),
                    ),
                  const SizedBox(height: 16),
                  if (!rec.recording) ...[
                    SegmentedButton<bool>(
                      segments: const [
                        ButtonSegment(value: false, icon: Icon(Icons.auto_awesome), label: Text('自动识别')),
                        ButtonSegment(value: true, icon: Icon(Icons.business_outlined), label: Text('客户会议')),
                      ],
                      selected: {clientMode},
                      onSelectionChanged: (v) {
                        setState(() => clientMode = v.first);
                        if (clientMode && client == null) _chooseClient();
                      },
                    ),
                    const SizedBox(height: 8),
                    if (!clientMode)
                      const Text('录完艾米自动判断是团队沟通还是头脑风暴', style: TextStyle(color: Neon.textDim, fontSize: 12))
                    else
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.business, color: Neon.cyan),
                        title: Text(client?['name'] ?? '还没选客户'),
                        subtitle: const Text('报告会对比这个客户以往的沟通，并更新客户档案'),
                        trailing: TextButton(onPressed: _chooseClient, child: Text(client == null ? '选择' : '更换')),
                      ),
                    const SizedBox(height: 8),
                    SpeakerPicker(value: speakers, onChanged: (v) => setState(() => speakers = v)),
                    if (MeetingRecorder.supportsSystemAudio)
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('同时录系统声音'),
                        subtitle: const Text('线上会议（腾讯会议/飞书/Zoom）打开；线下会议关掉'),
                        value: systemAudio,
                        onChanged: (v) => setState(() => systemAudio = v),
                      ),
                    const SizedBox(height: 8),
                  ],
                  Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    if (rec.recording) ...[
                      IconButton(
                        iconSize: 30,
                        style: IconButton.styleFrom(side: const BorderSide(color: Neon.line)),
                        color: Neon.cyan,
                        onPressed: rec.togglePause,
                        icon: Icon(rec.paused ? Icons.play_arrow : Icons.pause),
                      ),
                      const SizedBox(width: 20),
                    ],
                    NeonOrbButton(
                      icon: rec.recording ? Icons.stop_rounded : Icons.mic,
                      size: 76,
                      active: rec.recording,
                      onTap: st.api == null ? null : (rec.recording ? _stop : _start),
                    ),
                  ]),
                  Text(rec.recording ? '点击停止' : '点击开始录音',
                      style: const TextStyle(color: Neon.textDim, fontSize: 12, letterSpacing: 2)),
                  if (uploadProgress != null) ...[
                    const SizedBox(height: 16),
                    LinearProgressIndicator(value: uploadProgress),
                    Text('上传中 ${(uploadProgress! * 100).toStringAsFixed(0)}%'),
                  ],
                ]),
            ),
            if (st.pendingUploads.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.cloud_upload_outlined),
                title: Text('${st.pendingUploads.length} 段录音还没上传'),
                trailing: TextButton(onPressed: _retryPending, child: const Text('重试')),
              ),
            const SizedBox(height: 8),
            const SectionLabel('历史录音'),
            if (st.api == null) const NotConfigured(),
            if (loading && recordings.isEmpty) const Center(child: CircularProgressIndicator()),
            for (final r in recordings)
              GlassCard(
                padding: EdgeInsets.zero,
                margin: const EdgeInsets.symmetric(vertical: 5),
                child: ListTile(
                leading: Icon(r['mode'] == 'dual' ? Icons.headset_mic_outlined : Icons.mic_none),
                title: Text(r['title']),
                subtitle: Text([
                  if (r['client_name'] != null) r['client_name'],
                  fmtTime(DateTime.parse(r['started_at'] ?? r['created_at'])),
                  if (r['duration_sec'] != null) fmtDuration(Duration(seconds: (r['duration_sec'] as num).round())),
                ].join(' · ')),
                trailing: _StatusChip(r['status']),
                onTap: () async {
                  await Navigator.push(context, MaterialPageRoute(builder: (_) => RecordingDetailPage(id: r['id'])));
                  _load();
                },
              )),
          ],
        ),
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip(this.status);
  final String status;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final color = switch (status) { 'done' => Neon.green, 'failed' => Neon.red, _ => cs.tertiary };
    return Row(mainAxisSize: MainAxisSize.min, children: [
      if (!['done', 'failed'].contains(status))
        const Padding(
            padding: EdgeInsets.only(right: 6),
            child: SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2))),
      Text(statusText[status] ?? status, style: TextStyle(color: color)),
    ]);
  }
}


/// 参会人数：告诉转写服务有几个人，区分说话人更准
class SpeakerPicker extends StatelessWidget {
  const SpeakerPicker({super.key, required this.value, required this.onChanged, this.dense = false});
  final int? value;
  final ValueChanged<int?> onChanged;
  final bool dense;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Text('参会人数', style: TextStyle(fontSize: dense ? 12 : 14, color: Neon.textDim)),
      const SizedBox(width: 8),
      Expanded(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final n in <int?>[null, 2, 3, 4, 5, 6, 7, 8])
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: ChoiceChip(
                    label: Text(n == null ? '自动' : '$n', style: TextStyle(fontSize: dense ? 11 : 13)),
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    selected: value == n,
                    onSelected: (_) => onChanged(n),
                  ),
                ),
            ],
          ),
        ),
      ),
    ],
  );
}
