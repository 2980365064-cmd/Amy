import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../api.dart';
import '../main.dart' show tabIndex;
import '../recorder.dart';
import '../reminders.dart';
import '../state.dart';
import '../theme.dart';
import '../widgets/report_view.dart';
import 'books_page.dart';
import '../widgets/web_view_page.dart';
import 'record_page.dart' show statusText;
import 'recording_detail.dart';

/// 在客户详情里点「录这个客户的会议」：录音页会接住这个客户
final recordForClient = ValueNotifier<Json?>(null);

/// 选客户（底部弹窗）：列出已有客户，或者输入名字新建。返回选中的客户。
Future<Json?> pickClient(BuildContext context) => showModalBottomSheet<Json>(
  context: context,
  isScrollControlled: true,
  builder: (_) => const _ClientPicker(),
);

class _ClientPicker extends StatefulWidget {
  const _ClientPicker();
  @override
  State<_ClientPicker> createState() => _ClientPickerState();
}

class _ClientPickerState extends State<_ClientPicker> {
  final ctl = TextEditingController();
  List<Json>? clients;

  Api get api => AppState.instance.api!;

  @override
  void initState() {
    super.initState();
    api.clients().then((c) => mounted ? setState(() => clients = c) : null).catchError((e) {
      if (mounted) showMsg(context, e);
    });
    ctl.addListener(() => setState(() {}));
  }

  Future<void> _create() async {
    final c = await guard(context, () => api.createClient(ctl.text.trim()));
    if (c != null && mounted) Navigator.pop(context, c);
  }

  @override
  Widget build(BuildContext context) {
    final q = ctl.text.trim();
    final list = (clients ?? []).where((c) => q.isEmpty || (c['name'] as String).contains(q)).toList();
    final exact = (clients ?? []).any((c) => c['name'] == q);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SizedBox(
        height: MediaQuery.of(context).size.height * .6,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: TextField(
                controller: ctl,
                decoration: const InputDecoration(
                  labelText: '搜索客户，或输入新客户名字',
                  prefixIcon: Icon(Icons.search),
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            if (q.isNotEmpty && !exact)
              ListTile(
                leading: const Icon(Icons.person_add_alt_1, color: Neon.cyan),
                title: Text('新建客户「$q」'),
                subtitle: const Text('建档后开始录音'),
                onTap: _create,
              ),
            if (clients == null) const Expanded(child: Center(child: CircularProgressIndicator())),
            if (clients != null)
              Expanded(
                child: list.isEmpty && q.isEmpty
                    ? const Center(child: Text('还没有客户，在上面输入名字新建'))
                    : ListView(
                        children: [
                          for (final c in list)
                            ListTile(
                              leading: const Icon(Icons.business_outlined),
                              title: Text(c['name']),
                              subtitle: Text('${c['meetings']} 次沟通'),
                              onTap: () => Navigator.pop(context, c),
                            ),
                        ],
                      ),
              ),
          ],
        ),
      ),
    );
  }
}

// ================================================================ 客户列表

class ClientsPage extends StatefulWidget {
  const ClientsPage({super.key});
  @override
  State<ClientsPage> createState() => _ClientsPageState();
}

class _ClientsPageState extends State<ClientsPage> {
  final st = AppState.instance;
  List<Json> clients = [];
  bool loading = false;

  @override
  void initState() {
    super.initState();
    st.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    st.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final api = st.api;
    if (api == null || loading) return;
    setState(() => loading = true);
    try {
      clients = await api.clients();
    } catch (e) {
      if (mounted) showMsg(context, e);
    }
    if (mounted) setState(() => loading = false);
  }

