import 'dart:typed_data';

class AuthSession {
  final String serverUrl;
  final String accessToken;
  final String refreshToken;
  final String userId;
  final String email;
  final String deviceId;
  final String deviceName;
  final String platform;

  const AuthSession({
    required this.serverUrl,
    required this.accessToken,
    required this.refreshToken,
    required this.userId,
    required this.email,
    required this.deviceId,
    required this.deviceName,
    required this.platform,
  });

  AuthSession copyWith({
    String? serverUrl,
    String? accessToken,
    String? refreshToken,
    String? deviceId,
    String? deviceName,
    String? platform,
  }) =>
      AuthSession(
        serverUrl: serverUrl ?? this.serverUrl,
        accessToken: accessToken ?? this.accessToken,
        refreshToken: refreshToken ?? this.refreshToken,
        userId: userId,
        email: email,
        deviceId: deviceId ?? this.deviceId,
        deviceName: deviceName ?? this.deviceName,
        platform: platform ?? this.platform,
      );

  Map<String, dynamic> toJson() => {
        'server_url': serverUrl,
        'access_token': accessToken,
        'refresh_token': refreshToken,
        'user_id': userId,
        'email': email,
        'device_id': deviceId,
        'device_name': deviceName,
        'platform': platform,
      };

  factory AuthSession.fromJson(Map<String, dynamic> json) => AuthSession(
        serverUrl: json['server_url'] as String,
        accessToken: json['access_token'] as String,
        refreshToken: json['refresh_token'] as String,
        userId: json['user_id'] as String,
        email: json['email'] as String,
        deviceId: json['device_id'] as String,
        deviceName: json['device_name'] as String,
        platform: json['platform'] as String,
      );

  factory AuthSession.fromApiResponse(String serverUrl, Map<String, dynamic> json) {
    final user = json['user'] as Map<String, dynamic>;
    final device = json['device'] as Map<String, dynamic>;
    return AuthSession(
      serverUrl: serverUrl.replaceAll(RegExp(r'/+$'), ''),
      accessToken: json['access_token'] as String,
      refreshToken: json['refresh_token'] as String,
      userId: user['id'] as String,
      email: user['email'] as String,
      deviceId: device['id'] as String,
      deviceName: device['name'] as String,
      platform: device['platform'] as String,
    );
  }
}

class LocalRomEntry {
  final String romSha256;
  final String title;
  final String gameCode;
  final String romPath;
  final String activeBranchId;
  final String activeBranchName;
  final Map<String, String?> branchHeadRevisions;

  const LocalRomEntry({
    required this.romSha256,
    required this.title,
    required this.gameCode,
    required this.romPath,
    required this.activeBranchId,
    required this.activeBranchName,
    required this.branchHeadRevisions,
  });

  LocalRomEntry copyWith({
    String? title,
    String? romPath,
    String? activeBranchId,
    String? activeBranchName,
    Map<String, String?>? branchHeadRevisions,
  }) =>
      LocalRomEntry(
        romSha256: romSha256,
        title: title ?? this.title,
        gameCode: gameCode,
        romPath: romPath ?? this.romPath,
        activeBranchId: activeBranchId ?? this.activeBranchId,
        activeBranchName: activeBranchName ?? this.activeBranchName,
        branchHeadRevisions: branchHeadRevisions ?? this.branchHeadRevisions,
      );

  Map<String, dynamic> toJson() => {
        'rom_sha256': romSha256,
        'title': title,
        'game_code': gameCode,
        'rom_path': romPath,
        'active_branch_id': activeBranchId,
        'active_branch_name': activeBranchName,
        'branch_head_revisions': branchHeadRevisions,
      };

  factory LocalRomEntry.fromJson(Map<String, dynamic> json) => LocalRomEntry(
        romSha256: json['rom_sha256'] as String,
        title: json['title'] as String,
        gameCode: (json['game_code'] as String?) ?? '',
        romPath: json['rom_path'] as String,
        activeBranchId: (json['active_branch_id'] as String?) ?? '',
        activeBranchName: (json['active_branch_name'] as String?) ?? 'main',
        branchHeadRevisions: ((json['branch_head_revisions'] as Map<String, dynamic>?) ?? {})
            .map((k, v) => MapEntry(k, v as String?)),
      );
}

