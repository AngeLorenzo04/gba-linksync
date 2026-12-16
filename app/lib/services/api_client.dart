import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

import '../models/models.dart';

class RevisionConflictException implements Exception {
  final SaveRevisionInfo? remoteHead;
  RevisionConflictException(this.remoteHead);
  @override
  String toString() => 'RevisionConflictException(remoteHead: ${remoteHead?.id})';
}

class QrInitResponse {
  final String sessionId;
  final String challenge;
  final DateTime expiresAt;
  final String qrPayload;

  const QrInitResponse({
    required this.sessionId,
    required this.challenge,
    required this.expiresAt,
    required this.qrPayload,
  });
}

class ApiClient {
  static const Duration defaultTimeout = Duration(seconds: 4);

  final http.Client _http;
  ApiClient({http.Client? httpClient}) : _http = httpClient ?? http.Client();

  String _clean(String url) => url.replaceAll(RegExp(r'/+$'), '');

  Map<String, String> _headers(String? token, {bool json = true}) => {
        if (json) 'Content-Type': 'application/json',
        if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
      };

  Future<AuthSession> register({
    required String serverUrl,
    required String email,
    required String password,
    required String deviceName,
    required String platform,
  }) async {
    final base = _clean(serverUrl);
    final resp = await _http
        .post(
          Uri.parse('$base/api/v1/auth/register'),
          headers: _headers(null),
          body: jsonEncode({
            'email': email,
            'password': password,
            'device_name': deviceName,
            'platform': platform,
          }),
        )
        .timeout(defaultTimeout);
    if (resp.statusCode != 201) {
      throw Exception('Registrazione fallita (${resp.statusCode}): ${resp.body}');
    }
    return AuthSession.fromApiResponse(base, jsonDecode(resp.body) as Map<String, dynamic>);
  }

  Future<AuthSession> login({
    required String serverUrl,
    required String email,
    required String password,
    required String deviceName,
    required String platform,
  }) async {
    final base = _clean(serverUrl);
    final resp = await _http
        .post(
          Uri.parse('$base/api/v1/auth/login'),
          headers: _headers(null),
          body: jsonEncode({
            'email': email,
            'password': password,
            'device_name': deviceName,
            'platform': platform,
          }),
        )
        .timeout(defaultTimeout);
    if (resp.statusCode != 200) {
      throw Exception('Login fallito (${resp.statusCode}): ${resp.body}');
    }
    return AuthSession.fromApiResponse(base, jsonDecode(resp.body) as Map<String, dynamic>);
  }

