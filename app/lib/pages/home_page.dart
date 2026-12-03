import 'claude_page.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../api.dart';
import 'ask_page.dart';
import 'birthdays_page.dart';
import '../amy_core.dart';
import '../recorder.dart';
import '../state.dart';
import '../theme.dart';
import 'settings_page.dart';
import 'voice_input.dart' show showTextInput;

/// 主页：3D 艾米 + 对话气泡 + 今日概览 + 按住说话
class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.onOpenTab});
  final void Function(int tab) onOpenTab;
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final st = AppState.instance;
  final avatar = AmyCoreController.instance;
  final voice = VoiceNote();

  List<Json> birthdays = [];
  List<Json> questions = [];
  num? monthCost; // 本月花费（元）
  bool loaded = false;

  String bubble = '';
  Json? bubbleQuestion; // 气泡里正在问的问题
  bool listening = false;
  bool thinking = false;
  DateTime? _downAt;
  int _seen = -1;
  bool _greeted = false;

  @override
  void initState() {
    super.initState();
    st.addListener(_onState);
    WidgetsBinding.instance.addPostFrameCallback((_) => avatar.setMood(AmyMood.idle));
    _load();
  }

  @override
  void dispose() {
    st.removeListener(_onState);
    voice.dispose();
    super.dispose();
  }

  void _onState() {
    if (st.dataVersion != _seen) _load();
  }

  Future<void> _load() async {
    _seen = st.dataVersion;
    final api = st.api;
    if (api == null) {
      setState(() => loaded = true);
      if (!_greeted) _greet();
      return;
    }
    try {
      final r = await Future.wait([api.birthdays(), api.questions()]);
      birthdays = r[0];
      questions = r[1];
    } catch (_) {}
    api.usage().then((u) {
      if (mounted) setState(() => monthCost = u['month'] as num?);
    }).catchError((_) {});
    if (!mounted) return;
    setState(() => loaded = true);
    if (!_greeted) _greet();
  }

  // ---------------------------------------------------------------- 数据摘要

  Json? get nextBirthday => birthdays.isEmpty ? null : birthdays.first;

  String _greeting() {
    final h = DateTime.now().hour;
    final hi = h < 5
        ? '这么晚还没睡呀'
        : h < 11
            ? '早上好'
            : h < 13
                ? '中午好'
                : h < 18
                    ? '下午好'
                    : '晚上好';
    if (st.api == null) return '$hi！我是艾米～先到右上角的设置里连上服务器，我就能帮你干活啦。';
    final parts = <String>['$hi！'];
    final b = nextBirthday;
    if (b != null && (b['days_left'] as int) <= 7) {
      parts.add(b['days_left'] == 0 ? '今天是${b['name']}的生日！🎂' : '${b['name']}的生日还有 ${b['days_left']} 天，记得准备礼物。');
    }
    if (questions.isNotEmpty) parts.add('有 ${questions.length} 件事想问问你。');
    if (parts.length == 1) parts.add('今天有什么要我帮忙的吗？');
    return parts.join('');
  }

  void _greet() {
    _greeted = true;
    say(_greeting(), mood: questions.isNotEmpty ? AmyMood.curious : AmyMood.idle);
  }

  // ---------------------------------------------------------------- 说话

  void say(String text, {AmyMood mood = AmyMood.idle, Json? question}) {
    setState(() {
      bubble = text;
      bubbleQuestion = question;
    });
    avatar.setMood(mood);
    avatar.talk(Duration(milliseconds: (text.characters.length * 55).clamp(600, 9000)));
  }

  static const _tapLines = [
    '嗯？我在呢～',
    '有什么要我记的，按住下面的按钮跟我说就好。',
    '我一直在线，随时叫我～',
    '今天也一起加油吧！',
    '要开会了吗？点左下角的录音，我帮你整理纪要。',
  ];

  void _onTap() {
    if (listening || thinking) return;
    final r = math.Random();
    if (questions.isNotEmpty && r.nextBool()) {
      _askNextQuestion();
      return;
    }
    say(_tapLines[r.nextInt(_tapLines.length)], mood: r.nextBool() ? AmyMood.happy : AmyMood.curious);
    Future.delayed(const Duration(seconds: 3), () {
      if (mounted && !listening && !thinking) avatar.setMood(AmyMood.idle);
    });
  }

  void _askNextQuestion() {
    if (questions.isEmpty) return;
    final q = questions.first;
    say(q['question'], mood: AmyMood.curious, question: q);
  }

  Future<void> _answer(int i) async {
    final q = bubbleQuestion!;
    final r = await guard(context, () => st.api!.answer(q['id'], optionIndex: i));
    if (r == null) return;
    questions.removeWhere((x) => x['id'] == q['id']);
    final created = r['created'] as Json?;
    if (created == null) {
      say('好的，这件事我就不记了。', mood: AmyMood.idle);
    } else {
      say('记住啦，${created['name']}的生日。', mood: AmyMood.happy);
    }
    st.changed();
    if (questions.isNotEmpty) {
      Future.delayed(const Duration(milliseconds: 2600), () {
        if (mounted && bubbleQuestion == null) _askNextQuestion();
      });
    }
  }

  // ---------------------------------------------------------------- 语音

  Future<void> _startListen() async {
    if (st.api == null) {
      say('还没连上服务器哦，先到右上角设置一下吧。', mood: AmyMood.sad);
      return;
    }
    try {
      await voice.start();
      _downAt = DateTime.now();
      setState(() {
        listening = true;
        bubble = '我在听，说吧～';
        bubbleQuestion = null;
      });
      avatar.setMood(AmyMood.listening);
    } catch (e) {
      say('打不开麦克风：$e', mood: AmyMood.sad);
    }
  }

  Future<void> _endListen() async {
    if (!listening) return;
    setState(() => listening = false);
    if (DateTime.now().difference(_downAt!) < const Duration(milliseconds: 700)) {
      await voice.cancel();
      say('要按住按钮说话哦，说完再松开。', mood: AmyMood.curious);
      return;
    }
    final path = await voice.stop();
    if (path == null) return;
    setState(() {
      thinking = true;
      bubble = '让我想想……';
    });
    avatar.setMood(AmyMood.thinking);
    try {
      final r = await st.api!.parseVoice(path);
      await _showResult(r);
    } catch (e) {
      say('出了点问题：${e is ApiException ? e.message : e}', mood: AmyMood.sad);
    } finally {
      if (mounted) setState(() => thinking = false);
    }
  }

  Future<void> _showResult(Json r) async {
    final created = (r['created'] as List).cast<Json>();
    final qs = (r['questions'] as List).cast<Json>();
    st.changed();
    if (created.isEmpty && qs.isEmpty) {
      say(r['text'] == '' ? '没听清呢，可以再说一次吗？' : '“${r['text']}”……这句我没太明白要记什么。', mood: AmyMood.curious);
      return;
    }
    final lines = <String>[];
    for (final c in created) {
      lines.add('${c['name']}的生日（${c['calendar'] == 'lunar' ? '农历' : ''}${c['month']}月${c['day']}日）');
    }
    if (qs.isNotEmpty) {
      questions = [...qs, ...questions];
      final prefix = lines.isEmpty ? '' : '记下了${lines.join('、')}。不过';
      say('$prefix${qs.first['question']}', mood: AmyMood.curious, question: qs.first);
    } else {
      say('好的，记下了：${lines.join('；')}。', mood: AmyMood.happy);
      Future.delayed(const Duration(seconds: 4), () {
        if (mounted && !listening && !thinking) avatar.setMood(AmyMood.idle);
      });
    }
  }

  // ---------------------------------------------------------------- UI

  @override
  Widget build(BuildContext context) {
    final pad = MediaQuery.of(context).padding;
    // 从上往下顺排：标题 → 核心（占剩余空间）→ 气泡 → 概览 → 操作，中间不留空
    return Padding(
      padding: EdgeInsets.fromLTRB(14, pad.top + 6, 14, 8),
      child: Column(children: [
        Row(children: [
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const GlowText('艾米', size: 22, weight: FontWeight.w700),
            Text(_dateLine(), style: const TextStyle(fontSize: 11, color: Neon.textDim, letterSpacing: 1)),
          ]),
          const SizedBox(width: 8),
          StatusDot(
            label: st.api == null
                ? '未连接'
                : listening
                    ? '倾听中'
                    : thinking
                        ? '思考中'
                        : '在线',
            color: st.api == null ? Neon.amber : listening ? Neon.pink : thinking ? Neon.violet : Neon.green,
          ),
          if (monthCost != null) ...[
            const SizedBox(width: 6),
            Expanded(child: Align(alignment: Alignment.centerLeft, child: InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScaffold())),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: Neon.line),
                ),
                child: Text('¥${monthCost!.toStringAsFixed(2)}',
                    style: const TextStyle(fontSize: 11, color: Neon.textDim), overflow: TextOverflow.ellipsis),
              ),
            ))),
          ] else
            const Spacer(),
          IconButton(
            tooltip: '问艾米',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.auto_awesome, color: Neon.cyan),
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const AskPage())),
          ),
          IconButton(
            tooltip: 'Mac 上的 Claude',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.terminal, color: Neon.cyan),
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ClaudePage())),
          ),
          IconButton(
            tooltip: '设置',
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.tune, color: Neon.cyan),
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsScaffold())),
          ),
        ]),
        // 中央核心（点一下艾米会回应）
        Expanded(child: AmyCore(onTap: _onTap)),
        if (bubble.isNotEmpty) _bubble(),
        const SizedBox(height: 6),
        _stats(),
        const SizedBox(height: 4),
        _actions(),
      ]),
    );
  }

  String _dateLine() {
    final n = DateTime.now();
    const w = '一二三四五六日';
    return '${n.month.toString().padLeft(2, '0')}.${n.day.toString().padLeft(2, '0')}  周${w[n.weekday - 1]}';
  }

  Widget _bubble() {
    final q = bubbleQuestion;
    final opts = q == null ? <Json>[] : (q['options'] as List).cast<Json>();
    return GlassCard(
      glowColor: q != null ? Neon.pink : Neon.cyan,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text('艾米', style: TextStyle(color: q != null ? Neon.pink : Neon.cyan, fontSize: 11, letterSpacing: 2)),
          const Spacer(),
          if (q != null)
            GestureDetector(
              onTap: () => setState(() => bubbleQuestion = null),
              child: const Text('稍后再说', style: TextStyle(color: Neon.textDim, fontSize: 11)),
            ),
        ]),
        const SizedBox(height: 4),
        TypewriterText(bubble, key: ValueKey(bubble)),
        if (opts.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (var i = 0; i < opts.length; i++)
              _chip(opts[i]['label'], () => _answer(i), dim: opts[i]['patch'] == null),
          ]),
        ],
      ]),
    );
  }

  Widget _chip(String label, VoidCallback onTap, {bool dim = false}) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            color: dim ? Colors.transparent : Neon.pink.withValues(alpha: .14),
            border: Border.all(color: dim ? Neon.line : Neon.pink.withValues(alpha: .7)),
          ),
          child: Text(label, style: TextStyle(color: dim ? Neon.textDim : Neon.text, fontSize: 13)),
        ),
      );

  Widget _stats() {
    final b = nextBirthday;
    return Row(children: [
      Expanded(
        child: _Stat(
          value: '${questions.length}',
          label: '待你确认',
          color: questions.isEmpty ? Neon.text : Neon.amber,
          onTap: questions.isEmpty ? () => widget.onOpenTab(2) : _askNextQuestion,
        ),
      ),
      const SizedBox(width: 8),
      Expanded(
        child: _Stat(
          value: b == null ? '—' : (b['days_left'] == 0 ? '今天' : '${b['days_left']}天'),
          label: b == null ? '家人生日' : '${b['name']}生日',
          color: Neon.text,
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const BirthdaysPage())),
        ),
      ),
    ]);
  }

  Widget _actions() => Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
        _SmallAction(icon: Icons.graphic_eq, label: '录会议', onTap: () => widget.onOpenTab(1)),
        Column(mainAxisSize: MainAxisSize.min, children: [
          NeonOrbButton(
            icon: listening ? Icons.graphic_eq : Icons.mic,
            size: 74,
            active: listening,
            onTap: () => say('按住我说话，说完松开～', mood: AmyMood.curious),
            onLongPressStart: _startListen,
            onLongPressEnd: _endListen,
            child: thinking ? const Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator(strokeWidth: 2)) : null,
          ),
          Text(listening ? '松开结束' : '按住说话',
              style: TextStyle(color: listening ? Neon.pink : Neon.textDim, fontSize: 11, letterSpacing: 2)),
        ]),
        _SmallAction(
          icon: Icons.keyboard_alt_outlined,
          label: '打字',
          onTap: () async {
            if (st.api == null) return;
            await showTextInput(context);
            _load();
          },
        ),
      ]);
}

