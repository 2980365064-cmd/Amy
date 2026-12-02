import 'package:flutter/material.dart';

import '../api.dart';
import '../state.dart';
import '../theme.dart';
import 'voice_input.dart';

/// 「待你确认」：艾米拿不准的事出选择题问你
class QuestionsPage extends StatefulWidget {
  const QuestionsPage({super.key});
  @override
  State<QuestionsPage> createState() => _QuestionsPageState();
}

class _QuestionsPageState extends State<QuestionsPage> {
  final st = AppState.instance;
  List<Json>? qs;
  int _seenVersion = -1;

  @override
  void initState() {
    super.initState();
    st.addListener(_onState);
    _load();
  }

  @override
  void dispose() {
    st.removeListener(_onState);
    super.dispose();
  }

  void _onState() {
    if (st.dataVersion != _seenVersion) _load();
  }

  Future<void> _load() async {
    _seenVersion = st.dataVersion;
    final api = st.api;
    if (api == null) return;
    final r = await guard(context, () => api.questions());
    if (mounted) setState(() => qs = r ?? []);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: neonAppBar('待你确认'),
      body: st.api == null
          ? const NotConfigured()
          : qs == null
              ? const Center(child: CircularProgressIndicator())
              : RefreshIndicator(
                  onRefresh: () async {
                    await _load();
                    await st.refreshBadges();
                  },
                  child: ListView(padding: const EdgeInsets.fromLTRB(12, 12, 12, 120), children: [
                    if (qs!.isEmpty)
                      const Padding(padding: EdgeInsets.all(48), child: Center(child: Text('都确认完了 👍'))),
                    for (final q in qs!)
                      QuestionCard(q: q, onDone: () => setState(() => qs!.remove(q))),
                  ]),
                ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
      floatingActionButton: st.api == null
          ? null
          : Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              const VoiceButton(),
              const SizedBox(width: 16),
              FloatingActionButton.small(
                heroTag: 'text',
                tooltip: '打一句话',
                onPressed: () => showTextInput(context),
                child: const Icon(Icons.keyboard),
              ),
            ]),
    );
  }
}

class QuestionCard extends StatelessWidget {
  const QuestionCard({super.key, required this.q, required this.onDone});
  final Json q;
  final VoidCallback onDone;

  Future<void> _answer(BuildContext context, int i) async {
    final r = await guard(context, () => AppState.instance.api!.answer(q['id'], optionIndex: i));
    if (r == null) return;
    onDone();
    AppState.instance.changed();
  }

  @override
  Widget build(BuildContext context) {
    final draft = q['draft'] as Json;
    final opts = (q['options'] as List).cast<Json>();
    final desc = [
      '生日：${draft['name']}',
      '${draft['calendar'] == 'lunar' ? '农历' : '公历'} ${draft['month']}月${draft['day']}日',
    ];
    return GlassCard(
      glowColor: Neon.pink,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(q['question'], style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          for (final d in desc) Text(d, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (var i = 0; i < opts.length; i++)
              if (opts[i]['patch'] == null)
                OutlinedButton(onPressed: () => _answer(context, i), child: Text(opts[i]['label']))
              else
                FilledButton.tonal(
                  style: FilledButton.styleFrom(
                      backgroundColor: Neon.pink.withValues(alpha: .16),
                      foregroundColor: Colors.white,
                      side: BorderSide(color: Neon.pink.withValues(alpha: .6))),
                  onPressed: () => _answer(context, i),
                  child: Text(opts[i]['label']),
                ),
          ]),
        ]),
    );
  }
}
