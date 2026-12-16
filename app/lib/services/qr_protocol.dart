import 'dart:convert';

/// Unified, versioned QR code protocol shared across Desktop and Android:
/// 1. [QrAuthPayload]        ("qr_auth"): Phone -> PC instant account login
/// 2. [QrControllerPayload]  ("udp_pad"): Phone -> PC low-latency LAN Joystick pairing
/// 3. [QrServerConfigPayload]("srv_cfg"): PC -> Phone sync server URL quick setup
sealed class LinkSyncQrPayload {
  const LinkSyncQrPayload();

  String encode();

  static LinkSyncQrPayload? tryParse(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map<String, dynamic>) return null;
      final type = decoded['t'];
      switch (type) {
        case 'qr_auth':
          return QrAuthPayload.fromJson(decoded);
        case 'udp_pad':
          return QrControllerPayload.fromJson(decoded);
        case 'srv_cfg':
          return QrServerConfigPayload.fromJson(decoded);
        default:
          return null;
      }
    } catch (_) {
      return null;
    }
  }
}

class QrAuthPayload extends LinkSyncQrPayload {
  final String sessionId;
  final String challenge;
  final String serverUrl;
  final String deviceName;
  final DateTime? expiresAt;

  const QrAuthPayload({
    required this.sessionId,
    required this.challenge,
    required this.serverUrl,
    this.deviceName = 'Linux Desktop',
    this.expiresAt,
  });

  bool get isExpired => expiresAt != null && DateTime.now().isAfter(expiresAt!);

  @override
  String encode() => jsonEncode({
        'v': 1,
        't': 'qr_auth',
        's': sessionId,
        'c': challenge,
        'srv': serverUrl,
        'dev': deviceName,
        if (expiresAt != null) 'exp': expiresAt!.toUtc().millisecondsSinceEpoch,
      });

  static QrAuthPayload? fromJson(Map<String, dynamic> map) {
    final s = map['s'] as String?;
    final c = map['c'] as String?;
    final srv = (map['srv'] as String?) ?? '';
    if (s == null || s.isEmpty || c == null || c.isEmpty) return null;
    final expMs = (map['exp'] as num?)?.toInt();
    return QrAuthPayload(
      sessionId: s,
      challenge: c,
      serverUrl: srv.replaceAll(RegExp(r'/+$'), ''),
      deviceName: (map['dev'] as String?) ?? 'Linux Desktop',
      expiresAt: expMs != null ? DateTime.fromMillisecondsSinceEpoch(expMs, isUtc: true) : null,
    );
  }
}

class QrControllerPayload extends LinkSyncQrPayload {
  final List<String> ips;
  final int port;
  final int token;
  final String gameTitle;

  const QrControllerPayload({
    required this.ips,
    required this.port,
    required this.token,
    this.gameTitle = 'GBA PC',
  });

  String get primaryIp => ips.first;

  @override
  String encode() => jsonEncode({
        'v': 1,
        't': 'udp_pad',
        'ip': primaryIp,
        'ips': ips,
        'port': port,
        'tok': token,
        'title': gameTitle,
      });

  static QrControllerPayload? fromJson(Map<String, dynamic> map) {
    final port = (map['port'] as num?)?.toInt();
    final tok = (map['tok'] as num?)?.toInt();
    if (port == null || port <= 0 || port > 65535 || tok == null || tok <= 0) {
      return null;
    }
    final list = <String>[];
    final rawIps = map['ips'];
    if (rawIps is List) {
      for (final e in rawIps) {
        final s = e.toString().trim();
        if (s.isNotEmpty && !list.contains(s)) list.add(s);
      }
    }
    final singleIp = (map['ip'] as String?)?.trim();
    if (singleIp != null && singleIp.isNotEmpty && !list.contains(singleIp)) {
      list.insert(0, singleIp);
    }
    if (list.isEmpty) return null;

    return QrControllerPayload(
      ips: list,
      port: port,
      token: tok,
      gameTitle: (map['title'] as String?) ?? 'GBA PC',
    );
  }
}

class QrServerConfigPayload extends LinkSyncQrPayload {
  final String serverUrl;
  final String label;

  const QrServerConfigPayload({
    required this.serverUrl,
    this.label = 'Server LAN',
  });

  @override
  String encode() => jsonEncode({
        'v': 1,
        't': 'srv_cfg',
        'srv': serverUrl.replaceAll(RegExp(r'/+$'), ''),
        'lbl': label,
      });

  static QrServerConfigPayload? fromJson(Map<String, dynamic> map) {
    final srv = (map['srv'] as String?)?.trim();
    if (srv == null || (!srv.startsWith('http://') && !srv.startsWith('https://'))) {
      return null;
    }
    return QrServerConfigPayload(
      serverUrl: srv.replaceAll(RegExp(r'/+$'), ''),
      label: (map['lbl'] as String?) ?? 'Server LAN',
    );
  }
}
