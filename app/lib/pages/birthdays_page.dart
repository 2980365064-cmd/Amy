import 'package:flutter/material.dart';

import '../api.dart';
import '../state.dart';
import '../theme.dart';
import 'voice_input.dart';

class BirthdaysPage extends StatefulWidget {
  const BirthdaysPage({super.key});
  @override
  State<BirthdaysPage> createState() => _BirthdaysPageState();
}

class _BirthdaysPageState extends State<BirthdaysPage> {
  final st = AppState.instance;
  List<Json> list = [];
  int _seen = -1;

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
    if (st.dataVersion != _seen) _load();
  }

  Future<void> _load() async {
    _seen = st.dataVersion;
    if (st.api == null) return;
    final r = await guard(context, () => st.api!.birthdays());
    if (r != null && mounted) setState(() => list = r);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: neonAppBar('家人生日', actions: [
        IconButton(tooltip: '说一句话添加', icon: const Icon(Icons.keyboard_voice_outlined), onPressed: () => showTextInput(context)),
      ]),
      body: st.api == null
          ? const NotConfigured()
          : RefreshIndicator(
              onRefresh: _load,
              child: list.isEmpty
                  ? ListView(children: const [
                      Padding(
                        padding: EdgeInsets.all(48),
                        child: Text('还没有记录。\n点右下角添加，支持农历生日，每年自动换算。', textAlign: TextAlign.center),
                      )
                    ])
                  : ListView(padding: const EdgeInsets.symmetric(horizontal: 12), children: [
                      for (final b in list)
                        GlassCard(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          margin: const EdgeInsets.symmetric(vertical: 5),
                          glowColor: b['days_left'] <= 7 ? Neon.amber : null,
                          child: ListTile(
                          leading: Container(
                            width: 46,
                            height: 46,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.all(color: (b['days_left'] <= 7 ? Neon.amber : Neon.cyan).withValues(alpha: .7)),
                              boxShadow: Neon.glow(b['days_left'] <= 7 ? Neon.amber : Neon.cyan, blur: 12, opacity: .35),
                            ),
                            child: Text(b['days_left'] == 0 ? '🎂' : '${b['days_left']}',
                                style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w800,
                                    color: b['days_left'] <= 7 ? Neon.amber : Neon.cyan)),
                          ),
                          title: Text([b['name'], if ((b['relation'] ?? '').isNotEmpty && b['relation'] != b['name']) '（${b['relation']}）'].join()),
                          subtitle: Text([
                            b['calendar'] == 'lunar'
                                ? '农历${b['leap_month'] == 1 ? '闰' : ''}${b['month']}月${b['day']}日 → 今年 ${_md(b['next_date'])}'
                                : '${b['month']}月${b['day']}日',
                            if (b['age'] != null) '${b['age']} 岁',
                            if ((b['note'] ?? '').isNotEmpty) b['note'],
                          ].join(' · ')),
                          trailing: Text(b['days_left'] == 0 ? '今天' : '${b['days_left']} 天后',
                              style: const TextStyle(color: Neon.textDim, fontSize: 12)),
                          onTap: () => _edit(b),
                        )),
                    ]),
            ),
      floatingActionButton:
          st.api == null ? null : FloatingActionButton(onPressed: () => _edit(null), child: const Icon(Icons.add)),
    );
  }

  String _md(String iso) {
    final d = DateTime.parse(iso);
    return '${d.month}月${d.day}日';
  }

  Future<void> _edit(Json? b) async {
    final name = TextEditingController(text: b?['name']);
    final relation = TextEditingController(text: b?['relation']);
    final note = TextEditingController(text: b?['note']);
    final year = TextEditingController(text: b?['birth_year']?.toString());
    String cal = b?['calendar'] ?? 'solar';
    int month = b?['month'] ?? 1, day = b?['day'] ?? 1;
    bool leap = b?['leap_month'] == 1;
    final remind = <int>{...((b?['remind_days'] as List?)?.cast<int>() ?? [7, 1, 0])};

    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(c).viewInsets.bottom + 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(child: TextField(controller: name, decoration: const InputDecoration(labelText: '称呼（如 妈妈）'))),
              const SizedBox(width: 12),
              Expanded(child: TextField(controller: relation, decoration: const InputDecoration(labelText: '关系'))),
            ]),
            const SizedBox(height: 12),
            SegmentedButton<String>(
              segments: const [ButtonSegment(value: 'solar', label: Text('公历')), ButtonSegment(value: 'lunar', label: Text('农历'))],
              selected: {cal},
              onSelectionChanged: (s) => set(() => cal = s.first),
            ),
            Row(children: [
              DropdownButton<int>(
                value: month,
                items: [for (var m = 1; m <= 12; m++) DropdownMenuItem(value: m, child: Text('$m月'))],
                onChanged: (v) => set(() => month = v!),
              ),
              const SizedBox(width: 12),
              DropdownButton<int>(
                value: day,
                items: [for (var d = 1; d <= (cal == 'lunar' ? 30 : 31); d++) DropdownMenuItem(value: d, child: Text('$d日'))],
                onChanged: (v) => set(() => day = v!),
              ),
              if (cal == 'lunar') ...[
                const SizedBox(width: 12),
                FilterChip(label: const Text('闰月'), selected: leap, onSelected: (v) => set(() => leap = v)),
              ],
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: year,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: '出生年（可不填）'),
                ),
              ),
            ]),
            TextField(controller: note, decoration: const InputDecoration(labelText: '备注：喜好、送过的礼物'), maxLines: null),
            const SizedBox(height: 8),
            Wrap(spacing: 8, children: [
              const Text('提前提醒：'),
              for (final d in const [30, 7, 3, 1, 0])
                FilterChip(
                  label: Text(d == 0 ? '当天' : '$d 天'),
                  selected: remind.contains(d),
                  onSelected: (v) => set(() => v ? remind.add(d) : remind.remove(d)),
                ),
            ]),
            const SizedBox(height: 12),
            Row(children: [
              if (b != null)
                TextButton(
                  onPressed: () async {
                    await guard(c, () => st.api!.deleteBirthday(b['id']));
                    if (c.mounted) Navigator.pop(c, true);
                  },
                  child: const Text('删除'),
                ),
              const Spacer(),
              FilledButton(
                onPressed: () async {
                  if (name.text.trim().isEmpty) return;
                  final r = await guard(
                      c,
                      () => st.api!.saveBirthday(b?['id'], {
                            'name': name.text.trim(),
                            'relation': relation.text.trim(),
                            'calendar': cal,
                            'month': month,
                            'day': day,
                            'leap_month': cal == 'lunar' && leap,
                            'birth_year': int.tryParse(year.text.trim()),
                            'note': note.text.trim(),
                            'remind_days': remind.toList(),
                          }));
                  if (r != null && c.mounted) Navigator.pop(c, true);
                },
                child: const Text('保存'),
              ),
            ]),
          ]),
        ),
      ),
    );
    if (ok == true) st.changed();
  }
}