  Future<QrInitResponse> initQrAuth({
    required String serverUrl,
    required String deviceName,
    required String platform,
  }) async {
    final base = _clean(serverUrl);
    final resp = await _http
        .post(
          Uri.parse('$base/api/v1/auth/qr/init'),
          headers: _headers(null),
          body: jsonEncode({'device_name': deviceName, 'platform': platform}),
        )
        .timeout(defaultTimeout);
    if (resp.statusCode != 201) {
      throw Exception('QR init fallito (${resp.statusCode}): ${resp.body}');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return QrInitResponse(
      sessionId: data['session_id'] as String,
      challenge: data['challenge'] as String,
      expiresAt: DateTime.parse(data['expires_at'] as String),
      qrPayload: data['qr_payload'] as String,
    );
  }

  WebSocketChannel connectQrWaiter(String serverUrl, String sessionId) {
    final wsBase = _toWsBase(_clean(serverUrl));
    return WebSocketChannel.connect(Uri.parse('$wsBase/ws/qr/$sessionId'));
  }

  Future<void> approveQrAuth({
    required AuthSession session,
    required String sessionId,
    required String challenge,
  }) async {
    final resp = await _http
        .post(
          Uri.parse('${session.serverUrl}/api/v1/auth/qr/approve'),
          headers: _headers(session.accessToken),
          body: jsonEncode({'session_id': sessionId, 'challenge': challenge}),
        )
        .timeout(defaultTimeout);
    if (resp.statusCode != 200) {
      throw Exception('Approvazione QR fallita (${resp.statusCode}): ${resp.body}');
    }
  }

  Future<BranchInfo> upsertGame({
    required AuthSession session,
    required String romSha256,
    required String gameCode,
    required String title,
  }) async {
    final resp = await _http
        .post(
          Uri.parse('${session.serverUrl}/api/v1/games'),
          headers: _headers(session.accessToken),
          body: jsonEncode({
            'rom_sha256': romSha256,
            'game_code': gameCode,
            'title': title,
          }),
        )
        .timeout(defaultTimeout);
    if (resp.statusCode != 200) {
      throw Exception('Upsert game fallito (${resp.statusCode}): ${resp.body}');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return BranchInfo.fromJson(data['main_branch'] as Map<String, dynamic>);
  }

  Future<List<BranchInfo>> listBranches(
    AuthSession session,
    String romSha256, {
    Duration timeout = defaultTimeout,
  }) async {
    final resp = await _http
        .get(
          Uri.parse('${session.serverUrl}/api/v1/games/$romSha256/branches'),
          headers: _headers(session.accessToken),
        )
        .timeout(timeout);
    if (resp.statusCode != 200) {
      throw Exception('Lista branch fallita (${resp.statusCode})');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return (data['branches'] as List<dynamic>)
        .map((e) => BranchInfo.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<BranchInfo> createBranch({
    required AuthSession session,
    required String romSha256,
    required String name,
    String? fromRevisionId,
  }) async {
    final resp = await _http
        .post(
          Uri.parse('${session.serverUrl}/api/v1/games/$romSha256/branches'),
          headers: _headers(session.accessToken),
          body: jsonEncode({
            'name': name,
            'from_revision_id': ?fromRevisionId,
          }),
        )
        .timeout(defaultTimeout);
    if (resp.statusCode != 201) {
      throw Exception('Creazione branch fallita (${resp.statusCode}): ${resp.body}');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return BranchInfo.fromJson(data['branch'] as Map<String, dynamic>);
  }

  Future<List<SaveRevisionInfo>> listRevisions(
    AuthSession session,
    String romSha256,
    String branchId,
  ) async {
    final resp = await _http
        .get(
          Uri.parse('${session.serverUrl}/api/v1/games/$romSha256/branches/$branchId/revisions'),
          headers: _headers(session.accessToken),
        )
        .timeout(defaultTimeout);
    if (resp.statusCode != 200) {
      throw Exception('Lista revisioni fallita (${resp.statusCode})');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return (data['revisions'] as List<dynamic>)
        .map((e) => SaveRevisionInfo.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<SaveRevisionInfo> pushRevision({
    required AuthSession session,
    required String romSha256,
    required String branchId,
    required Uint8List savBytes,
    Uint8List? screenshotPng,
    String? expectedHeadRevisionId,
    int playtimeDeltaSec = 0,
    String note = '',
  }) async {
    final uri = Uri.parse(
      '${session.serverUrl}/api/v1/games/$romSha256/branches/$branchId/revisions',
    );
    final req = http.MultipartRequest('POST', uri)
      ..headers['Authorization'] = 'Bearer ${session.accessToken}'
      ..fields['playtime_delta_sec'] = playtimeDeltaSec.toString()
      ..fields['note'] = note;

    if (expectedHeadRevisionId != null && expectedHeadRevisionId.isNotEmpty) {
      req.fields['expected_head_revision_id'] = expectedHeadRevisionId;
    }
    req.files.add(http.MultipartFile.fromBytes('sav', savBytes, filename: 'save.sav'));
    if (screenshotPng != null && screenshotPng.isNotEmpty) {
      req.files.add(http.MultipartFile.fromBytes('screenshot', screenshotPng, filename: 'thumb.png'));
    }

    final streamed = await _http.send(req).timeout(defaultTimeout);
    final resp = await http.Response.fromStream(streamed).timeout(defaultTimeout);
    if (resp.statusCode == 409) {
      final body = jsonDecode(resp.body) as Map<String, dynamic>;
      final rawRemote = body['remote_head'] as Map<String, dynamic>?;
      throw RevisionConflictException(
        rawRemote != null ? SaveRevisionInfo.fromJson(rawRemote) : null,
      );
    }
    if (resp.statusCode != 201) {
      throw Exception('Push salvataggio fallito (${resp.statusCode}): ${resp.body}');
    }
    final body = jsonDecode(resp.body) as Map<String, dynamic>;
    return SaveRevisionInfo.fromJson(body['revision'] as Map<String, dynamic>);
  }

  Future<Uint8List> downloadSav(AuthSession session, String revisionId) async {
    final resp = await _http
        .get(
          Uri.parse('${session.serverUrl}/api/v1/revisions/$revisionId/sav'),
          headers: _headers(session.accessToken, json: false),
        )
        .timeout(defaultTimeout);
    if (resp.statusCode != 200) {
      throw Exception('Download .sav fallito (${resp.statusCode})');
    }
    return resp.bodyBytes;
  }

  Future<Uint8List?> downloadScreenshot(AuthSession session, String revisionId) async {
    final resp = await _http
        .get(
          Uri.parse('${session.serverUrl}/api/v1/revisions/$revisionId/screenshot'),
          headers: _headers(session.accessToken, json: false),
        )
        .timeout(defaultTimeout);
    if (resp.statusCode != 200) return null;
    return resp.bodyBytes;
  }

  static String _toWsBase(String httpBase) {
    if (httpBase.startsWith('https://')) {
      return 'wss://${httpBase.substring(8)}';
    }
    if (httpBase.startsWith('http://')) {
      return 'ws://${httpBase.substring(7)}';
    }
    return 'ws://$httpBase';
  }
}
