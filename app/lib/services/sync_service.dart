import 'dart:io';
import 'dart:typed_data';

import '../data/local_store.dart';
import '../models/models.dart';
import 'api_client.dart';

enum SyncOutcomeStatus { synced, queuedOffline, conflict }

class SyncOutcome {
  final SyncOutcomeStatus status;
  final SaveRevisionInfo? revision;
  final SyncConflict? conflict;
  final String message;

  const SyncOutcome({
    required this.status,
    this.revision,
    this.conflict,
    required this.message,
  });
}

/// Offline-first sync engine with Git-style branching and non-destructive conflict resolution.
class SyncService {
  final ApiClient api;
  final LocalStore localStore;

  SyncService({required this.api, required this.localStore});

  /// Ensures the game exists on the remote server and returns its main branch id.
  Future<BranchInfo> ensureGameRegistered(AuthSession session, LocalRomEntry rom) async {
    return api.upsertGame(
      session: session,
      romSha256: rom.romSha256,
      gameCode: rom.gameCode,
      title: rom.title,
    );
  }

  /// Saves locally first (atomic), then pushes to remote. Queues offline on network failure,
  /// or returns a structured SyncConflict on HTTP 409 without overwriting either side.
  Future<SyncOutcome> saveAndSync({
    required AuthSession? session,
    required LocalRomEntry rom,
    required Uint8List savBytes,
    Uint8List? screenshotPng,
    int playtimeDeltaSec = 0,
    String note = '',
  }) async {
    final branchKey = rom.activeBranchId.isNotEmpty ? rom.activeBranchId : rom.activeBranchName;
    await localStore.saveLocalSav(rom.romSha256, branchKey, savBytes, screenshotPng: screenshotPng);

    if (session == null) {
      return const SyncOutcome(
        status: SyncOutcomeStatus.queuedOffline,
        message: 'Salvato in locale (modalità offline senza account).',
      );
    }

    var branchId = rom.activeBranchId;
    var branchName = rom.activeBranchName;
    var expectedHead = rom.branchHeadRevisions[branchId];

    Future<SaveRevisionInfo> doPush(String bId, String? expHead) => api.pushRevision(
          session: session,
          romSha256: rom.romSha256,
          branchId: bId,
          savBytes: savBytes,
          screenshotPng: screenshotPng,
          expectedHeadRevisionId: expHead,
          playtimeDeltaSec: playtimeDeltaSec,
          note: note,
        );

    try {
      if (branchId.isEmpty) {
        final mainBranch = await ensureGameRegistered(session, rom);
        branchId = mainBranch.id;
        branchName = mainBranch.name;
        expectedHead = mainBranch.headRevisionId;
      }

      SaveRevisionInfo rev;
      try {
        rev = await doPush(branchId, expectedHead);
      } on BranchNotFoundException {
        // Branch ID belonged to a previous server/account: auto-migrate cleanly to current server's branch
        final mainBranch = await ensureGameRegistered(session, rom);
        branchId = mainBranch.id;
        branchName = mainBranch.name;
        expectedHead = mainBranch.headRevisionId;
        await localStore.saveLocalSav(
          rom.romSha256,
          branchId,
          savBytes,
          screenshotPng: screenshotPng,
          keepHistoryBackup: false,
        );
        rev = await doPush(branchId, expectedHead);
      }

      await _updateLocalBranchHead(rom.romSha256, branchId, branchName, rev.id);
      return SyncOutcome(
        status: SyncOutcomeStatus.synced,
        revision: rev,
        message: 'Sincronizzato sul ramo "$branchName".',
      );
    } on RevisionConflictException catch (conflictErr) {
      final remoteHead = conflictErr.remoteHead;
      if (remoteHead == null) {
        return const SyncOutcome(
          status: SyncOutcomeStatus.queuedOffline,
          message: 'Conflitto remoto senza testa valida.',
        );
      }
      final remoteThumb = remoteHead.hasScreenshot
          ? await api.downloadScreenshot(session, remoteHead.id)
          : null;
      return SyncOutcome(
        status: SyncOutcomeStatus.conflict,
        conflict: SyncConflict(
          romSha256: rom.romSha256,
          branchId: branchId,
          branchName: rom.activeBranchName,
          localSavBytes: savBytes,
          localScreenshotBytes: screenshotPng,
          localTimestamp: DateTime.now(),
          remoteHead: remoteHead,
          remoteScreenshotBytes: remoteThumb,
        ),
        message: 'Conflitto rilevato sul ramo "${rom.activeBranchName}".',
      );
    } on SocketException {
      await _enqueueOffline(rom, branchId, expectedHead, playtimeDeltaSec, note);
      return const SyncOutcome(
        status: SyncOutcomeStatus.queuedOffline,
        message: 'Offline: salvato in locale e messo in coda per il sync.',
      );
    } catch (e) {
      await _enqueueOffline(rom, branchId, expectedHead, playtimeDeltaSec, note);
      return SyncOutcome(
        status: SyncOutcomeStatus.queuedOffline,
        message: 'Sync rimandato in coda ($e).',
      );
    }
  }