class _Stat extends StatelessWidget {
  const _Stat({required this.value, required this.label, required this.color, this.onTap});
  final String value, label;
  final Color color;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => GlassCard(
        margin: EdgeInsets.zero,
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
        radius: 12,
        onTap: onTap,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(value,
              style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                  color: color)),
          Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: Neon.textDim)),
        ]),
      );
}

class _SmallAction extends StatelessWidget {
  const _SmallAction({required this.icon, required this.label, required this.onTap});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(30),
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              width: 50,
              height: 50,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Neon.glass,
                border: Border.all(color: Neon.line),
              ),
              child: Icon(icon, color: Neon.cyan, size: 22),
            ),
            const SizedBox(height: 4),
            Text(label, style: const TextStyle(color: Neon.textDim, fontSize: 11, letterSpacing: 2)),
          ]),
        ),
      );
}

/// 逐字出现的文字（艾米说话时嘴同步动）
class TypewriterText extends StatefulWidget {
  const TypewriterText(this.text, {super.key});
  final String text;
  @override
  State<TypewriterText> createState() => _TypewriterTextState();
}

class _TypewriterTextState extends State<TypewriterText> {
  int shown = 0;
  Timer? _t;

  @override
  void initState() {
    super.initState();
    final total = widget.text.characters.length;
    _t = Timer.periodic(const Duration(milliseconds: 55), (t) {
      if (shown >= total) {
        t.cancel();
      } else {
        setState(() => shown++);
      }
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.text.characters.take(shown).toString();
    final done = shown >= widget.text.characters.length;
    return Text.rich(
      TextSpan(children: [
        TextSpan(text: text),
        if (!done) const TextSpan(text: ' ▍', style: TextStyle(color: Neon.cyan)),
      ]),
      style: const TextStyle(fontSize: 15, height: 1.5, color: Neon.text),
    );
  }
}
