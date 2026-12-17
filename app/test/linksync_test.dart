import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gba_linksync/config/supabase_config.dart';
import 'package:gba_linksync/data/local_store.dart';
import 'package:gba_linksync/emulator/gba_keys.dart';
import 'package:gba_linksync/emulator/mgba_ffi.dart';
import 'package:gba_linksync/models/models.dart';
import 'package:gba_linksync/services/api_client.dart';
import 'package:gba_linksync/services/controller_udp.dart';
import 'package:gba_linksync/services/google_drive_service.dart';
import 'package:gba_linksync/services/presence_service.dart';
import 'package:gba_linksync/services/qr_protocol.dart';
import 'package:gba_linksync/services/sync_service.dart';
import 'package:gba_linksync/ui/conflict_dialog.dart';
import 'package:gba_linksync/ui/welcome_screen.dart';

void main() {
  group('GBA ROM Header Parser', () {
    test('extracts title, game code, and deterministic SHA-256', () {
      final rom = Uint8List(512);
      rom.setRange(0xA0, 0xAB, 'LINKSYNCTST'.codeUnits);
      rom.setRange(0xAC, 0xB0, 'HMBW'.codeUnits);

      final header = parseGbaRomHeader(rom);
      expect(header.title, 'LINKSYNCTST');
      expect(header.gameCode, 'AGB-HMBW');
      expect(header.sha256Hex.length, 64);
    });
  });

  group('12-byte UDP Controller Protocol & Watchdog', () {
    test('encodes and decodes Big-Endian packet accurately', () {
      const pkt = ControllerPacket(
        sessionToken: 0x12345678,
        seqNum: 42,
        buttonsMask: GbaKeys.a | GbaKeys.right | GbaKeys.fastForward,
      );
      final encoded = pkt.encode();
      expect(encoded.length, ControllerPacket.byteLength);

      final decoded = ControllerPacket.decode(encoded);
      expect(decoded, isNotNull);
      expect(decoded!.sessionToken, 0x12345678);
      expect(decoded.seqNum, 42);
      expect(decoded.buttonsMask, GbaKeys.a | GbaKeys.right | GbaKeys.fastForward);
    });

    test('filters invalid tokens, out-of-order seq, and triggers 200ms dead-man watchdog', () async {
      final changes = <int>[];
      var quickSaves = 0;

      final rx = UdpControllerReceiver(
        expectedSessionToken: 999,
        watchdogTimeout: const Duration(milliseconds: 80),
        onButtonsChanged: changes.add,
        onQuickSaveTriggered: () => quickSaves++,
      );

      // Wrong token ignored
      rx.handleIncomingBytes(
        const ControllerPacket(sessionToken: 111, seqNum: 1, buttonsMask: GbaKeys.a).encode(),
      );
      expect(changes, isEmpty);

      // Valid packet seq 2
      rx.handleIncomingBytes(
        const ControllerPacket(
          sessionToken: 999,
          seqNum: 2,
          buttonsMask: GbaKeys.right | GbaKeys.quickSave,
        ).encode(),
      );
      expect(changes.last, GbaKeys.right | GbaKeys.quickSave);
      expect(quickSaves, 1);

      // Out-of-order stale seq 1 ignored
      rx.handleIncomingBytes(
        const ControllerPacket(sessionToken: 999, seqNum: 1, buttonsMask: GbaKeys.left).encode(),
      );
      expect(changes.last, GbaKeys.right | GbaKeys.quickSave);

      // Wait for dead-man watchdog to clear stuck inputs to 0
      await Future<void>.delayed(const Duration(milliseconds: 140));
      expect(changes.last, 0);
      expect(rx.isConnected, isFalse);
      rx.stop();
    });
  });

  group('Unified QR Protocol (Auth, Controller, Server Config)', () {
    test('round-trips QrAuthPayload and checks expiration', () {
      final future = DateTime.now().toUtc().add(const Duration(seconds: 90));
      final payload = QrAuthPayload(
        sessionId: 'sess-123',
        challenge: 'chal-xyz',
        serverUrl: 'http://192.168.0.231:8080/',
        deviceName: 'Ubuntu Desktop',
        expiresAt: future,
      );
      final parsed = LinkSyncQrPayload.tryParse(payload.encode());
      expect(parsed, isA<QrAuthPayload>());
      final auth = parsed as QrAuthPayload;
      expect(auth.sessionId, 'sess-123');
      expect(auth.challenge, 'chal-xyz');
      expect(auth.serverUrl, 'http://192.168.0.231:8080');
      expect(auth.deviceName, 'Ubuntu Desktop');
      expect(auth.isExpired, isFalse);

      final expired = QrAuthPayload(
        sessionId: 's',
        challenge: 'c',
        serverUrl: 'http://192.168.0.231:8080',
        expiresAt: DateTime.now().toUtc().subtract(const Duration(seconds: 5)),
      );
      expect(expired.isExpired, isTrue);
    });

    test('round-trips QrControllerPayload with multiple LAN IPs and PIN token', () {
      const pad = QrControllerPayload(
        ips: ['192.168.0.231', '10.0.0.5'],
        port: 41234,
        token: 654321,
        gameTitle: 'YUGIOHWWE',
      );
      final parsed = LinkSyncQrPayload.tryParse(pad.encode());
      expect(parsed, isA<QrControllerPayload>());
      final decoded = parsed as QrControllerPayload;
      expect(decoded.primaryIp, '192.168.0.231');
      expect(decoded.ips, ['192.168.0.231', '10.0.0.5']);
      expect(decoded.port, 41234);
      expect(decoded.token, 654321);
    });

    test('round-trips QrServerConfigPayload and rejects malformed input', () {
      const cfg = QrServerConfigPayload(serverUrl: 'http://192.168.0.231:8080/', label: 'Casa');
      final parsed = LinkSyncQrPayload.tryParse(cfg.encode());
      expect(parsed, isA<QrServerConfigPayload>());
      expect((parsed as QrServerConfigPayload).serverUrl, 'http://192.168.0.231:8080');

      expect(LinkSyncQrPayload.tryParse('not json'), isNull);
      expect(LinkSyncQrPayload.tryParse('{"t":"unknown"}'), isNull);
      expect(LinkSyncQrPayload.tryParse('{"t":"srv_cfg","srv":"ftp://bad"}'), isNull);
    });
  });

  group('Supabase Cloud Configuration & PostgREST Mapping', () {
    test('detects Supabase cloud URLs vs self-hosted LAN URLs', () {
      expect(SupabaseConfig.isSupabaseUrl(SupabaseConfig.defaultUrl), isTrue);
      expect(SupabaseConfig.isSupabaseUrl('https://demo.supabase.co/'), isTrue);
      expect(SupabaseConfig.isSupabaseUrl('http://192.168.0.164:8080'), isFalse);
      expect(SupabaseConfig.isSupabaseUrl('http://localhost:8080'), isFalse);
      expect(SupabaseConfig.isSupabaseUrl(''), isFalse);
    });

    test('parses PostgREST save_revisions row with screenshot_blob_key', () {
      final rev = SaveRevisionInfo.fromJson({
        'id': 'rev-1',
        'branch_id': 'branch-1',
        'parent_revision_id': null,
        'device_id': 'dev-1',
        'sav_sha256': 'a' * 64,
        'sav_size_bytes': 65536,
        'screenshot_blob_key': 'uid/rom/shot.png',
        'playtime_delta_sec': 45,
        'note': 'Prima palestra',
        'created_at': '2026-12-17T10:00:00Z',
      });
      expect(rev.hasScreenshot, isTrue);
      expect(rev.savSizeBytes, 65536);

      final revNoShot = SaveRevisionInfo.fromJson({
        'id': 'rev-2',
        'branch_id': 'branch-1',
        'parent_revision_id': 'rev-1',
        'device_id': 'dev-1',
        'sav_sha256': 'b' * 64,
        'sav_size_bytes': 32768,
        'screenshot_blob_key': '',
        'playtime_delta_sec': 10,
        'note': '',
        'created_at': '2026-12-17T10:05:00Z',
      });
      expect(revNoShot.hasScreenshot, isFalse);
    });

    test('round-trips GoogleDriveSession and formats CloudRomEntry size', () {
      final session = GoogleDriveSession(
        accessToken: 'ya29.test',
        refreshToken: '1//refresh',
        expiresAt: DateTime.now().toUtc().add(const Duration(hours: 1)),
        email: 'player@gmail.com',
        displayName: 'Player',
      );
      final restored = GoogleDriveSession.fromJson(session.toJson());
      expect(restored.email, 'player@gmail.com');
      expect(restored.refreshToken, '1//refresh');
      expect(restored.isExpiredOrNear, isFalse);

      final cloud = CloudRomEntry(
        fileId: 'drive-id-1',
        romSha256: 'c' * 64,
        title: 'POKEMON EMER',
        gameCode: 'AGB-BPEI',
        compressedBytes: 7 * 1024 * 1024,
        originalBytes: 16 * 1024 * 1024,
        sourcePlatform: 'linux',
        modifiedTime: DateTime.now().toUtc(),
      );
      expect(cloud.compressedSizeLabel, '7.0 MB');
    });
  });

  group('mGBA FFI Live Integration (Linux build)', () {
    test('steps synthetic GBA ROM and clones SRAM if libmgba_bridge.so is present', () {
      final soFile = File('../native/mgba_bridge/build-linux/libmgba_bridge.so');
      if (!soFile.existsSync()) {
        return;
      }
      final bindings = MgbaBridgeBindings.open(overridePath: soFile.path);
      final emu = MgbaEmulator(bindings: bindings);
      expect(emu.coreVersion, '0.10.5');

      final rom = Uint8List(1024);
      // ARM branch to 0xC0 + minimal header + SRAM_V110 + Mode 3 green pixel & SRAM[0]=0x42
      final bd = ByteData.sublistView(rom);
      bd.setUint32(0x00, 0xEA00002E, Endian.little);
      rom.setRange(0xA0, 0xAB, 'LINKSYNCTST'.codeUnits);
      rom.setRange(0xAC, 0xB0, 'HMBW'.codeUnits);
      rom[0xB2] = 0x96;
      var chk = 0;
      for (var i = 0xA0; i <= 0xBC; i++) {
        chk = (chk - rom[i]) & 0xFF;
      }
      rom[0xBD] = (chk - 0x19) & 0xFF;
      rom.setRange(0x180, 0x189, 'SRAM_V110'.codeUnits);

      const code = [
        0xE3A00301, 0xE3A01B01, 0xE3811003, 0xE1C010B0,
        0xE3A02406, 0xE3A03E3E, 0xE1C230B0, 0xE3A0440E,
        0xE3A05042, 0xE5C45000, 0xEAFFFFFE,
      ];
      for (var i = 0; i < code.length; i++) {
        bd.setUint32(0xC0 + i * 4, code[i], Endian.little);
      }

      expect(emu.loadRomBytes(rom), isTrue);
      for (var f = 0; f < 5; f++) {
        emu.stepFrame();
      }
      final rgba = emu.copyRgbaFrame();
      expect(rgba[1], greaterThan(200));
      expect(rgba[3], 255);

      final sram = emu.cloneSram();
      expect(sram, isNotNull);
      expect(sram![0], 0x42);

      final png = emu.capturePngScreenshot();
      expect(png.length, greaterThan(50));
      emu.dispose();
    });
  });

  testWidgets('ConflictDialog renders local vs remote options and returns Fork choice', (tester) async {
    final conflict = SyncConflict(
      romSha256: 'a' * 64,
      branchId: 'b1',
      branchName: 'main',
      localSavBytes: Uint8List.fromList([1, 2, 3, 4]),
      localScreenshotBytes: null,
      localTimestamp: DateTime(2026, 12, 15, 22, 0),
      remoteHead: SaveRevisionInfo(
        id: 'rev-remote',
        branchId: 'b1',
        parentRevisionId: null,
        deviceId: 'dev-1',
        savSha256: 'b' * 64,
        savSizeBytes: 32768,
        hasScreenshot: false,
        playtimeDeltaSec: 120,
        note: 'Dopo la lega',
        createdAt: DateTime(2026, 12, 15, 21, 55),
      ),
      remoteScreenshotBytes: null,
    );

    ConflictResolutionChoice? chosen;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (ctx) => ElevatedButton(
          onPressed: () async {
            chosen = await showDialog<ConflictResolutionChoice>(
              context: ctx,
              builder: (_) => ConflictDialog(conflict: conflict),
            );
          },
          child: const Text('Open'),
        ),
      ),
    ));

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('Conflitto sul ramo "main"'), findsOneWidget);
    await tester.tap(find.text('Tieni Entrambi (Nuovo Branch)'));
    await tester.pumpAndSettle();

    expect(chosen?.action, ConflictAction.forkNewBranch);
  });

  testWidgets('WelcomeScreen shows Accedi/Registrati when logged out and Entra nell Hub when logged in',
      (tester) async {
    final tmpDir = Directory.systemTemp.createTempSync('linksync_welcome_test_');
    addTearDown(() => tmpDir.deleteSync(recursive: true));

    final store = await tester.runAsync(() => LocalStore.open(overrideDir: tmpDir));
    final api = ApiClient();
    final sync = SyncService(api: api, localStore: store!);
    final presence = PresenceService(api: api);
    final drive = GoogleDriveRomService(localStore: store);

    // 1. Logged out -> shows "Accedi / Registrati"
    await tester.pumpWidget(MaterialApp(
      home: WelcomeScreen(
        localStore: store,
        api: api,
        syncService: sync,
        presenceService: presence,
        driveService: drive,
      ),
    ));
    await tester.pump();
    expect(find.text('Accedi / Registrati'), findsOneWidget);

    // 2. Logged in -> shows "Entra nell'Hub Giochi"
    const fakeSession = AuthSession(
      serverUrl: SupabaseConfig.defaultUrl,
      accessToken: 'tok',
      refreshToken: 'ref',
      userId: 'u1',
      email: 'cyber@gmail.com',
      deviceId: 'd1',
      deviceName: 'PC',
      platform: 'linux',
    );
    await tester.runAsync(() => store.saveSession(fakeSession));

    await tester.pumpWidget(MaterialApp(
      home: WelcomeScreen(
        key: const ValueKey('logged_in'),
        localStore: store,
        api: api,
        syncService: sync,
        presenceService: presence,
        driveService: drive,
        initialSession: fakeSession,
      ),
    ));
    await tester.pump();
    expect(find.text("Entra nell'Hub Giochi"), findsOneWidget);
    expect(find.text('cyber@gmail.com'), findsOneWidget);
  });
}
