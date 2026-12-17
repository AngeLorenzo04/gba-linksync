import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';

import '../config/supabase_config.dart';
import '../data/local_store.dart';
import '../emulator/mgba_ffi.dart';
import '../models/models.dart';

/// Bidirectional BYOS (Bring Your Own Storage) ROM Sync backed by the user's own
/// Google Drive `appDataFolder` (15 GB free per user, zero ROMs on central servers).
class GoogleDriveRomService {
  static const String googleClientId =
      '172993863577-ba2bjc1tgn0v1kk0spgup0sv8md5194m.apps.googleusercontent.com';
  static const String driveScope = 'https://www.googleapis.com/auth/drive.appdata';
  static const String loginAndDriveScope =
      'openid email profile https://www.googleapis.com/auth/drive.appdata';

  final LocalStore localStore;
  final http.Client _http;
  GoogleDriveSession? _session;

  GoogleDriveRomService({required this.localStore, http.Client? httpClient})
      : _http = httpClient ?? http.Client();

  GoogleDriveSession? get currentSession => _session;
  bool get isConnected => _session != null && _session!.refreshToken.isNotEmpty;

  Future<GoogleDriveSession?> init() async {
    _session = await localStore.loadDriveSession();
    return _session;
  }

  Future<void> disconnect() async {
    _session = null;
    await localStore.saveDriveSession(null);
  }

