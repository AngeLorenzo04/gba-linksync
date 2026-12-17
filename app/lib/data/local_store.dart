import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../emulator/mgba_ffi.dart';
import '../models/models.dart';

/// Offline-first local persistence for auth session, ROM library, branch heads, .sav files, and pending sync queue.
class LocalStore {
  final Directory rootDir;

  LocalStore._(this.rootDir);

  static Future<LocalStore> open({Directory? overrideDir}) async {
    final base = overrideDir ?? await getApplicationSupportDirectory();
    final root = Directory(p.join(base.path, 'gba_linksync'));
    await root.create(recursive: true);
    return LocalStore._(root);
  }

  File get _sessionFile => File(p.join(rootDir.path, 'session.json'));
  File get _driveSessionFile => File(p.join(rootDir.path, 'gdrive_session.json'));
  File get _libraryFile => File(p.join(rootDir.path, 'library.json'));
  File get _queueFile => File(p.join(rootDir.path, 'pending_queue.json'));
  File get _prefsFile => File(p.join(rootDir.path, 'prefs.json'));

  File romFileFor(String romSha256) => File(p.join(rootDir.path, 'roms', '$romSha256.gba'));

  File savFileFor(String romSha256, String branchKey) =>
      File(p.join(rootDir.path, 'saves', romSha256, '$branchKey.sav'));

  File screenshotFileFor(String romSha256, String branchKey) =>
      File(p.join(rootDir.path, 'saves', romSha256, '$branchKey.png'));

  Future<AuthSession?> loadSession() async {
    if (!await _sessionFile.exists()) return null;
    try {
      final raw = jsonDecode(await _sessionFile.readAsString()) as Map<String, dynamic>;
      return AuthSession.fromJson(raw);
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>> loadPrefs() async {
    if (!await _prefsFile.exists()) return {};
    try {
      final raw = jsonDecode(await _prefsFile.readAsString());
      return raw is Map<String, dynamic> ? raw : {};
    } catch (_) {
      return {};
    }
  }

  Future<void> savePrefs(Map<String, dynamic> prefs) async {
    final encoded = jsonEncode(prefs);
    await writeBytesAtomically(_prefsFile, Uint8List.fromList(utf8.encode(encoded)));
  }

  Future<GoogleDriveSession?> loadDriveSession() async {
    if (!await _driveSessionFile.exists()) return null;
    try {
      final raw = jsonDecode(await _driveSessionFile.readAsString()) as Map<String, dynamic>;
      final s = GoogleDriveSession.fromJson(raw);
      if (s.refreshToken.isEmpty && s.accessToken.isEmpty) return null;
      return s;
    } catch (_) {
      return null;
    }
  }

  Future<void> _restrictFilePermissions(File file) async {
    if (Platform.isLinux || Platform.isMacOS) {
      try {
        await Process.run('chmod', ['600', file.path]);
      } catch (_) {}
    }
  }

  Future<void> saveDriveSession(GoogleDriveSession? session) async {
    if (session == null) {
      if (await _driveSessionFile.exists()) await _driveSessionFile.delete();
      return;
    }
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(session.toJson())));
    await writeBytesAtomically(_driveSessionFile, bytes);
    await _restrictFilePermissions(_driveSessionFile);
  }

  Future<void> clearSession() => saveSession(null);

  Future<void> saveSession(AuthSession? session) async {
    if (session == null) {
      if (await _sessionFile.exists()) await _sessionFile.delete();
      return;
    }
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(session.toJson())));
    await writeBytesAtomically(_sessionFile, bytes);
    await _restrictFilePermissions(_sessionFile);
  }

  Future<List<LocalRomEntry>> loadLibrary() async {
    if (!await _libraryFile.exists()) return [];
    try {
      final list = jsonDecode(await _libraryFile.readAsString()) as List<dynamic>;
      return list.map((e) => LocalRomEntry.fromJson(e as Map<String, dynamic>)).toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveLibrary(List<LocalRomEntry> entries) async {
    final encoded = jsonEncode(entries.map((e) => e.toJson()).toList());
    await writeBytesAtomically(_libraryFile, Uint8List.fromList(utf8.encode(encoded)));
  }

  Future<List<PendingUpload>> loadPendingQueue() async {
    if (!await _queueFile.exists()) return [];
    try {
      final list = jsonDecode(await _queueFile.readAsString()) as List<dynamic>;
      return list.map((e) => PendingUpload.fromJson(e as Map<String, dynamic>)).toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> savePendingQueue(List<PendingUpload> queue) async {
    final encoded = jsonEncode(queue.map((e) => e.toJson()).toList());
    await writeBytesAtomically(_queueFile, Uint8List.fromList(utf8.encode(encoded)));
  }

  Directory localHistoryDirFor(String romSha256, String branchKey) =>
      Directory(p.join(rootDir.path, 'saves', romSha256, 'history', branchKey));

  Future<void> saveLocalSav(
    String romSha256,
    String branchKey,
    Uint8List savBytes, {
    Uint8List? screenshotPng,
    bool keepHistoryBackup = true,
  }) async {
    await writeBytesAtomically(savFileFor(romSha256, branchKey), savBytes);
    if (screenshotPng != null) {
      await writeBytesAtomically(screenshotFileFor(romSha256, branchKey), screenshotPng);
    }
    if (keepHistoryBackup) {
      await _writeLocalBackup(romSha256, branchKey, savBytes);
    }
  }

  /// Keeps the latest 10 rolling local backups per ROM/branch so offline saves are never lost.
  Future<void> _writeLocalBackup(String romSha256, String branchKey, Uint8List savBytes) async {
    try {
      final dir = localHistoryDirFor(romSha256, branchKey);
      await dir.create(recursive: true);
      final ts = DateTime.now().millisecondsSinceEpoch;
      await writeBytesAtomically(File(p.join(dir.path, '$ts.sav')), savBytes);

      final files = dir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.sav'))
          .toList()
        ..sort((a, b) => b.path.compareTo(a.path));
      for (final stale in files.skip(10)) {
        await stale.delete();
      }
    } catch (_) {}
  }

  Future<Uint8List?> loadLocalSav(String romSha256, String branchKey, {String? fallbackBranchName}) async {
    final primary = savFileFor(romSha256, branchKey);
    if (await primary.exists()) {
      return primary.readAsBytes();
    }
    if (fallbackBranchName != null && fallbackBranchName != branchKey) {
      final fb = savFileFor(romSha256, fallbackBranchName);
      if (await fb.exists()) {
        return fb.readAsBytes();
      }
    }
    return null;
  }

  Future<Uint8List?> loadLocalScreenshot(String romSha256, String branchKey) async {
    final f = screenshotFileFor(romSha256, branchKey);
    if (await f.exists()) {
      return f.readAsBytes();
    }
    // Fall back to any saved screenshot for this ROM so library cards always show cover art
    final dir = Directory(p.join(rootDir.path, 'saves', romSha256));
    if (!await dir.exists()) return null;
    final pngs = dir
        .listSync()
        .whereType<File>()
        .where((e) => e.path.endsWith('.png'))
        .toList();
    if (pngs.isEmpty) return null;
    pngs.sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
    return pngs.first.readAsBytes();
  }
}
