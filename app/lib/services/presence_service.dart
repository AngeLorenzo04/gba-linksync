import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

import '../config/supabase_config.dart';
import '../models/models.dart';
import 'api_client.dart';

/// Manages live "Continua qui" discovery and handoff signaling:
/// - On Supabase Cloud: polls & upserts `public.active_sessions` via ApiClient (resilient on 4G/Wi-Fi).
/// - On self-hosted Go server: uses the `/ws/presence` WebSocket.
class PresenceService {
  final ApiClient? api;

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _sub;

  // Supabase polling state
  AuthSession? _sbSession;
  Timer? _sbPollTimer;
  bool _sbPolling = false;
  int _sbTickCount = 0;
  String? _lastHandoffId;
  ({String romSha256, String gameTitle, String branchId})? _currentPlaying;

  final _activeSessionsCtrl = StreamController<List<RemoteActiveSession>>.broadcast();
  final _handoffRequestCtrl = StreamController<HandoffRequestEvent>.broadcast();
  final _handoffReadyCtrl = StreamController<HandoffReadyEvent>.broadcast();

  final Map<String, RemoteActiveSession> _remoteSessions = {};

  PresenceService({this.api});

  Stream<List<RemoteActiveSession>> get activeSessionsStream => _activeSessionsCtrl.stream;
  Stream<HandoffRequestEvent> get handoffRequests => _handoffRequestCtrl.stream;
  Stream<HandoffReadyEvent> get handoffReady => _handoffReadyCtrl.stream;
  List<RemoteActiveSession> get currentSessions => _remoteSessions.values.toList();

  void connect(AuthSession session) {
    disconnect();
    if (SupabaseConfig.isSupabaseUrl(session.serverUrl) && api != null) {
      _sbSession = session;
      _sbTickCount = 0;
      // Register this device immediately as idle so remote devices can deliver handoff replies
      unawaited(_sbHeartbeat());
      _sbPollTimer = Timer.periodic(const Duration(seconds: 3), (_) => _sbPoll());
      unawaited(_sbPoll());
      return;
    }

    final base = session.serverUrl;
    final wsBase = base.startsWith('https://')
        ? 'wss://${base.substring(8)}'
        : base.startsWith('http://')
            ? 'ws://${base.substring(7)}'
            : 'ws://$base';
    final uri = Uri.parse(
      '$wsBase/ws/presence?token=${Uri.encodeQueryComponent(session.accessToken)}',
    );

    _channel = WebSocketChannel.connect(uri);
    _sub = _channel!.stream.listen(
      (event) => _handleMessage(event),
      onError: (_) {},
      onDone: () {},
    );
  }

  Future<void> _sbHeartbeat() async {
    final s = _sbSession;
    final client = api;
    if (s == null || client == null) return;
    try {
      final playing = _currentPlaying;
      await client.supabaseUpsertActiveSession(
        s,
        status: playing != null ? 'playing' : 'idle',
        romSha256: playing?.romSha256 ?? '',
        gameTitle: playing?.gameTitle ?? '',
        branchId: playing?.branchId ?? '',
      );
    } catch (_) {}
  }

  Future<void> _sbPoll() async {
    final s = _sbSession;
    final client = api;
    if (s == null || client == null || _sbPolling) return;
    _sbPolling = true;
    try {
      _sbTickCount++;
      // Refresh our heartbeat every ~15 seconds so active_sessions stays fresh
      if (_sbTickCount % 5 == 0) {
        await _sbHeartbeat();
      }
      final rows = await client.supabaseListActiveSessions(s);
      final updated = <String, RemoteActiveSession>{};

      for (final row in rows) {
        final devId = (row['device_id'] as String?) ?? '';
        if (devId == s.deviceId) {
          final rawHandoff = row['handoff_payload'];
          if (rawHandoff is Map<String, dynamic>) {
            final hid = (rawHandoff['id'] as String?) ?? '';
            if (hid.isNotEmpty && hid != _lastHandoffId) {
              _lastHandoffId = hid;
              _dispatchHandoffMap(rawHandoff);
              unawaited(client.supabaseSendHandoffPayload(
                s,
                targetDeviceId: s.deviceId,
                payload: null,
              ));
            }
          }
          continue;
        }
        if ((row['status'] as String?) == 'playing' &&
            ((row['rom_sha256'] as String?)?.isNotEmpty ?? false)) {
          final remote = RemoteActiveSession.fromJson(row);
          updated[remote.deviceId] = remote;
        }
      }

      if (_sessionsChanged(updated)) {
        _remoteSessions
          ..clear()
          ..addAll(updated);
        _activeSessionsCtrl.add(currentSessions);
      }
    } catch (_) {
      // Offline / transient network issue: ignore silently
    } finally {
      _sbPolling = false;
    }
  }

  bool _sessionsChanged(Map<String, RemoteActiveSession> next) {
    if (next.length != _remoteSessions.length) return true;
    for (final entry in next.entries) {
      final prev = _remoteSessions[entry.key];
      if (prev == null ||
          prev.romSha256 != entry.value.romSha256 ||
          prev.branchId != entry.value.branchId) {
        return true;
      }
    }
    return false;
  }