  static String _randomBase64Url(int byteLen) {
    final rng = Random.secure();
    final bytes = List<int>.generate(byteLen, (_) => rng.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  static String _sha256Base64Url(String input) {
    final digest = sha256.convert(utf8.encode(input));
    return base64UrlEncode(digest.bytes).replaceAll('=', '');
  }

  String get _platformName => Platform.isAndroid
      ? 'android'
      : (Platform.isWindows ? 'windows' : (Platform.isLinux ? 'linux' : 'other'));

  /// Runs OAuth 2.0 PKCE loopback flow using the system browser (Linux, Windows, Android)
  /// to connect Google Drive ROM Sync only.
  Future<GoogleDriveSession> connectWithGoogle() async {
    final result = await _runGoogleOAuthFlow(
      scope: driveScope,
      action: 'exchange',
    );
    return result.driveSession;
  }

  /// Signs into GBA LinkSync Cloud (Supabase) with Google AND automatically connects
  /// Google Drive ROM Sync (`drive.appdata`) in a single OAuth flow.
  Future<({AuthSession authSession, GoogleDriveSession driveSession})> signInWithGoogleAndDrive({
    required String deviceName,
    required String platform,
  }) async {
    final result = await _runGoogleOAuthFlow(
      scope: loginAndDriveScope,
      action: 'exchange_and_login',
      deviceName: deviceName,
      platform: platform,
    );
    if (result.authSession == null) {
      throw Exception('Sessione Cloud non ricevuta da Google Login.');
    }
    return (authSession: result.authSession!, driveSession: result.driveSession);
  }

  Future<({AuthSession? authSession, GoogleDriveSession driveSession})> _runGoogleOAuthFlow({
    required String scope,
    required String action,
    String? deviceName,
    String? platform,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final port = server.port;
    final redirectUri = 'http://127.0.0.1:$port/callback';

    final state = _randomBase64Url(16);
    final codeVerifier = _randomBase64Url(48);
    final codeChallenge = _sha256Base64Url(codeVerifier);

    final authUri = Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
      'client_id': googleClientId,
      'redirect_uri': redirectUri,
      'response_type': 'code',
      'scope': scope,
      'access_type': 'offline',
      'prompt': 'consent',
      'state': state,
      'code_challenge': codeChallenge,
      'code_challenge_method': 'S256',
    });

    final codeCompleter = Completer<String>();
    final sub = server.listen((HttpRequest req) async {
      if (req.uri.path != '/callback') {
        req.response
          ..statusCode = HttpStatus.notFound
          ..write('Not found');
        await req.response.close();
        return;
      }

      final returnedState = req.uri.queryParameters['state'];
      final error = req.uri.queryParameters['error'];
      final code = req.uri.queryParameters['code'];

      req.response.headers.contentType = ContentType.html;
      if (error != null) {
        req.response.write(_callbackHtml(
          ok: false,
          title: 'Accesso annullato',
          subtitle: 'Puoi chiudere questa scheda e tornare su GBA LinkSync ($error).',
        ));
        await req.response.close();
        if (!codeCompleter.isCompleted) {
          codeCompleter.completeError(Exception('Google OAuth annullato: $error'));
        }
        return;
      }

      if (code == null || code.isEmpty || returnedState != state) {
        req.response.write(_callbackHtml(
          ok: false,
          title: 'Risposta non valida',
          subtitle: 'Riprova da GBA LinkSync.',
        ));
        await req.response.close();
        if (!codeCompleter.isCompleted) {
          codeCompleter.completeError(Exception('Stato OAuth non valido.'));
        }
        return;
      }

      req.response.write(_callbackHtml(
        ok: true,
        title: action == 'exchange_and_login'
            ? 'Accesso completato + Drive collegato!'
            : 'Google Drive collegato!',
        subtitle: 'Puoi chiudere questa finestra e tornare su GBA LinkSync.',
      ));
      await req.response.close();
      if (!codeCompleter.isCompleted) {
        codeCompleter.complete(code);
      }
    });

    try {
      final launched = await launchUrl(authUri, mode: LaunchMode.externalApplication);
      if (!launched) {
        throw Exception('Impossibile aprire il browser per l\'accesso Google.');
      }

      final code = await codeCompleter.future.timeout(
        const Duration(minutes: 3),
        onTimeout: () => throw TimeoutException('Accesso Google scaduto (timeout 3 minuti).'),
      );

      final resp = await _http
          .post(
            Uri.parse('${SupabaseConfig.defaultUrl}/functions/v1/gdrive-oauth'),
            headers: {
              'apikey': SupabaseConfig.publishableKey,
              'Content-Type': 'application/json',
            },
            body: jsonEncode({
              'action': action,
              'code': code,
              'code_verifier': codeVerifier,
              'redirect_uri': redirectUri,
              if (deviceName != null) 'device_name': deviceName,
              if (platform != null) 'platform': platform,
            }),
          )
          .timeout(const Duration(seconds: 25));

      if (resp.statusCode != 200) {
        throw Exception('Scambio token Google fallito (${resp.statusCode}): ${resp.body}');
      }

      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final driveMap = action == 'exchange_and_login'
          ? (data['drive'] as Map<String, dynamic>)
          : data;
      final expiresIn = (driveMap['expires_in'] as num?)?.toInt() ?? 3500;
      final driveSession = GoogleDriveSession(
        accessToken: driveMap['access_token'] as String,
        refreshToken: (driveMap['refresh_token'] as String?) ?? '',
        expiresAt: DateTime.now().toUtc().add(Duration(seconds: expiresIn)),
        email: (driveMap['email'] as String?) ?? '',
        displayName: (driveMap['display_name'] as String?) ?? '',
      );
      _session = driveSession;
      await localStore.saveDriveSession(driveSession);

      AuthSession? authSession;
      if (action == 'exchange_and_login' && data['supabase'] is Map<String, dynamic>) {
        authSession = AuthSession.fromApiResponse(
          SupabaseConfig.defaultUrl,
          data['supabase'] as Map<String, dynamic>,
        );
      }
      return (authSession: authSession, driveSession: driveSession);
    } finally {
      await sub.cancel();
      await server.close(force: true);
    }
  }

  Future<String> _validAccessToken() async {
    var s = _session ?? await localStore.loadDriveSession();
    if (s == null) {
      throw Exception('Google Drive non collegato.');
    }
    if (!s.isExpiredOrNear && s.accessToken.isNotEmpty) {
      return s.accessToken;
    }
    if (s.refreshToken.isEmpty) {
      throw Exception('Sessione Google Drive scaduta: ricollega il tuo account.');
    }

    final resp = await _http
        .post(
          Uri.parse('${SupabaseConfig.defaultUrl}/functions/v1/gdrive-oauth'),
          headers: {
            'apikey': SupabaseConfig.publishableKey,
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'action': 'refresh',
            'refresh_token': s.refreshToken,
          }),
        )
        .timeout(const Duration(seconds: 15));

    if (resp.statusCode != 200) {
      throw Exception('Rinnovo token Google Drive fallito (${resp.statusCode}). Ricollega Drive.');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final expiresIn = (data['expires_in'] as num?)?.toInt() ?? 3500;
    s = s.copyWith(
      accessToken: data['access_token'] as String,
      expiresAt: DateTime.now().toUtc().add(Duration(seconds: expiresIn)),
    );
    _session = s;
    await localStore.saveDriveSession(s);
    return s.accessToken;
  }

  /// Lists all compressed GBA ROMs stored in the user's private Google Drive `appDataFolder`.
  Future<List<CloudRomEntry>> listCloudRoms() async {
    final token = await _validAccessToken();
    final uri = Uri.https('www.googleapis.com', '/drive/v3/files', {
      'spaces': 'appDataFolder',
      'q': "trashed = false and name contains '.gba.gz'",
      'fields': 'files(id,name,size,modifiedTime,appProperties)',
      'orderBy': 'modifiedTime desc',
      'pageSize': '100',
    });

    final resp = await _http
        .get(uri, headers: {'Authorization': 'Bearer $token'})
        .timeout(const Duration(seconds: 15));
    if (resp.statusCode != 200) {
      throw Exception('Impossibile leggere ROM da Google Drive (${resp.statusCode}): ${resp.body}');
    }

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final files = (data['files'] as List<dynamic>?) ?? [];
    final out = <CloudRomEntry>[];
    for (final raw in files) {
      final f = raw as Map<String, dynamic>;
      final props = (f['appProperties'] as Map<String, dynamic>?) ?? {};
      final sha = (props['rom_sha256'] as String?) ?? '';
      if (sha.length != 64) continue;
      out.add(CloudRomEntry(
        fileId: f['id'] as String,
        romSha256: sha,
        title: (props['title'] as String?) ?? (f['name'] as String? ?? 'GBA ROM'),
        gameCode: (props['game_code'] as String?) ?? '',
        compressedBytes: int.tryParse((f['size'] ?? '0').toString()) ?? 0,
        originalBytes: int.tryParse((props['orig_size'] ?? '0').toString()) ?? 0,
        sourcePlatform: (props['source_platform'] as String?) ?? 'other',
        modifiedTime: DateTime.tryParse((f['modifiedTime'] as String?) ?? '') ?? DateTime.now().toUtc(),
      ));
    }
    return out;
  }

  /// Compresses [rom] to `.gba.gz` on a background Isolate and uploads it to the user's
  /// Google Drive `appDataFolder` via resumable upload with progress callbacks.
  Future<CloudRomEntry> uploadRom(
    LocalRomEntry rom, {
    void Function(double progress)? onProgress,
  }) async {
    final file = File(rom.romPath);
    if (!await file.exists()) {
      throw Exception('File ROM locale non trovato: ${rom.romPath}');
    }

    final token = await _validAccessToken();
    onProgress?.call(0.05);

    // Check if already uploaded (idempotent by rom_sha256)
    final existing = await listCloudRoms();
    for (final item in existing) {
      if (item.romSha256 == rom.romSha256) {
        onProgress?.call(1.0);
        return item;
      }
    }

    final rawBytes = await file.readAsBytes();
    // Level 4 on Android cuts compression CPU time ~55% with <2% size difference on 16-32 MB ROMs
    final compLevel = Platform.isAndroid ? 4 : 6;
    final compressed = await Isolate.run(
      () => Uint8List.fromList(GZipCodec(level: compLevel).encode(rawBytes)),
    );
    onProgress?.call(0.20);

    // 1. Initiate Google Drive Resumable Upload session
    final metaBody = jsonEncode({
      'name': '${rom.romSha256}.gba.gz',
      'parents': ['appDataFolder'],
      'appProperties': {
        'rom_sha256': rom.romSha256,
        'title': rom.title,
        'game_code': rom.gameCode,
        'orig_size': rawBytes.length.toString(),
        'source_platform': _platformName,
      },
    });

    final initResp = await _http
        .post(
          Uri.parse('https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&fields=id,name,size,modifiedTime,appProperties'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json; charset=UTF-8',
            'X-Upload-Content-Type': 'application/gzip',
            'X-Upload-Content-Length': compressed.length.toString(),
          },
          body: metaBody,
        )
        .timeout(const Duration(seconds: 20));

    if (initResp.statusCode != 200 && initResp.statusCode != 201) {
      throw Exception('Inizio upload Google Drive fallito (${initResp.statusCode}): ${initResp.body}');
    }
    final uploadUrl = initResp.headers['location'];
    if (uploadUrl == null || uploadUrl.isEmpty) {
      throw Exception('Google Drive non ha restituito URL di upload.');
    }

    // 2. Upload in 1 MB chunks (multiple of 256 KB as required by Google Resumable Upload)
    const chunkSize = 1024 * 1024;
    final total = compressed.length;
    int offset = 0;
    http.Response? finalResp;

    while (offset < total) {
      final end = (offset + chunkSize < total) ? offset + chunkSize : total;
      final chunk = Uint8List.sublistView(compressed, offset, end);
      final chunkResp = await _http
          .put(
            Uri.parse(uploadUrl),
            headers: {
              'Content-Type': 'application/gzip',
              'Content-Range': 'bytes $offset-${end - 1}/$total',
            },
            body: chunk,
          )
          .timeout(const Duration(seconds: 45));

      if (chunkResp.statusCode == 308) {
        offset = end;
        onProgress?.call(0.20 + 0.78 * (offset / total));
      } else if (chunkResp.statusCode == 200 || chunkResp.statusCode == 201) {
        offset = total;
        finalResp = chunkResp;
        onProgress?.call(1.0);
      } else {
        throw Exception('Errore upload chunk Drive (${chunkResp.statusCode}): ${chunkResp.body}');
      }
    }

    if (finalResp == null) {
      throw Exception('Upload completato senza risposta finale da Drive.');
    }
    final f = jsonDecode(finalResp.body) as Map<String, dynamic>;
    return CloudRomEntry(
      fileId: f['id'] as String,
      romSha256: rom.romSha256,
      title: rom.title,
      gameCode: rom.gameCode,
      compressedBytes: compressed.length,
      originalBytes: rawBytes.length,
      sourcePlatform: _platformName,
      modifiedTime: DateTime.tryParse((f['modifiedTime'] as String?) ?? '') ?? DateTime.now().toUtc(),
    );
  }

  /// Downloads [cloudRom] from Google Drive `appDataFolder`, decompresses in a background Isolate,
  /// verifies SHA-256 integrity, and stores it atomically inside `LocalStore.romFileFor`.
  Future<File> downloadRom(
    CloudRomEntry cloudRom, {
    void Function(double progress)? onProgress,
  }) async {
    final token = await _validAccessToken();
    final req = http.Request(
      'GET',
      Uri.parse('https://www.googleapis.com/drive/v3/files/${cloudRom.fileId}?alt=media'),
    )..headers['Authorization'] = 'Bearer $token';

    final streamed = await _http.send(req).timeout(const Duration(seconds: 30));
    if (streamed.statusCode != 200) {
      throw Exception('Download ROM da Google Drive fallito (${streamed.statusCode}).');
    }

    final expectedTotal = streamed.contentLength ?? cloudRom.compressedBytes;
    final builder = BytesBuilder(copy: false);
    int received = 0;

    await for (final chunk in streamed.stream) {
      builder.add(chunk);
      received += chunk.length;
      if (expectedTotal > 0) {
        onProgress?.call((0.80 * (received / expectedTotal)).clamp(0.02, 0.80));
      }
    }

    final gzBytes = builder.takeBytes();
    onProgress?.call(0.85);

    final decompressed = await Isolate.run(() => Uint8List.fromList(gzip.decode(gzBytes)));
    onProgress?.call(0.93);

    final actualSha = await Isolate.run(() => sha256.convert(decompressed).toString());
    if (actualSha != cloudRom.romSha256) {
      throw Exception('Verifica integrità SHA-256 fallita sulla ROM scaricata.');
    }

    final target = localStore.romFileFor(cloudRom.romSha256);
    await writeBytesAtomically(target, decompressed);
    onProgress?.call(1.0);
    return target;
  }

  /// Removes a ROM backup from the user's Google Drive `appDataFolder` to free Drive space.
  Future<void> deleteCloudRom(String fileId) async {
    final token = await _validAccessToken();
    final resp = await _http
        .delete(
          Uri.parse('https://www.googleapis.com/drive/v3/files/$fileId'),
          headers: {'Authorization': 'Bearer $token'},
        )
        .timeout(const Duration(seconds: 15));
    if (resp.statusCode != 204 && resp.statusCode != 200 && resp.statusCode != 404) {
      throw Exception('Eliminazione da Drive fallita (${resp.statusCode}).');
    }
  }

  static String _callbackHtml({
    required bool ok,
    required String title,
    required String subtitle,
  }) {
    final color = ok ? '#2dd4bf' : '#f87171';
    return '''<!doctype html>
<html lang="it"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>$title — GBA LinkSync</title>
<style>
  body { margin:0; font-family:system-ui,sans-serif; background:#0b0f14; color:#f1f5f9;
         display:flex; align-items:center; justify-content:center; min-height:100vh; }
  .card { background:#131a23; border:1px solid #1e293b; border-radius:18px; padding:32px;
          max-width:420px; text-align:center; box-shadow:0 20px 50px rgba(0,0,0,.45); }
  h1 { color:$color; font-size:22px; margin:0 0 10px; }
  p { color:#94a3b8; font-size:14px; line-height:1.5; margin:0; }
</style></head>
<body><div class="card"><h1>$title</h1><p>$subtitle</p></div></body></html>''';
  }
}
