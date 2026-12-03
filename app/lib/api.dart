import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef Json = Map<String, dynamic>;

/// 服务器地址和令牌存在本机。
class Settings {
  static const _kUrl = 'server_url';
  static const _kToken = 'token';

  static Future<(String, String)> load() async {
    final p = await SharedPreferences.getInstance();
    return (p.getString(_kUrl) ?? '', p.getString(_kToken) ?? '');
  }

  static Future<void> save(String url, String token) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_kUrl, url.trim().replaceAll(RegExp(r'/+$'), ''));
    await p.setString(_kToken, token.trim());
  }
}

class ApiException implements Exception {
  ApiException(this.message);
  final String message;
  @override
  String toString() => message;
}

class Api {
  Api._(this._dio);
  final Dio _dio;

  static Api? _instance;

  /// 读取本机设置并创建客户端；没配置时返回 null。
  static Future<Api?> fromSettings({bool refresh = false}) async {
    if (_instance != null && !refresh) return _instance;
    final (url, token) = await Settings.load();
    if (url.isEmpty || token.isEmpty) return _instance = null;
    final dio = Dio(
      BaseOptions(
        baseUrl: url,
        headers: {'Authorization': 'Bearer $token'},
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(minutes: 3),
      ),
    );
    return _instance = Api._(dio);
  }

  Future<T> _call<T>(Future<Response> Function() f) async {
    try {
      final r = await f();
      return r.data as T;
    } on DioException catch (e) {
      final data = e.response?.data;
      final detail = data is Map ? data['detail'] : null;
      if (e.response?.statusCode == 401) throw ApiException('令牌不对，请到设置里检查');
      if (detail != null) throw ApiException('$detail');
      throw ApiException('连不上服务器：${e.message ?? e.type.name}');
    }
  }

  List<Json> _list(dynamic d) => (d as List).cast<Json>();

  Future<bool> health() async {
    await _call(() => _dio.get('/health'));
    await _call(() => _dio.get('/api/templates'));
    return true;
  }

  // ---------------------------------------------------------- 录音
  Future<List<Json>> templates() async => _list(await _call(() => _dio.get('/api/templates')));

  Future<List<Json>> recordings() async => _list(await _call(() => _dio.get('/api/recordings')));

  Future<Json> recording(String id) => _call(() => _dio.get('/api/recordings/$id'));

  Future<Json> uploadRecording({
    required String title,
    required String template,
    required String source,
    required DateTime startedAt,
    required double durationSec,
    required String micPath,
    String? systemPath,
    String? clientId,
    int? speakerCount,
    void Function(double)? onProgress,
  }) async {
    final form = FormData.fromMap({
      'title': title,
      'template': template,
      'source': source,
      'started_at': startedAt.toIso8601String(),
      'duration_sec': durationSec.toStringAsFixed(1),
      'client_id': ?clientId,
      'speaker_count': ?speakerCount,
      'mic': await MultipartFile.fromFile(micPath, filename: micPath.split('/').last),
      if (systemPath != null) 'system': await MultipartFile.fromFile(systemPath, filename: systemPath.split('/').last),
    });
    return _call(
      () => _dio.post(
        '/api/recordings',
        data: form,
        options: Options(sendTimeout: const Duration(minutes: 30)),
        onSendProgress: (s, t) => onProgress?.call(t > 0 ? s / t : 0),
      ),
    );
  }

  Future<Json> patchRecording(String id, Json data) => _call(() => _dio.patch('/api/recordings/$id', data: data));

  Future<void> regenerate(String id, {String? template, bool retranscribe = false, int? speakerCount}) => _call(
    () => _dio.post(
      '/api/recordings/$id/regenerate',
      data: {'template': template, 'retranscribe': retranscribe, 'speaker_count': ?speakerCount},
    ),
  );

  Future<void> deleteRecording(String id) => _call(() => _dio.delete('/api/recordings/$id'));


  /// 录音文件地址和鉴权头（给播放器用）
  (String, Map<String, String>) audioSource(String id, String track) => (
    '${_dio.options.baseUrl}/api/recordings/$id/audio/$track',
    {'Authorization': '${_dio.options.headers['Authorization']}'},
  );