  Future<void> _add() async {
    final ctl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('新建客户'),
        content: TextField(controller: ctl, autofocus: true, decoration: const InputDecoration(labelText: '客户名字')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(c, ctl.text.trim()), child: const Text('建档')),
        ],
      ),
    );
    if (name == null || name.isEmpty || !mounted) return;
    final c = await guard(context, () => st.api!.createClient(name));
    if (c == null || !mounted) return;
    await _open(c);
  }

  Future<void> _open(Json c) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => ClientDetailPage(id: c['id'])));
    _load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: neonAppBar('客户', subtitle: '每个客户的会议、报告和档案', actions: [
      if (st.api != null)
        IconButton(
          tooltip: '问书架',
          icon: const Icon(Icons.menu_book_outlined),
          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const AskBooksPage())),
        ),
    ]),
    floatingActionButton: st.api == null
        ? null
        : FloatingActionButton(onPressed: _add, tooltip: '新建客户', child: const Icon(Icons.person_add_alt_1)),
    body: RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (st.api == null) const NotConfigured(),
          if (loading && clients.isEmpty) const Center(child: CircularProgressIndicator()),
          if (!loading && clients.isEmpty && st.api != null)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Text('还没有客户。录「客户会议」时选新客户会自动建档，也可以点右下角新建。', textAlign: TextAlign.center),
            ),
          for (final c in clients)
            GlassCard(
              padding: EdgeInsets.zero,
              margin: const EdgeInsets.symmetric(vertical: 5),
              child: ListTile(
                leading: const Icon(Icons.business_outlined, color: Neon.cyan),
                title: Text(c['name']),
                subtitle: Text([
                  '${c['meetings']} 次沟通',
                  if (c['last_meeting'] != null) '最近 ${fmtTime(DateTime.parse(c['last_meeting']))}',
                ].join(' · ')),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _open(c),
              ),
            ),
        ],
      ),
    ),
  );
}

// ================================================================ 客户详情

class ClientDetailPage extends StatefulWidget {
  const ClientDetailPage({super.key, required this.id});
  final String id;
  @override
  State<ClientDetailPage> createState() => _ClientDetailPageState();
}

class _ClientDetailPageState extends State<ClientDetailPage> {
  Json? c;
  bool prepping = false;
  bool working = false; // 同步分析报告 / 发布到书架

  Future<void> _work(Future<void> Function() f) async {
    setState(() => working = true);
    await f();
    if (mounted) setState(() => working = false);
  }

  Future<void> _syncBooks() => _work(() async {
    final r = await guard(context, () => api.syncClientBooks(widget.id));
    if (r != null && mounted) {
      setState(() => c = r);
      showMsg(context, '分析报告要点已合并进客户档案');
    }
  });

  Future<void> _publish() => _work(() async {
    final r = await guard(context, () => api.publishClient(widget.id));
    if (r == null || !mounted) return;
    setState(() => c = {...c!, 'published_url': r['url']});
    Clipboard.setData(ClipboardData(text: r['url']));
    showMsg(context, '已发布到书架，链接已复制（书架有密码）');
  });

  Future<void> _unpublish() => _work(() async {
    await guard(context, () => api.unpublishClient(widget.id));
    if (mounted) setState(() => c = {...c!, 'published_url': null});
  });

