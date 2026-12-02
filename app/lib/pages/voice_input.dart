import 'package:amy_actions/amy_actions.dart';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';

import '../api.dart';
import '../recorder.dart';
import '../state.dart';
import 'questions_page.dart' show QuestionCard;

/// 按住说话的麦克风按钮：松开后识别 → 艾米解析成生日/手机动作 → 展示结果，拿不准的当场问你。
class VoiceButton extends StatefulWidget {
  const VoiceButton({super.key});
  @override
  State<VoiceButton> createState() => _VoiceButtonState();
}

class _VoiceButtonState extends State<VoiceButton> {
  final _voice = VoiceNote();
  bool _listening = false;
  bool _busy = false;
  DateTime? _down;

  @override
  void dispose() {
    _voice.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    try {
      await _voice.start();
      _down = DateTime.now();
      setState(() => _listening = true);
    } catch (e) {
      if (mounted) showMsg(context, e);
    }
  }

  Future<void> _end() async {
    if (!_listening) return;
    setState(() => _listening = false);
    if (DateTime.now().difference(_down!) < const Duration(milliseconds: 600)) {
      await _voice.cancel();
      if (mounted) showMsg(context, '按住麦克风说话，说完松开');
      return;
    }
    final path = await _voice.stop();
    if (path == null || !mounted) return;
    setState(() => _busy = true);
    final r = await guard(context, () => AppState.instance.api!.parseVoice(path));
    if (mounted) setState(() => _busy = false);
    if (r != null && mounted) await showParseResult(context, r);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return GestureDetector(
      onLongPressStart: (_) => _start(),
      onLongPressEnd: (_) => _end(),
      onLongPressCancel: _end,
      child: FloatingActionButton.large(
        heroTag: 'voice',
        tooltip: '按住说话',
        backgroundColor: _listening ? cs.error : null,
        onPressed: () => showMsg(context, '按住说话，说完松开'),
        child: _busy
            ? const CircularProgressIndicator()
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(_listening ? Icons.graphic_eq : Icons.mic, size: 36),
                  Text(_listening ? '松开结束' : '按住说', style: const TextStyle(fontSize: 11)),
                ],
              ),
      ),
    );
  }
}

Future<void> showTextInput(BuildContext context) async {
  final ctl = TextEditingController();
  final text = await showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('告诉艾米'),
      content: TextField(
        controller: ctl,
        autofocus: true,
        maxLines: 3,
        decoration: const InputDecoration(hintText: '例：我妈生日是农历三月初八\n例：明早七点叫我起床'),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
        FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: const Text('记下')),
      ],
    ),
  );
  if (text == null || text.isEmpty || !context.mounted) return;
  final r = await guard(context, () => AppState.instance.api!.parseText(text));
  if (r != null && context.mounted) await showParseResult(context, r);
}

Future<void> showParseResult(BuildContext context, Json r) async {
  final created = (r['created'] as List).cast<Json>();
  final questions = (r['questions'] as List).cast<Json>().toList();
  AppState.instance.changed();
  final acts = ((r['actions'] ?? []) as List).cast<Json>();
  for (final x in acts) {
    try {
      final m = await AmyActions.run(x);
      if (context.mounted) showMsg(context, m);
    } catch (e) {
      if (context.mounted) showMsg(context, '${x['label'] ?? '没做成'}：${e is PlatformException ? e.message : e}');
    }
  }
  if (created.isEmpty && questions.isEmpty && acts.isNotEmpty) return;
  if (created.isEmpty && questions.isEmpty) {
    showMsg(context, r['text'] == '' ? '没听清，再说一次？' : '没听懂要记什么：“${r['text']}”');
    return;
  }
  await showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    builder: (c) => StatefulBuilder(
      builder: (c, set) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(16),
          children: [
            Text('“${r['text']}”', style: Theme.of(c).textTheme.bodySmall),
            const SizedBox(height: 8),
            for (final x in created)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.cake, color: Colors.green),
                title: Text('已记住${x['name']}的生日'),
                subtitle: Text('${x['calendar'] == 'lunar' ? '农历' : '公历'}${x['month']}月${x['day']}日'),
              ),
            for (final q in List.of(questions)) QuestionCard(q: q, onDone: () => set(() => questions.remove(q))),
            const SizedBox(height: 8),
            FilledButton(onPressed: () => Navigator.pop(c), child: const Text('好的')),
          ],
        ),
      ),
    ),
  );
}