class BranchInfo {
  final String id;
  final String gameId;
  final String name;
  final String? headRevisionId;
  final DateTime createdAt;

  const BranchInfo({
    required this.id,
    required this.gameId,
    required this.name,
    required this.headRevisionId,
    required this.createdAt,
  });

  factory BranchInfo.fromJson(Map<String, dynamic> json) => BranchInfo(
        id: json['id'] as String,
        gameId: json['game_id'] as String,
        name: json['name'] as String,
        headRevisionId: json['head_revision_id'] as String?,
        createdAt: DateTime.parse(json['created_at'] as String),
      );
}

class SaveRevisionInfo {
  final String id;
  final String branchId;
  final String? parentRevisionId;
  final String? deviceId;
  final String savSha256;
  final int savSizeBytes;
  final bool hasScreenshot;
  final int playtimeDeltaSec;
  final String note;
  final DateTime createdAt;

  const SaveRevisionInfo({
    required this.id,
    required this.branchId,
    required this.parentRevisionId,
    required this.deviceId,
    required this.savSha256,
    required this.savSizeBytes,
    required this.hasScreenshot,
    required this.playtimeDeltaSec,
    required this.note,
    required this.createdAt,
  });

  factory SaveRevisionInfo.fromJson(Map<String, dynamic> json) => SaveRevisionInfo(
        id: json['id'] as String,
        branchId: json['branch_id'] as String,
        parentRevisionId: json['parent_revision_id'] as String?,
        deviceId: json['device_id'] as String?,
        savSha256: json['sav_sha256'] as String,
        savSizeBytes: (json['sav_size_bytes'] as num).toInt(),
        hasScreenshot: (json['has_screenshot'] as bool?) ??
            ((json['screenshot_blob_key'] as String?)?.isNotEmpty ?? false),
        playtimeDeltaSec: (json['playtime_delta_sec'] as num?)?.toInt() ?? 0,
        note: (json['note'] as String?) ?? '',
        createdAt: DateTime.parse(json['created_at'] as String),
      );
}

class SyncConflict {
  final String romSha256;
  final String branchId;
  final String branchName;
  final Uint8List localSavBytes;
  final Uint8List? localScreenshotBytes;
  final DateTime localTimestamp;
  final SaveRevisionInfo remoteHead;
  final Uint8List? remoteScreenshotBytes;

  const SyncConflict({
    required this.romSha256,
    required this.branchId,
    required this.branchName,
    required this.localSavBytes,
    required this.localScreenshotBytes,
    required this.localTimestamp,
    required this.remoteHead,
    required this.remoteScreenshotBytes,
  });
}

class PendingUpload {
  final String id;
  final String romSha256;
  final String branchId;
  final String? expectedHeadRevisionId;
  final String localSavPath;
  final String? localScreenshotPath;
  final int playtimeDeltaSec;
  final String note;
  final DateTime createdAt;

  const PendingUpload({
    required this.id,
    required this.romSha256,
    required this.branchId,
    required this.expectedHeadRevisionId,
    required this.localSavPath,
    required this.localScreenshotPath,
    required this.playtimeDeltaSec,
    required this.note,
    required this.createdAt,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'rom_sha256': romSha256,
        'branch_id': branchId,
        'expected_head_revision_id': expectedHeadRevisionId,
        'local_sav_path': localSavPath,
        'local_screenshot_path': localScreenshotPath,
        'playtime_delta_sec': playtimeDeltaSec,
        'note': note,
        'created_at': createdAt.toIso8601String(),
      };

  factory PendingUpload.fromJson(Map<String, dynamic> json) => PendingUpload(
        id: json['id'] as String,
        romSha256: json['rom_sha256'] as String,
        branchId: json['branch_id'] as String,
        expectedHeadRevisionId: json['expected_head_revision_id'] as String?,
        localSavPath: json['local_sav_path'] as String,
        localScreenshotPath: json['local_screenshot_path'] as String?,
        playtimeDeltaSec: (json['playtime_delta_sec'] as num?)?.toInt() ?? 0,
        note: (json['note'] as String?) ?? '',
        createdAt: DateTime.parse(json['created_at'] as String),
      );
}

class RemoteActiveSession {
  final String deviceId;
  final String platform;
  final String romSha256;
  final String gameTitle;
  final String branchId;