  Api get api => AppState.instance.api!;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final r = await guard(context, () => api.client(widget.id));
    if (r != null && mounted) setState(() => c = r);
  }

  Future<void> _prep() async {
    setState(() => prepping = true);
    final r = await guard(context, () => api.clientPrep(widget.id));
    if (!mounted) return;
    setState(() {
      prepping = false;
      if (r != null) c = {...c!, 'prep': r['prep'], 'prep_at': r['prep_at']};
    });
  }

  Future<void> _edit(String field, String label, {bool multi = false}) async {
    final ctl = TextEditingController(text: c![field] ?? '');
    final v = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(label),
        content: TextField(
          controller: ctl,
          autofocus: true,
          maxLines: multi ? 8 : 1,
          decoration: InputDecoration(hintText: multi ? '公司背景、联系人、偏好……艾米写报告和会前准备时会参考' : null),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(d, ctl.text.trim()), child: const Text('保存')),
        ],
      ),
    );
    if (v == null || !mounted) return;
    final r = await guard(context, () => api.patchClient(widget.id, {field: v}));
    if (r != null && mounted) setState(() => c = r);
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('删除客户「${c!['name']}」？'),
        content: const Text('档案会删除；录音和报告保留在「录音」里。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(d, true), child: const Text('删除')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await guard(context, () => api.deleteClient(widget.id));
    if (mounted) Navigator.pop(context);
  }

  void _record() {
    recordForClient.value = c;
    tabIndex.value = 1;
    Navigator.popUntil(context, (r) => r.isFirst);
  }

  @override
  Widget build(BuildContext context) {
    final c = this.c;
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          title: Text(c?['name'] ?? ''),
          bottom: TabBar(
            labelStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
            unselectedLabelStyle: const TextStyle(fontSize: 12.5),
            labelPadding: EdgeInsets.zero,
            indicatorSize: TabBarIndicatorSize.label,
            tabs: [
              const Tab(height: 58, iconMargin: EdgeInsets.only(bottom: 4), icon: Icon(Icons.mic_none, size: 20), text: '会议记录'),
              const Tab(height: 58, iconMargin: EdgeInsets.only(bottom: 4), icon: Icon(Icons.badge_outlined, size: 20), text: '客户档案'),
              Tab(
                height: 58,
                iconMargin: const EdgeInsets.only(bottom: 4),
                icon: Badge(
                  isLabelVisible: (c?['books'] as List?)?.isNotEmpty == true,
                  label: Text('${(c?['books'] as List?)?.length ?? 0}'),
                  child: const Icon(Icons.menu_book_outlined, size: 20),
                ),
                text: '分析报告',
              ),
              const Tab(height: 58, iconMargin: EdgeInsets.only(bottom: 4), icon: Icon(Icons.fact_check_outlined, size: 20), text: '会前准备'),
            ],
          ),
          actions: [
            if (c != null)
              PopupMenuButton<String>(
                enabled: !working,
                onSelected: (v) => switch (v) {
                  'rename' => _edit('name', '客户名字'),
                  'note' => _edit('note', '我的备注', multi: true),
                  'publish' => _publish(),
                  'unpublish' => _unpublish(),
                  _ => _delete(),
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'rename', child: Text('改名字')),
                  const PopupMenuItem(value: 'note', child: Text('编辑备注')),
                  PopupMenuItem(value: 'publish', child: Text(c['published_url'] == null ? '发布到书架' : '更新书架上的纪要')),
                  if (c['published_url'] != null) const PopupMenuItem(value: 'unpublish', child: Text('从书架撤下')),
                  const PopupMenuItem(value: 'delete', child: Text('删除客户')),
                ],
              ),
          ],
        ),
        floatingActionButton: c == null
            ? null
            : FloatingActionButton.extended(
                shape: const StadiumBorder(),
                onPressed: _record,
                icon: const Icon(Icons.mic),
                label: const Text('录会议'),
              ),
        body: c == null
            ? const Center(child: CircularProgressIndicator())
            : Column(children: [
                if (working) const LinearProgressIndicator(),
                Expanded(child: TabBarView(children: [_meetings(c), _profile(c), _books(c), _prepView(c)])),
              ]),
      ),
    );
  }

  Widget _meetings(Json c) {
    final recs = (c['recordings'] as List).cast<Json>();
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
        children: [
          if (recs.isEmpty)
            const Padding(padding: EdgeInsets.all(32), child: Text('还没有会议记录，点右下角开始录', textAlign: TextAlign.center)),
          for (final r in recs)
            GlassCard(
              padding: EdgeInsets.zero,
              margin: const EdgeInsets.symmetric(vertical: 5),
              child: ListTile(
                title: Text(r['title']),
                subtitle: Text([
                  fmtTime(DateTime.parse(r['started_at'] ?? r['created_at'])),
                  if (r['duration_sec'] != null) fmtDuration(Duration(seconds: (r['duration_sec'] as num).round())),
                ].join(' · ')),
                trailing: Text(statusText[r['status']] ?? r['status'],
                    style: TextStyle(color: r['status'] == 'done' ? Neon.green : Neon.textDim)),
                onTap: () async {
                  await Navigator.push(context, MaterialPageRoute(builder: (_) => RecordingDetailPage(id: r['id'])));
                  _load();
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _books(Json c) {
    final docs = (c['books'] as List).cast<Json>();
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
      children: [
        if (docs.isEmpty)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Text('书架上还没有「${c['name']}」的分析报告。\n报告标题里带客户名，或在报告开头加一行 client: ${c['name']}，发布书架后就会出现在这里。\n也可以在「Claude 文件」里点 📂 把报告放进来。',
                textAlign: TextAlign.center, style: const TextStyle(color: Neon.textDim)),
          )
        else ...[
          for (final d in docs)
            GlassCard(
              padding: EdgeInsets.zero,
              margin: const EdgeInsets.symmetric(vertical: 5),
              child: ListTile(
                leading: Icon(d['file_id'] != null ? Icons.description_outlined : Icons.menu_book, color: Neon.cyan),
                title: Text(d['title']),
                subtitle: Text(['《${d['book_title']}》', if ((d['date'] as String).isNotEmpty) d['date']].join(' · ')),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  if (d['file_id'] != null) {  // 从 Claude 文件放进来的：浏览器看原样
                    final url = await guard(context, () => AppState.instance.api!.fileViewUrl(d['file_id']));
                    if (url != null && mounted) openInApp(context, url, title: d['title']);
                    return;
                  }
                  Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => BookDocPage(path: d['path'], title: d['title'], url: d['url'])),
                  );
                },
              ),
            ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: working ? null : _syncBooks,
            icon: const Icon(Icons.sync),
            label: const Text('把分析报告要点合并进客户档案'),
          ),
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text('艾米写这个客户的会议报告和会前准备时，会自动参考这些分析报告',
                textAlign: TextAlign.center, style: TextStyle(color: Neon.textDim, fontSize: 12)),
          ),
        ],
      ],
    );
  }

  Widget _profile(Json c) => ListView(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
    children: [
      if (c['published_url'] != null)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: GlassCard(
            padding: EdgeInsets.zero,
            child: ListTile(
              leading: const Icon(Icons.public, color: Neon.green),
              title: const Text('已发布到书架'),
              subtitle: Text(c['published_url'], maxLines: 1, overflow: TextOverflow.ellipsis),
              trailing: IconButton(
                icon: const Icon(Icons.copy),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: c['published_url']));
                  showMsg(context, '链接已复制');
                },
              ),
              onTap: () => openInBrowser(context, c['published_url']),
            ),
          ),
        ),
      GlassCard(
        padding: const EdgeInsets.all(12),
        child: InkWell(
          onTap: () => _edit('note', '我的备注', multi: true),
          child: Row(children: [
            const Icon(Icons.edit_note, color: Neon.cyan),
            const SizedBox(width: 8),
            Expanded(
              child: Text((c['note'] as String?)?.isNotEmpty == true ? c['note'] : '点这里写备注（背景、联系人、偏好）',
                  style: TextStyle(color: (c['note'] as String?)?.isNotEmpty == true ? Neon.text : Neon.textDim)),
            ),
          ]),
        ),
      ),
      const SizedBox(height: 12),
      if (c['profile'] == null)
        const Padding(
          padding: EdgeInsets.all(24),
          child: Text('每次客户会议的报告生成后，艾米会自动整理这里：需求、已定方案、双方承诺、待解决问题和沟通记录。',
              textAlign: TextAlign.center, style: TextStyle(color: Neon.textDim)),
        )
      else
        for (final s in splitReport(c['profile']).$2) SectionCard(section: s, md: (m) => m),
    ],
  );

  Widget _prepView(Json c) => ListView(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
    children: [
      FilledButton.icon(
        onPressed: prepping ? null : _prep,
        icon: prepping
            ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
            : const Icon(Icons.auto_awesome),
        label: Text(prepping ? '艾米正在准备…' : (c['prep'] == null ? '生成会前问题清单' : '重新生成')),
      ),
      if (c['prep_at'] != null)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text('生成于 ${fmtTime(DateTime.parse(c['prep_at']))}',
              textAlign: TextAlign.center, style: const TextStyle(color: Neon.textDim, fontSize: 12)),
        ),
      const SizedBox(height: 12),
      if (c['prep'] != null)
        for (final s in splitReport(c['prep']).$2) SectionCard(section: s, md: (m) => m),
    ],
  );
}