  /// Resolves a conflict by keeping the remote revision (and updating local .sav atomically).
  Future<Uint8List> resolveKeepRemote(AuthSession session, SyncConflict conflict) async {
    final remoteSav = await api.downloadSav(session, conflict.remoteHead.id);
    await localStore.saveLocalSav(
      conflict.romSha256,
      conflict.branchId,
      remoteSav,
      screenshotPng: conflict.remoteScreenshotBytes,
    );
    await _updateLocalBranchHead(
      conflict.romSha256,
      conflict.branchId,
      conflict.branchName,
      conflict.remoteHead.id,
    );
    return remoteSav;
  }

  /// Resolves a conflict by creating a new revision on top of the remote head (preserving history).
  Future<SaveRevisionInfo> resolveKeepLocal(AuthSession session, SyncConflict conflict) async {
    final rev = await api.pushRevision(
      session: session,
      romSha256: conflict.romSha256,
      branchId: conflict.branchId,
      savBytes: conflict.localSavBytes,
      screenshotPng: conflict.localScreenshotBytes,
      expectedHeadRevisionId: conflict.remoteHead.id,
      note: 'Risoluzione conflitto (mantenuto locale)',
    );
    await _updateLocalBranchHead(
      conflict.romSha256,
      conflict.branchId,
      conflict.branchName,
      rev.id,
    );
    return rev;
  }

  /// Resolves a conflict non-destructively by saving the local state into a brand-new named branch.
  Future<BranchInfo> resolveForkToNewBranch({
    required AuthSession session,
    required SyncConflict conflict,
    required String newBranchName,
  }) async {
    final newBranch = await api.createBranch(
      session: session,
      romSha256: conflict.romSha256,
      name: newBranchName,
    );
    final rev = await api.pushRevision(
      session: session,
      romSha256: conflict.romSha256,
      branchId: newBranch.id,
      savBytes: conflict.localSavBytes,
      screenshotPng: conflict.localScreenshotBytes,
      note: 'Branch creato da conflitto offline',
    );
    await localStore.saveLocalSav(
      conflict.romSha256,
      newBranch.id,
      conflict.localSavBytes,
      screenshotPng: conflict.localScreenshotBytes,
    );
    await _updateLocalBranchHead(conflict.romSha256, newBranch.id, newBranch.name, rev.id);
    return newBranch;
  }

  /// Pulls the latest head of a branch if newer than our local head.
  Future<Uint8List?> pullBranchHead(AuthSession session, LocalRomEntry rom, BranchInfo branch) async {
    final headId = branch.headRevisionId;
    if (headId == null) {
      await _updateLocalBranchHead(rom.romSha256, branch.id, branch.name, null);
      return localStore.loadLocalSav(rom.romSha256, branch.id, fallbackBranchName: branch.name);
    }
    final sav = await api.downloadSav(session, headId);
    await localStore.saveLocalSav(rom.romSha256, branch.id, sav);
    await _updateLocalBranchHead(rom.romSha256, branch.id, branch.name, headId);
    return sav;
  }

