import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

import '../config/supabase_config.dart';
import '../models/models.dart';

class RevisionConflictException implements Exception {
  final SaveRevisionInfo? remoteHead;
  RevisionConflictException(this.remoteHead);
  @override
  String toString() => 'RevisionConflictException(remoteHead: ${remoteHead?.id})';
}

class EmailConfirmationRequiredException implements Exception {
  final String message;
  EmailConfirmationRequiredException(this.message);
  @override
  String toString() => message;
}

class BranchNotFoundException implements Exception {
  final String branchId;
  BranchNotFoundException(this.branchId);
  @override
  String toString() => 'BranchNotFoundException($branchId)';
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

class QrPollResult {
  final String status; // pending | approved | expired | consumed
  final AuthSession? session;

  const QrPollResult({required this.status, this.session});
}

class ApiClient {
  static const Duration defaultTimeout = Duration(seconds: 4);
  static const Duration cloudTimeout = Duration(seconds: 10);

  final http.Client _http;
  final Future<void> Function(AuthSession updated)? onSessionRefreshed;
  final Map<String, AuthSession> _latestSessions = {};

  ApiClient({http.Client? httpClient, this.onSessionRefreshed})
      : _http = httpClient ?? http.Client();

  String _clean(String url) => SupabaseConfig.cleanUrl(url);

  bool isSupabase(String url) => SupabaseConfig.isSupabaseUrl(url);

  Duration _timeoutFor(String url, [Duration? override]) {
    if (override != null) return override;
    return isSupabase(url) ? cloudTimeout : defaultTimeout;
  }

  String _sessionKey(AuthSession s) => '${_clean(s.serverUrl)}|${s.userId}';

  /// Returns the most recently refreshed token pair for this session if rotated in memory.
  AuthSession effectiveSession(AuthSession session) {
    final cached = _latestSessions[_sessionKey(session)];
    if (cached != null && cached.accessToken.isNotEmpty) {
      return cached;
    }
    return session;
  }

  void rememberSession(AuthSession session) {
    _latestSessions[_sessionKey(session)] = session;
  }

  Map<String, String> _goHeaders(String? token, {bool json = true}) => {
        if (json) 'Content-Type': 'application/json',
        if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
      };

  Map<String, String> _sbHeaders(
    String? token, {
    bool json = true,
    Map<String, String>? extra,
  }) =>
      {
        'apikey': SupabaseConfig.publishableKey,
        if (json) 'Content-Type': 'application/json',
        if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
        ...?extra,
      };