  // ---------------------------------------------------------- 客户档案
  Future<List<Json>> clients() async => _list(await _call(() => _dio.get('/api/clients')));

  Future<Json> client(String id) => _call(() => _dio.get('/api/clients/$id'));

  Future<Json> createClient(String name, {String note = ''}) =>
      _call(() => _dio.post('/api/clients', data: {'name': name, 'note': note}));

  Future<Json> patchClient(String id, Json data) => _call(() => _dio.patch('/api/clients/$id', data: data));

  Future<void> deleteClient(String id) => _call(() => _dio.delete('/api/clients/$id'));

  Future<Json> clientPrep(String id) => _call(
    () => _dio.post('/api/clients/$id/prep', options: Options(receiveTimeout: const Duration(minutes: 5))),
  );

  Future<Json> syncClientBooks(String id) => _call(
    () => _dio.post('/api/clients/$id/sync-books', options: Options(receiveTimeout: const Duration(minutes: 5))),
  );

  Future<Json> publishClient(String id) => _call(
    () => _dio.post('/api/clients/$id/publish', options: Options(receiveTimeout: const Duration(minutes: 5))),
  );

  Future<void> unpublishClient(String id) => _call(() => _dio.delete('/api/clients/$id/publish'));

  // ---------------------------------------------------------- 书架
  Future<List<Json>> books() async => _list(await _call(() => _dio.get('/api/books')));

  Future<Json> bookDoc(String path) => _call(() => _dio.get('/api/books/doc', queryParameters: {'path': path}));

  /// 统一问答：录音 / 客户 / 文件 / 待办 / 生日 / 书架
  Future<Json> ask(String q, List<Json> history) => _call(
    () => _dio.post('/api/ask', data: {'question': q, 'history': history}, options: Options(receiveTimeout: const Duration(minutes: 3))),
  );

  Future<Json> askStats() => _call(() => _dio.get('/api/ask/stats'));

  Future<Json> askBooks(String q) => _call(
    () => _dio.post('/api/books/ask', data: {'question': q}, options: Options(receiveTimeout: const Duration(minutes: 3))),
  );

  // ---------------------------------------------------------- 一句话 / 语音
  Future<Json> parseText(String text) => _call(() => _dio.post('/api/assistant/parse', data: {'text': text}));

  Future<String> transcribe(String path) async {
    final r = await _call<Json>(
      () async => _dio.post(
        '/api/assistant/transcribe',
        data: FormData.fromMap({'audio': await MultipartFile.fromFile(path, filename: path.split('/').last)}),
      ),
    );
    return (r['text'] ?? '') as String;
  }

  Future<Json> parseVoice(String path) async => _call(
    () async => _dio.post(
      '/api/assistant/voice',
      data: FormData.fromMap({'audio': await MultipartFile.fromFile(path, filename: path.split('/').last)}),
    ),
  );

  // ---------------------------------------------------------- 待你确认
  Future<List<Json>> questions() async => _list(await _call(() => _dio.get('/api/questions')));

  Future<Json> answer(String id, {int? optionIndex, Json? custom}) =>
      _call(() => _dio.post('/api/questions/$id/answer', data: {'option_index': optionIndex, 'custom': custom}));

  // ---------------------------------------------------------- 花费
  Future<Json> usage() => _call(() => _dio.get('/api/usage'));

  // ---------------------------------------------------------- 生日
  Future<List<Json>> birthdays() async => _list(await _call(() => _dio.get('/api/birthdays')));

  Future<Json> saveBirthday(String? id, Json data) => id == null
      ? _call(() => _dio.post('/api/birthdays', data: data))
      : _call(() => _dio.patch('/api/birthdays/$id', data: data));

  Future<void> deleteBirthday(String id) => _call(() => _dio.delete('/api/birthdays/$id'));

  // ---------------------------------------------------------- 文件
  Future<List<Json>> files({String? source, String? q, String? project}) async => _list(
    await _call(
      () => _dio.get('/api/files', queryParameters: {
        'source': ?source,
        'project': ?project,
        if (q != null && q.isNotEmpty) 'q': q,
      }),
    ),
  );

