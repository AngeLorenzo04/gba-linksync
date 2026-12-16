import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

import '../models/models.dart';

/// Manages the /ws/presence WebSocket for live "Continua qui" discovery and handoff signaling.
class PresenceService {
  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _sub;

  final _activeSessionsCtrl = StreamController<List<RemoteActiveSession>>.broadcast();
  final _handoffRequestCtrl = StreamController<HandoffRequestEvent>.broadcast();
  final _handoffReadyCtrl = StreamController<HandoffReadyEvent>.broadcast();

  final Map<String, RemoteActiveSession> _remoteSessions = {};

  Stream<List<RemoteActiveSession>> get activeSessionsStream => _activeSessionsCtrl.stream;
  Stream<HandoffRequestEvent> get handoffRequests => _handoffRequestCtrl.stream;
  Stream<HandoffReadyEvent> get handoffReady => _handoffReadyCtrl.stream;
  List<RemoteActiveSession> get currentSessions => _remoteSessions.values.toList();

  void connect(AuthSession session) {
    disconnect();
    final base = session.serverUrl;
    final wsBase = base.startsWith('https://')
        ? 'wss://${base.substring(8)}'
        : base.startsWith('http://')
            ? 'ws://${base.substring(7)}'
            : 'ws://$base';
    final uri = Uri.parse('$wsBase/ws/presence?token=${Uri.encodeQueryComponent(session.accessToken)}');

    _channel = WebSocketChannel.connect(uri);
    _sub = _channel!.stream.listen(
      (event) => _handleMessage(event),
      onError: (_) {},
      onDone: () {},
    );
  }

  void announcePlaying({
    required String romSha256,
    required String gameTitle,
    required String branchId,
  }) {
    _send({
      'type': 'session_active',
      'rom_sha256': romSha256,
      'game_title': gameTitle,
      'branch_id': branchId,
    });
  }

  void announceIdle() {
    _send({'type': 'session_idle'});
  }

  void requestHandoff({
    required String targetDeviceId,
    required List<String> pcLanIps,
    required int udpPort,
    required int udpSessionToken,
  }) {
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
        final ips = ((msg['pc_lan_ips'] as List<dynamic>?) ?? []).map((e) => e.toString()).toList();
        _handoffRequestCtrl.add(HandoffRequestEvent(
          fromDeviceId: (msg['from_device_id'] as String?) ?? '',
          pcLanIps: ips,
          udpPort: (msg['udp_port'] as num?)?.toInt() ?? 0,
          udpSessionToken: (msg['udp_session_token'] as num?)?.toInt() ?? 0,
        ));
        break;
      case 'handoff_ready':
        _handoffReadyCtrl.add(HandoffReadyEvent(
          fromDeviceId: (msg['from_device_id'] as String?) ?? '',
          revisionId: (msg['revision_id'] as String?) ?? '',
          romSha256: (msg['rom_sha256'] as String?) ?? '',
          branchId: (msg['branch_id'] as String?) ?? '',
        ));
        break;
    }
  }

  void disconnect() {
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