  String _extractErrorMessage(String body, int statusCode) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map<String, dynamic>) {
        final msg = decoded['msg'] ??
            decoded['error_description'] ??
            decoded['message'] ??
            decoded['error'];
        if (msg is String && msg.isNotEmpty) return msg;
      }
    } catch (_) {}
    return 'HTTP $statusCode: $body';
  }

  static String _generateUuidV4() {
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
        '${hex.substring(16, 20)}-${hex.substring(20, 32)}';
  }

  Future<AuthSession> _refreshSupabaseSession(AuthSession session) async {
    final base = _clean(session.serverUrl);
    if (session.refreshToken.isEmpty) {
      throw Exception('Sessione scaduta: effettua nuovamente l\'accesso.');
    }
    final resp = await _http
        .post(
          Uri.parse('$base/auth/v1/token?grant_type=refresh_token'),
          headers: _sbHeaders(null),
          body: jsonEncode({'refresh_token': session.refreshToken}),
        )
        .timeout(cloudTimeout);
    if (resp.statusCode != 200) {
      throw Exception('Sessione scaduta (${resp.statusCode}): accedi di nuovo.');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final updated = session.copyWith(
      accessToken: data['access_token'] as String,
      refreshToken: (data['refresh_token'] as String?) ?? session.refreshToken,
    );
    rememberSession(updated);
    if (onSessionRefreshed != null) {
      await onSessionRefreshed!(updated);
    }
    return updated;
  }

  Future<http.Response> _sbAuthedRequest(
    AuthSession session,
    Future<http.Response> Function(AuthSession active) requestFn,
  ) async {
    var active = effectiveSession(session);
    var resp = await requestFn(active);
    final tokenExpired = resp.statusCode == 401 ||
        (resp.statusCode == 403 && resp.body.toLowerCase().contains('jwt'));
    if (tokenExpired && active.refreshToken.isNotEmpty) {
      try {
        active = await _refreshSupabaseSession(active);
        resp = await requestFn(active);
      } catch (_) {
        // Return original 401/403 response if refresh also fails
      }
    }
    return resp;
  }

  Future<AuthSession> register({
    required String serverUrl,
    required String email,
    required String password,
    required String deviceName,
    required String platform,
  }) async {
    final base = _clean(serverUrl);
    if (isSupabase(base)) {
      final resp = await _http
          .post(
            Uri.parse('$base/auth/v1/signup'),
            headers: _sbHeaders(null),
            body: jsonEncode({
              'email': email,
              'password': password,
              'data': {'device_name': deviceName, 'platform': platform},
            }),
          )
          .timeout(cloudTimeout);
      if (resp.statusCode != 200 && resp.statusCode != 201) {
        throw Exception('Registrazione fallita: ${_extractErrorMessage(resp.body, resp.statusCode)}');
      }
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final accessToken = data['access_token'] as String?;
      final refreshToken = data['refresh_token'] as String?;
      final user = (data['user'] as Map<String, dynamic>?) ?? data;
      if (accessToken == null || accessToken.isEmpty) {
        throw EmailConfirmationRequiredException(
          'Account creato! Apri la tua email ($email) e clicca il link di conferma, poi premi "Accedi".',
        );
      }
      final session = AuthSession(
        serverUrl: base,
        accessToken: accessToken,
        refreshToken: refreshToken ?? '',
        userId: user['id'] as String,
        email: (user['email'] as String?) ?? email,
        deviceId: _generateUuidV4(),
        deviceName: deviceName,
        platform: platform,
      );
      rememberSession(session);
      return session;
    }

    final resp = await _http
        .post(
          Uri.parse('$base/api/v1/auth/register'),
          headers: _goHeaders(null),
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
    if (isSupabase(base)) {
      final resp = await _http
          .post(
            Uri.parse('$base/auth/v1/token?grant_type=password'),
            headers: _sbHeaders(null),
            body: jsonEncode({'email': email, 'password': password}),
          )
          .timeout(cloudTimeout);
      if (resp.statusCode != 200) {
        throw Exception('Login fallito: ${_extractErrorMessage(resp.body, resp.statusCode)}');
      }
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final user = data['user'] as Map<String, dynamic>;
      final session = AuthSession(
        serverUrl: base,
        accessToken: data['access_token'] as String,
        refreshToken: (data['refresh_token'] as String?) ?? '',
        userId: user['id'] as String,
        email: (user['email'] as String?) ?? email,
        deviceId: _generateUuidV4(),
        deviceName: deviceName,
        platform: platform,
      );
      rememberSession(session);
      return session;
    }

    final resp = await _http
        .post(
          Uri.parse('$base/api/v1/auth/login'),
          headers: _goHeaders(null),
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
    if (isSupabase(base)) {
      final resp = await _http
          .post(
            Uri.parse('$base/functions/v1/qr-auth'),
            headers: _sbHeaders(null),
            body: jsonEncode({
              'action': 'init',
              'device_name': deviceName,
              'platform': platform,
            }),
          )
          .timeout(cloudTimeout);
      if (resp.statusCode != 201 && resp.statusCode != 200) {
        throw Exception('QR init fallito: ${_extractErrorMessage(resp.body, resp.statusCode)}');
      }
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      return QrInitResponse(
        sessionId: data['session_id'] as String,
        challenge: data['challenge'] as String,
        expiresAt: DateTime.parse(data['expires_at'] as String),
        qrPayload: data['qr_payload'] as String,
      );
    }

    final resp = await _http
        .post(
          Uri.parse('$base/api/v1/auth/qr/init'),
          headers: _goHeaders(null),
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

  /// Polls the Supabase `qr-auth` Edge Function until the phone approves the desktop login.
  Future<QrPollResult> pollQrAuth({
    required String serverUrl,
    required String sessionId,
    required String challenge,
  }) async {
    final base = _clean(serverUrl);
    final resp = await _http
        .post(
          Uri.parse('$base/functions/v1/qr-auth'),
          headers: _sbHeaders(null),
          body: jsonEncode({
            'action': 'poll',
            'session_id': sessionId,
            'challenge': challenge,
          }),
        )
        .timeout(cloudTimeout);

    if (resp.statusCode == 410) {
      return const QrPollResult(status: 'expired');
    }
    if (resp.statusCode != 200) {
      return const QrPollResult(status: 'pending');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final status = (data['status'] as String?) ?? 'pending';
    if (status == 'approved' && data['access_token'] != null) {
      final session = AuthSession.fromApiResponse(base, data);
      rememberSession(session);
      return QrPollResult(status: 'approved', session: session);
    }
    return QrPollResult(status: status);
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
    final base = _clean(session.serverUrl);
    if (isSupabase(base)) {
      final resp = await _sbAuthedRequest(
        session,
        (active) => _http
            .post(
              Uri.parse('$base/functions/v1/qr-auth'),
              headers: _sbHeaders(active.accessToken),
              body: jsonEncode({
                'action': 'approve',
                'session_id': sessionId,
                'challenge': challenge,
              }),
            )
            .timeout(cloudTimeout),
      );
      if (resp.statusCode != 200) {
        throw Exception('Approvazione QR fallita: ${_extractErrorMessage(resp.body, resp.statusCode)}');
      }
      return;
    }

    final resp = await _http
        .post(
          Uri.parse('$base/api/v1/auth/qr/approve'),
          headers: _goHeaders(session.accessToken),
          body: jsonEncode({'session_id': sessionId, 'challenge': challenge}),
        )
        .timeout(defaultTimeout);
    if (resp.statusCode != 200) {
      throw Exception('Approvazione QR fallita (${resp.statusCode}): ${resp.body}');
    }
  }

  Future<String?> _sbFindGameId(AuthSession session, String romSha256, Duration timeout) async {
    final base = _clean(session.serverUrl);
    final resp = await _sbAuthedRequest(
      session,
      (active) => _http
          .get(
            Uri.parse('$base/rest/v1/games?rom_sha256=eq.${Uri.encodeQueryComponent(romSha256)}&select=id&limit=1'),
            headers: _sbHeaders(active.accessToken, json: false),
          )
          .timeout(timeout),
    );
    if (resp.statusCode != 200) {
      throw Exception('Ricerca gioco fallita (${resp.statusCode}): ${resp.body}');
    }
    final list = jsonDecode(resp.body) as List<dynamic>;
    if (list.isEmpty) return null;
    return (list.first as Map<String, dynamic>)['id'] as String;
  }

  Future<BranchInfo> upsertGame({
    required AuthSession session,
    required String romSha256,
    required String gameCode,
    required String title,
  }) async {
    final base = _clean(session.serverUrl);
    if (isSupabase(base)) {
      final gameResp = await _sbAuthedRequest(
        session,
        (active) => _http
            .post(
              Uri.parse('$base/rest/v1/games?on_conflict=user_id,rom_sha256'),
              headers: _sbHeaders(
                active.accessToken,
                extra: {'Prefer': 'resolution=merge-duplicates,return=representation'},
              ),
              body: jsonEncode({
                'user_id': active.userId,
                'rom_sha256': romSha256,
                'game_code': gameCode,
                'title': title,
              }),
            )
            .timeout(cloudTimeout),
      );
      if (gameResp.statusCode != 200 && gameResp.statusCode != 201) {
        throw Exception('Upsert game fallito (${gameResp.statusCode}): ${gameResp.body}');
      }
      final gameRows = jsonDecode(gameResp.body) as List<dynamic>;
      final gameId = (gameRows.first as Map<String, dynamic>)['id'] as String;

      final branchResp = await _sbAuthedRequest(
        session,
        (active) => _http
            .post(
              Uri.parse('$base/rest/v1/branches?on_conflict=game_id,name'),
              headers: _sbHeaders(
                active.accessToken,
                extra: {'Prefer': 'resolution=merge-duplicates,return=representation'},
              ),
              body: jsonEncode({
                'user_id': active.userId,
                'game_id': gameId,
                'name': 'main',
              }),
            )
            .timeout(cloudTimeout),
      );
      if (branchResp.statusCode != 200 && branchResp.statusCode != 201) {
        throw Exception('Creazione branch main fallita (${branchResp.statusCode}): ${branchResp.body}');
      }
      final branchRows = jsonDecode(branchResp.body) as List<dynamic>;
      return BranchInfo.fromJson(branchRows.first as Map<String, dynamic>);
    }

    final resp = await _http
        .post(
          Uri.parse('$base/api/v1/games'),
          headers: _goHeaders(session.accessToken),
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
    Duration? timeout,
  }) async {
    final base = _clean(session.serverUrl);
    final effTimeout = _timeoutFor(base, timeout);
    if (isSupabase(base)) {
      final gameId = await _sbFindGameId(session, romSha256, effTimeout);
      if (gameId == null) return [];
      final resp = await _sbAuthedRequest(
        session,
        (active) => _http
            .get(
              Uri.parse('$base/rest/v1/branches?game_id=eq.$gameId&order=created_at.asc'),
              headers: _sbHeaders(active.accessToken, json: false),
            )
            .timeout(effTimeout),
      );
      if (resp.statusCode != 200) {
        throw Exception('Lista branch fallita (${resp.statusCode})');
      }
      final list = jsonDecode(resp.body) as List<dynamic>;
      return list.map((e) => BranchInfo.fromJson(e as Map<String, dynamic>)).toList();
    }

    final resp = await _http
        .get(
          Uri.parse('$base/api/v1/games/$romSha256/branches'),
          headers: _goHeaders(session.accessToken),
        )
        .timeout(effTimeout);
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
    final base = _clean(session.serverUrl);
    if (isSupabase(base)) {
      var gameId = await _sbFindGameId(session, romSha256, cloudTimeout);
      if (gameId == null) {
        final main = await upsertGame(
          session: session,
          romSha256: romSha256,
          gameCode: '',
          title: 'GBA Game',
        );
        gameId = main.gameId;
      }
      final resp = await _sbAuthedRequest(
        session,
        (active) => _http
            .post(
              Uri.parse('$base/rest/v1/branches'),
              headers: _sbHeaders(
                active.accessToken,
                extra: {'Prefer': 'return=representation'},
              ),
              body: jsonEncode({
                'user_id': active.userId,
                'game_id': gameId,
                'name': name,
                if (fromRevisionId != null && fromRevisionId.isNotEmpty)
                  'head_revision_id': fromRevisionId,
              }),
            )
            .timeout(cloudTimeout),
      );
      if (resp.statusCode != 201 && resp.statusCode != 200) {
        throw Exception('Creazione branch fallita: ${_extractErrorMessage(resp.body, resp.statusCode)}');
      }
      final rows = jsonDecode(resp.body) as List<dynamic>;
      return BranchInfo.fromJson(rows.first as Map<String, dynamic>);
    }

    final resp = await _http
        .post(
          Uri.parse('$base/api/v1/games/$romSha256/branches'),
          headers: _goHeaders(session.accessToken),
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
    final base = _clean(session.serverUrl);
    if (isSupabase(base)) {
      final resp = await _sbAuthedRequest(
        session,
        (active) => _http
            .get(
              Uri.parse(
                '$base/rest/v1/save_revisions?branch_id=eq.$branchId&order=created_at.desc&limit=50',
              ),
              headers: _sbHeaders(active.accessToken, json: false),
            )
            .timeout(cloudTimeout),
      );
      if (resp.statusCode != 200) {
        throw Exception('Lista revisioni fallita (${resp.statusCode})');
      }
      final list = jsonDecode(resp.body) as List<dynamic>;
      return list.map((e) => SaveRevisionInfo.fromJson(e as Map<String, dynamic>)).toList();
    }

    final resp = await _http
        .get(
          Uri.parse('$base/api/v1/games/$romSha256/branches/$branchId/revisions'),
          headers: _goHeaders(session.accessToken),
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
    final base = _clean(session.serverUrl);
    if (isSupabase(base)) {
      final active = effectiveSession(session);
      final savSha256 = sha256.convert(savBytes).toString();
      final shortRom = romSha256.length >= 12 ? romSha256.substring(0, 12) : romSha256;
      final blobId = _generateUuidV4();
      final savKey = '${active.userId}/$shortRom/$blobId.sav';
      String shotKey = '';

      // 0. Verify target branch exists BEFORE uploading blobs to Storage (avoids orphan files on server switch)
      final branchCheck = await _sbAuthedRequest(
        active,
        (s) => _http
            .get(
              Uri.parse('$base/rest/v1/branches?id=eq.$branchId&select=id&limit=1'),
              headers: _sbHeaders(s.accessToken, json: false),
            )
            .timeout(cloudTimeout),
      );
      if (branchCheck.statusCode == 200) {
        final rows = jsonDecode(branchCheck.body) as List<dynamic>;
        if (rows.isEmpty) {
          throw BranchNotFoundException(branchId);
        }
      }

      // 1. Upload .sav blob to private Supabase Storage bucket "saves"
      final savUpload = await _sbAuthedRequest(
        active,
        (s) => _http
            .post(
              Uri.parse('$base/storage/v1/object/saves/$savKey'),
              headers: _sbHeaders(
                s.accessToken,
                json: false,
                extra: {
                  'Content-Type': 'application/octet-stream',
                  'x-upsert': 'true',
                },
              ),
              body: savBytes,
            )
            .timeout(cloudTimeout),
      );
      if (savUpload.statusCode != 200 && savUpload.statusCode != 201) {
        throw Exception('Upload .sav fallito (${savUpload.statusCode}): ${savUpload.body}');
      }

      // 2. Upload optional screenshot thumbnail
      if (screenshotPng != null && screenshotPng.isNotEmpty) {
        shotKey = '${active.userId}/$shortRom/$blobId.png';
        final shotUpload = await _sbAuthedRequest(
          active,
          (s) => _http
              .post(
                Uri.parse('$base/storage/v1/object/saves/$shotKey'),
                headers: _sbHeaders(
                  s.accessToken,
                  json: false,
                  extra: {
                    'Content-Type': 'image/png',
                    'x-upsert': 'true',
                  },
                ),
                body: screenshotPng,
              )
              .timeout(cloudTimeout),
        );
        if (shotUpload.statusCode != 200 && shotUpload.statusCode != 201) {
          shotKey = '';
        }
      }

      // 3. Atomic optimistic-concurrency commit via push_save_revision RPC
      final rpcResp = await _sbAuthedRequest(
        active,
        (s) => _http
            .post(
              Uri.parse('$base/rest/v1/rpc/push_save_revision'),
              headers: _sbHeaders(s.accessToken),
              body: jsonEncode({
                'p_branch_id': branchId,
                'p_expected_head':
                    (expectedHeadRevisionId != null && expectedHeadRevisionId.isNotEmpty)
                        ? expectedHeadRevisionId
                        : null,
                'p_device_id': s.deviceId,
                'p_sav_sha256': savSha256,
                'p_sav_size_bytes': savBytes.length,
                'p_sav_blob_key': savKey,
                'p_screenshot_blob_key': shotKey,
                'p_playtime_delta_sec': playtimeDeltaSec,
                'p_note': note,
              }),
            )
            .timeout(cloudTimeout),
      );
      if (rpcResp.statusCode != 200) {
        if (rpcResp.body.toLowerCase().contains('branch not found')) {
          throw BranchNotFoundException(branchId);
        }
        throw Exception('Push salvataggio fallito (${rpcResp.statusCode}): ${rpcResp.body}');
      }
      final body = jsonDecode(rpcResp.body) as Map<String, dynamic>;
      if (body['conflict'] == true) {
        final rawRemote = body['remote_head'] as Map<String, dynamic>?;
        throw RevisionConflictException(
          rawRemote != null ? SaveRevisionInfo.fromJson(rawRemote) : null,
        );
      }
      return SaveRevisionInfo.fromJson(body['revision'] as Map<String, dynamic>);
    }

    final uri = Uri.parse(
      '$base/api/v1/games/$romSha256/branches/$branchId/revisions',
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
    if (resp.statusCode == 404) {
      throw BranchNotFoundException(branchId);
    }
    if (resp.statusCode != 201) {
      throw Exception('Push salvataggio fallito (${resp.statusCode}): ${resp.body}');
    }
    final body = jsonDecode(resp.body) as Map<String, dynamic>;
    return SaveRevisionInfo.fromJson(body['revision'] as Map<String, dynamic>);
  }

  Future<Uint8List> downloadSav(AuthSession session, String revisionId) async {
    final base = _clean(session.serverUrl);
    if (isSupabase(base)) {
      final metaResp = await _sbAuthedRequest(
        session,
        (active) => _http
            .get(
              Uri.parse('$base/rest/v1/save_revisions?id=eq.$revisionId&select=sav_blob_key&limit=1'),
              headers: _sbHeaders(active.accessToken, json: false),
            )
            .timeout(cloudTimeout),
      );
      if (metaResp.statusCode != 200) {
        throw Exception('Metadati revisione non trovati (${metaResp.statusCode})');
      }
      final rows = jsonDecode(metaResp.body) as List<dynamic>;
      if (rows.isEmpty) {
        throw Exception('Revisione $revisionId non trovata.');
      }
      final blobKey = (rows.first as Map<String, dynamic>)['sav_blob_key'] as String;
      final blobResp = await _sbAuthedRequest(
        session,
        (active) => _http
            .get(
              Uri.parse('$base/storage/v1/object/authenticated/saves/$blobKey'),
              headers: _sbHeaders(active.accessToken, json: false),
            )
            .timeout(cloudTimeout),
      );
      if (blobResp.statusCode != 200) {
        throw Exception('Download .sav fallito (${blobResp.statusCode})');
      }
      return blobResp.bodyBytes;
    }

    final resp = await _http
        .get(
          Uri.parse('$base/api/v1/revisions/$revisionId/sav'),
          headers: _goHeaders(session.accessToken, json: false),
        )
        .timeout(defaultTimeout);
    if (resp.statusCode != 200) {
      throw Exception('Download .sav fallito (${resp.statusCode})');
    }
    return resp.bodyBytes;
  }

  Future<Uint8List?> downloadScreenshot(AuthSession session, String revisionId) async {
    final base = _clean(session.serverUrl);
    if (isSupabase(base)) {
      final metaResp = await _sbAuthedRequest(
        session,
        (active) => _http
            .get(
              Uri.parse(
                '$base/rest/v1/save_revisions?id=eq.$revisionId&select=screenshot_blob_key&limit=1',
              ),
              headers: _sbHeaders(active.accessToken, json: false),
            )
            .timeout(cloudTimeout),
      );
      if (metaResp.statusCode != 200) return null;
      final rows = jsonDecode(metaResp.body) as List<dynamic>;
      if (rows.isEmpty) return null;
      final blobKey = ((rows.first as Map<String, dynamic>)['screenshot_blob_key'] as String?) ?? '';
      if (blobKey.isEmpty) return null;
      final blobResp = await _sbAuthedRequest(
        session,
        (active) => _http
            .get(
              Uri.parse('$base/storage/v1/object/authenticated/saves/$blobKey'),
              headers: _sbHeaders(active.accessToken, json: false),
            )
            .timeout(cloudTimeout),
      );
      if (blobResp.statusCode != 200) return null;
      return blobResp.bodyBytes;
    }

    final resp = await _http
        .get(
          Uri.parse('$base/api/v1/revisions/$revisionId/screenshot'),
          headers: _goHeaders(session.accessToken, json: false),
        )
        .timeout(defaultTimeout);
    if (resp.statusCode != 200) return null;
    return resp.bodyBytes;
  }

  // --- Supabase Presence & Handoff REST helpers (used by PresenceService) ---

  Future<List<Map<String, dynamic>>> supabaseListActiveSessions(AuthSession session) async {
    final base = _clean(session.serverUrl);
    final cutoff = DateTime.now().toUtc().subtract(const Duration(seconds: 45)).toIso8601String();
    final resp = await _sbAuthedRequest(
      session,
      (active) => _http
          .get(
            Uri.parse(
              '$base/rest/v1/active_sessions?user_id=eq.${active.userId}&updated_at=gt.${Uri.encodeQueryComponent(cutoff)}',
            ),
            headers: _sbHeaders(active.accessToken, json: false),
          )
          .timeout(cloudTimeout),
    );
    if (resp.statusCode != 200) return [];
    final decoded = jsonDecode(resp.body) as List<dynamic>;
    return decoded.cast<Map<String, dynamic>>();
  }

  Future<void> supabaseUpsertActiveSession(
    AuthSession session, {
    required String status,
    String romSha256 = '',
    String gameTitle = '',
    String branchId = '',
  }) async {
    final base = _clean(session.serverUrl);
    await _sbAuthedRequest(
      session,
      (active) => _http
          .post(
            Uri.parse('$base/rest/v1/active_sessions?on_conflict=user_id,device_id'),
            headers: _sbHeaders(
              active.accessToken,
              extra: {'Prefer': 'resolution=merge-duplicates'},
            ),
            body: jsonEncode({
              'user_id': active.userId,
              'device_id': active.deviceId,
              'platform': active.platform,
              'rom_sha256': romSha256,
              'game_title': gameTitle,
              'branch_id': branchId,
              'status': status,
              'updated_at': DateTime.now().toUtc().toIso8601String(),
            }),
          )
          .timeout(cloudTimeout),
    );
  }

  Future<void> supabaseSendHandoffPayload(
    AuthSession session, {
    required String targetDeviceId,
    required Map<String, dynamic>? payload,
  }) async {
    final base = _clean(session.serverUrl);
    await _sbAuthedRequest(
      session,
      (active) => _http
          .patch(
            Uri.parse(
              '$base/rest/v1/active_sessions?user_id=eq.${active.userId}&device_id=eq.${Uri.encodeQueryComponent(targetDeviceId)}',
            ),
            headers: _sbHeaders(active.accessToken),
            body: jsonEncode({
              'handoff_payload': payload,
              'updated_at': DateTime.now().toUtc().toIso8601String(),
            }),
          )
          .timeout(cloudTimeout),
    );
  }

  /// Permanently deletes the user's cloud account, DB rows, and Storage blobs (Supabase Cloud mode).
  Future<void> deleteAccount(AuthSession session) async {
    final base = _clean(session.serverUrl);
    if (!isSupabase(base)) {
      throw Exception('L\'eliminazione account automatica è supportata sulla modalità Cloud (Supabase).');
    }
    final resp = await _sbAuthedRequest(
      session,
      (active) => _http
          .post(
            Uri.parse('$base/functions/v1/delete-account'),
            headers: _sbHeaders(active.accessToken),
            body: '{}',
          )
          .timeout(const Duration(seconds: 20)),
    );
    if (resp.statusCode != 200) {
      throw Exception('Eliminazione account fallita: ${_extractErrorMessage(resp.body, resp.statusCode)}');
    }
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