  /// 按项目浏览：[{project, count, last_at}]，project 为空串 = 没有项目
  Future<List<Json>> fileProjects() async => _list(await _call(() => _dio.get('/api/files/projects')));

  /// 版本历史，最新在前（第一项是当前版本，id 为 null）
  Future<List<Json>> fileVersions(String id) async => _list(await _call(() => _dio.get('/api/files/$id/versions')));

  Future<Json> fileVersionDiff(String id, String vid) =>
      _call(() => _dio.get('/api/files/$id/versions/$vid/diff'));

  Future<Json> restoreFileVersion(String id, String vid) =>
      _call(() => _dio.post('/api/files/$id/versions/$vid/restore'));

  Future<void> downloadFileVersion(String id, String vid, String savePath) =>
      _call(() => _dio.download('/api/files/$id/versions/$vid/download', savePath));

  Future<void> downloadFile(String id, String savePath) =>
      _call(() => _dio.download('/api/files/$id/download', savePath));


  Future<void> deleteFile(String id) => _call(() => _dio.delete('/api/files/$id'));

  /// 放进某个客户的分析报告；clientId 传空字符串 = 拿出来
  Future<Json> patchFile(String id, Json data) => _call(() => _dio.patch('/api/files/$id', data: data));

  /// 浏览器查看用的限时链接（完整地址）
  Future<String> fileViewUrl(String id) async {
    final Json r = await _call(() => _dio.post('/api/files/$id/view-link'));
    return r['url'] ?? '${_dio.options.baseUrl}${r['path']}';
  }

  // ---------------------------------------------------------- 记账 AI（只发商户名 / 月度汇总）
  Future<Json> ledgerClassify(List<String> lines) =>
      _call(() => _dio.post('/api/ledger/classify', data: {'lines': lines}));

  Future<List<String>> ledgerReview(String summary) async {
    final r = await _call<Json>(() => _dio.post('/api/ledger/review', data: {'summary': summary}));
    return (r['items'] as List).cast<String>();
  }

  // ---------------------------------------------------------------- Mac 上的 Claude Code
  Future<Json> claudeStatus() => _call(() => _dio.get('/api/claude/status'));
  Future<List<Json>> claudeSessions() async => _list(await _call(() => _dio.get('/api/claude/sessions')));
  Future<Json> claudeCreateSession(String project, String mode) =>
      _call(() => _dio.post('/api/claude/sessions', data: {'project': project, 'mode': mode}));
  Future<Json> claudePatchSession(String id, Json data) =>
      _call(() => _dio.patch('/api/claude/sessions/$id', data: data));
  Future<void> claudeDeleteSession(String id) => _call(() => _dio.delete('/api/claude/sessions/$id'));
  Future<List<Json>> claudeMessages(String id) async =>
      _list(await _call(() => _dio.get('/api/claude/sessions/$id/messages')));
  Future<Json> claudeSend(String id, String text) =>
      _call(() => _dio.post('/api/claude/sessions/$id/messages', data: {'text': text}));
  Future<void> claudeCancel(String msgId) => _call(() => _dio.post('/api/claude/messages/$msgId/cancel'));

  // ---------------------------------------------------------------- 截图 / 剪贴板处理
  /// intent: auto / ledger / summary / translate
  Future<Json> process(String intent, {String? text, String? imagePath, String title = '截图'}) => _call(
    () async => _dio.post(
      '/api/assistant/process',
      data: FormData.fromMap({
        'intent': intent,
        'title': title,
        if (text != null) 'text': text,
        if (imagePath != null) 'image': await MultipartFile.fromFile(imagePath, filename: imagePath.split('/').last),
      }),
    ),
  );

  /// 存到「文件」：文字存成 .md，或者一张图片
  Future<Json> saveToFiles({required String title, String? text, String? path}) => _call(
    () async => _dio.post(
      '/api/files',
      data: FormData.fromMap({
        'source': 'manual',
        'title': title,
        'file': path != null
            ? await MultipartFile.fromFile(path, filename: path.split('/').last)
            : MultipartFile.fromString(text ?? '', filename: '$title.md'),
      }),
    ),
  );
}