  const RemoteActiveSession({
    required this.deviceId,
    required this.platform,
    required this.romSha256,
    required this.gameTitle,
    required this.branchId,
  });

  factory RemoteActiveSession.fromJson(Map<String, dynamic> json) => RemoteActiveSession(
        deviceId: json['device_id'] as String,
        platform: (json['platform'] as String?) ?? 'android',
        romSha256: json['rom_sha256'] as String,
        gameTitle: (json['game_title'] as String?) ?? 'GBA Game',
        branchId: (json['branch_id'] as String?) ?? '',
      );
}

class HandoffRequestEvent {
  final String fromDeviceId;
  final List<String> pcLanIps;
  final int udpPort;
  final int udpSessionToken;

  const HandoffRequestEvent({
    required this.fromDeviceId,
    required this.pcLanIps,
    required this.udpPort,
    required this.udpSessionToken,
  });
}

class HandoffReadyEvent {
  final String fromDeviceId;
  final String revisionId;
  final String romSha256;
  final String branchId;

  const HandoffReadyEvent({
    required this.fromDeviceId,
    required this.revisionId,
    required this.romSha256,
    required this.branchId,
  });
}

class GoogleDriveSession {
  final String accessToken;
  final String refreshToken;
  final DateTime expiresAt;
  final String email;
  final String displayName;

  const GoogleDriveSession({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
    required this.email,
    required this.displayName,
  });

  bool get isExpiredOrNear =>
      DateTime.now().toUtc().isAfter(expiresAt.subtract(const Duration(minutes: 2)));

  GoogleDriveSession copyWith({
    String? accessToken,
    String? refreshToken,
    DateTime? expiresAt,
    String? email,
    String? displayName,
  }) =>
      GoogleDriveSession(
        accessToken: accessToken ?? this.accessToken,
        refreshToken: refreshToken ?? this.refreshToken,
        expiresAt: expiresAt ?? this.expiresAt,
        email: email ?? this.email,
        displayName: displayName ?? this.displayName,
      );

  Map<String, dynamic> toJson() => {
        'access_token': accessToken,
        'refresh_token': refreshToken,
        'expires_at': expiresAt.toUtc().toIso8601String(),
        'email': email,
        'display_name': displayName,
      };

  factory GoogleDriveSession.fromJson(Map<String, dynamic> json) => GoogleDriveSession(
        accessToken: (json['access_token'] as String?) ?? '',
        refreshToken: (json['refresh_token'] as String?) ?? '',
        expiresAt: DateTime.tryParse((json['expires_at'] as String?) ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        email: (json['email'] as String?) ?? '',
        displayName: (json['display_name'] as String?) ?? '',
      );
}

class CloudRomEntry {
  final String fileId;
  final String romSha256;
  final String title;
  final String gameCode;
  final int compressedBytes;
  final int originalBytes;
  final String sourcePlatform;
  final DateTime modifiedTime;

  const CloudRomEntry({
    required this.fileId,
    required this.romSha256,
    required this.title,
    required this.gameCode,
    required this.compressedBytes,
    required this.originalBytes,
    required this.sourcePlatform,
    required this.modifiedTime,
  });

  String get compressedSizeLabel {
    final mb = compressedBytes / (1024 * 1024);
    if (mb >= 1.0) return '${mb.toStringAsFixed(1)} MB';
    return '${(compressedBytes / 1024).toStringAsFixed(0)} KB';
  }
}