  /// Flushes queued offline saves whenever connectivity to the sync server returns.
  /// Returns the number of items successfully synced and any first conflict encountered.
  Future<({int syncedCount, int remainingCount, SyncConflict? firstConflict})> flushPendingQueue(
    AuthSession session,
  ) async {
    final queue = await localStore.loadPendingQueue();
    if (queue.isEmpty) {
      return (syncedCount: 0, remainingCount: 0, firstConflict: null);
    }

    final lib = await localStore.loadLibrary();
    final remaining = <PendingUpload>[];
    var synced = 0;
    SyncConflict? firstConflict;

    for (final item in queue) {
      final savFile = File(item.localSavPath);
      if (!await savFile.exists()) continue;

      final savBytes = await savFile.readAsBytes();
      Uint8List? pngBytes;
      if (item.localScreenshotPath != null) {
        final pngFile = File(item.localScreenshotPath!);
        if (await pngFile.exists()) {
          pngBytes = await pngFile.readAsBytes();
        }
      }

      final matching = lib.where((r) => r.romSha256 == item.romSha256).toList();
      final rom = matching.isNotEmpty ? matching.first : null;
      var branchId = item.branchId;
      var branchName = rom?.activeBranchName ?? 'main';
      var expectedHead = item.expectedHeadRevisionId;

      try {
        if (branchId.isEmpty && rom != null) {
          final mainBranch = await ensureGameRegistered(session, rom);
          branchId = mainBranch.id;
          branchName = mainBranch.name;
          expectedHead = mainBranch.headRevisionId;
        }
        SaveRevisionInfo rev;
        try {
          rev = await api.pushRevision(
            session: session,
            romSha256: item.romSha256,
            branchId: branchId,
            savBytes: savBytes,
            screenshotPng: pngBytes,
            expectedHeadRevisionId: expectedHead,
            playtimeDeltaSec: item.playtimeDeltaSec,
            note: item.note.isEmpty ? 'Sync da sessione offline' : item.note,
          );
        } on BranchNotFoundException {
          if (rom == null) rethrow;
          final mainBranch = await ensureGameRegistered(session, rom);
          branchId = mainBranch.id;
          branchName = mainBranch.name;
          expectedHead = mainBranch.headRevisionId;
          rev = await api.pushRevision(
            session: session,
            romSha256: item.romSha256,
            branchId: branchId,
            savBytes: savBytes,
            screenshotPng: pngBytes,
            expectedHeadRevisionId: expectedHead,
            playtimeDeltaSec: item.playtimeDeltaSec,
            note: item.note.isEmpty ? 'Sync migrato da salvataggio locale' : item.note,
          );
        }
        await localStore.saveLocalSav(
          item.romSha256,
          branchId,
          savBytes,
          screenshotPng: pngBytes,
          keepHistoryBackup: false,
        );
        await _updateLocalBranchHead(item.romSha256, branchId, branchName, rev.id);
        synced++;
      } on RevisionConflictException catch (conflictErr) {
        remaining.add(item);
        if (firstConflict == null && conflictErr.remoteHead != null) {
          final remoteThumb = conflictErr.remoteHead!.hasScreenshot
              ? await api.downloadScreenshot(session, conflictErr.remoteHead!.id)
              : null;
          firstConflict = SyncConflict(
            romSha256: item.romSha256,
            branchId: branchId,
            branchName: branchName,
            localSavBytes: savBytes,
            localScreenshotBytes: pngBytes,
            localTimestamp: item.createdAt,
            remoteHead: conflictErr.remoteHead!,
            remoteScreenshotBytes: remoteThumb,
          );
        }
      } catch (_) {
        // Still offline / unreachable: keep remaining items in queue and stop early
        remaining.add(item);
        final idx = queue.indexOf(item);
        remaining.addAll(queue.skip(idx + 1));
        break;
      }
    }

    await localStore.savePendingQueue(remaining);
    return (syncedCount: synced, remainingCount: remaining.length, firstConflict: firstConflict);
  }

  Future<void> _enqueueOffline(
    LocalRomEntry rom,
    String branchId,
    String? expectedHead,
    int playtimeDeltaSec,
    String note,
  ) async {
    final branchKey = branchId.isNotEmpty ? branchId : rom.activeBranchName;
    final queue = await localStore.loadPendingQueue();
    queue.removeWhere((p) => p.romSha256 == rom.romSha256 && p.branchId == branchId);
    queue.add(PendingUpload(
      id: '${rom.romSha256}:$branchKey',
      romSha256: rom.romSha256,
      branchId: branchId,
      expectedHeadRevisionId: expectedHead,
      localSavPath: localStore.savFileFor(rom.romSha256, branchKey).path,
      localScreenshotPath: localStore.screenshotFileFor(rom.romSha256, branchKey).path,
      playtimeDeltaSec: playtimeDeltaSec,
      note: note,
      createdAt: DateTime.now().toUtc(),
    ));
    await localStore.savePendingQueue(queue);
  }

  Future<void> _updateLocalBranchHead(
    String romSha256,
    String branchId,
    String branchName,
    String? revisionId,
  ) async {
    final lib = await localStore.loadLibrary();
    final idx = lib.indexWhere((e) => e.romSha256 == romSha256);
    if (idx < 0) return;
    final entry = lib[idx];
    final updatedHeads = Map<String, String?>.from(entry.branchHeadRevisions);
    updatedHeads[branchId] = revisionId;
    lib[idx] = entry.copyWith(
      activeBranchId: branchId,
      activeBranchName: branchName,
      branchHeadRevisions: updatedHeads,
    );
    await localStore.saveLibrary(lib);
  }
}