  void _dispatchHandoffMap(Map<String, dynamic> msg) {
    final type = msg['type'] as String?;
    if (type == 'handoff_request') {
      final ips = ((msg['pc_lan_ips'] as List<dynamic>?) ?? []).map((e) => e.toString()).toList();
      _handoffRequestCtrl.add(HandoffRequestEvent(
        fromDeviceId: (msg['from_device_id'] as String?) ?? '',
        pcLanIps: ips,
        udpPort: (msg['udp_port'] as num?)?.toInt() ?? 0,
        udpSessionToken: (msg['udp_session_token'] as num?)?.toInt() ?? 0,
      ));
    } else if (type == 'handoff_ready') {
      _handoffReadyCtrl.add(HandoffReadyEvent(
        fromDeviceId: (msg['from_device_id'] as String?) ?? '',
        revisionId: (msg['revision_id'] as String?) ?? '',
        romSha256: (msg['rom_sha256'] as String?) ?? '',
        branchId: (msg['branch_id'] as String?) ?? '',
      ));
    }
  }

  void announcePlaying({
    required String romSha256,
    required String gameTitle,
    required String branchId,
  }) {
    _currentPlaying = (romSha256: romSha256, gameTitle: gameTitle, branchId: branchId);
    if (_sbSession != null && api != null) {
      unawaited(_sbHeartbeat());
      return;
    }
    _send({
      'type': 'session_active',
      'rom_sha256': romSha256,
      'game_title': gameTitle,
      'branch_id': branchId,
    });
  }

  void announceIdle() {
    _currentPlaying = null;
    if (_sbSession != null && api != null) {
      unawaited(_sbHeartbeat());
      return;
    }
    _send({'type': 'session_idle'});
  }

  void requestHandoff({
    required String targetDeviceId,
    required List<String> pcLanIps,
    required int udpPort,
    required int udpSessionToken,
  }) {
    final s = _sbSession;
    if (s != null && api != null) {
      unawaited(api!.supabaseSendHandoffPayload(
        s,
        targetDeviceId: targetDeviceId,
        payload: {
          'id': '${DateTime.now().microsecondsSinceEpoch}',
          'type': 'handoff_request',
          'from_device_id': s.deviceId,
          'pc_lan_ips': pcLanIps,
          'udp_port': udpPort,
          'udp_session_token': udpSessionToken,
        },
      ));
      return;
    }
    _send({
      'type': 'handoff_request',
      'target_device_id': targetDeviceId,
      'pc_lan_ips': pcLanIps,
      'udp_port': udpPort,
      'udp_session_token': udpSessionToken,
    });
  }

  void notifyHandoffReady({
    required String targetDeviceId,
    required String revisionId,
    required String romSha256,
    required String branchId,
  }) {
    final s = _sbSession;
    if (s != null && api != null) {
      unawaited(api!.supabaseSendHandoffPayload(
        s,
        targetDeviceId: targetDeviceId,
        payload: {
          'id': '${DateTime.now().microsecondsSinceEpoch}',
          'type': 'handoff_ready',
          'from_device_id': s.deviceId,
          'revision_id': revisionId,
          'rom_sha256': romSha256,
          'branch_id': branchId,
        },
      ));
      return;
    }
    _send({
      'type': 'handoff_ready',
      'target_device_id': targetDeviceId,
      'revision_id': revisionId,
      'rom_sha256': romSha256,
      'branch_id': branchId,
    });
  }

  void _send(Map<String, dynamic> payload) {
    try {
      _channel?.sink.add(jsonEncode(payload));
    } catch (_) {}
  }

  void _handleMessage(dynamic raw) {
    if (raw is! String) return;
    Map<String, dynamic> msg;
    try {
      msg = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return;
    }

    switch (msg['type']) {
      case 'presence_snapshot':
        _remoteSessions.clear();
        final list = (msg['active_sessions'] as List<dynamic>?) ?? [];
        for (final item in list) {
          final s = RemoteActiveSession.fromJson(item as Map<String, dynamic>);
          _remoteSessions[s.deviceId] = s;
        }
        _activeSessionsCtrl.add(currentSessions);
        break;
      case 'session_active':
        final s = RemoteActiveSession.fromJson(msg);
        _remoteSessions[s.deviceId] = s;
        _activeSessionsCtrl.add(currentSessions);
        break;
      case 'session_idle':
        final id = msg['device_id'] as String?;
        if (id != null) {
          _remoteSessions.remove(id);
          _activeSessionsCtrl.add(currentSessions);
        }
        break;
      case 'handoff_request':
      case 'handoff_ready':
        _dispatchHandoffMap(msg);
        break;
    }
  }

  void disconnect() {
    _sbPollTimer?.cancel();
    _sbPollTimer = null;
    _sbSession = null;
    _sbPolling = false;
    _currentPlaying = null;
    _sub?.cancel();
    _sub = null;
    _channel?.sink.close();
    _channel = null;
    _remoteSessions.clear();
  }

  void dispose() {
    disconnect();
    _activeSessionsCtrl.close();
    _handoffRequestCtrl.close();
    _handoffReadyCtrl.close();
  }
}
