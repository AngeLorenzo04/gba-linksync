import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../config/supabase_config.dart';
import '../data/local_store.dart';
import '../emulator/gba_keys.dart';
import '../models/models.dart';
import '../services/api_client.dart';
import '../services/controller_udp.dart';
import '../services/google_drive_service.dart';
import '../services/presence_service.dart';
import '../services/qr_protocol.dart';
import '../services/sync_service.dart';
import 'app_theme.dart';
import 'auth_screen.dart';
import 'branch_manager_screen.dart';
import 'conflict_dialog.dart';
import 'emulator_screen.dart';

class LibraryScreen extends StatefulWidget {
  final LocalStore localStore;
  final ApiClient api;
  final SyncService syncService;
  final PresenceService presenceService;
  final GoogleDriveRomService driveService;

  const LibraryScreen({
    super.key,
    required this.localStore,
    required this.api,
    required this.syncService,
    required this.presenceService,
    required this.driveService,
  });

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  AuthSession? _session;
  GoogleDriveSession? _driveSession;
  List<LocalRomEntry> _library = [];
  List<CloudRomEntry> _cloudRoms = [];
  final Map<String, Uint8List?> _coverThumbs = {};
  final Map<String, double> _transferProgress = {}; // romSha256 -> 0.0..1.0
  final Map<String, String> _transferLabel = {}; // romSha256 -> status text

  List<RemoteActiveSession> _remoteActive = [];
  int _pendingOfflineCount = 0;
  StreamSubscription<List<RemoteActiveSession>>? _presenceSub;
  bool _loading = true;
  bool _driveBusy = false;
  bool _loadingCloudList = false;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    final session = await widget.localStore.loadSession();
    final driveSession = await widget.driveService.init();
    final lib = await widget.localStore.loadLibrary();
    final pending = await widget.localStore.loadPendingQueue();

    if (session != null) {
      widget.api.rememberSession(session);
      widget.presenceService.connect(session);
      _presenceSub = widget.presenceService.activeSessionsStream.listen((list) {
        if (mounted) setState(() => _remoteActive = list);
      });
    }

    if (mounted) {
      setState(() {
        _session = session;
        _driveSession = driveSession;
        _library = lib;
        _pendingOfflineCount = pending.length;
        _loading = false;
      });
    }

    unawaited(_loadCoverThumbs(lib));
    if (session != null && pending.isNotEmpty) {
      unawaited(_flushOfflineSaves(silent: true));
    }
    if (driveSession != null) {
      unawaited(_refreshCloudRoms(silent: true));
    }
  }

  Future<void> _loadCoverThumbs(List<LocalRomEntry> lib) async {
    for (final rom in lib) {
      final key = rom.activeBranchId.isNotEmpty ? rom.activeBranchId : rom.activeBranchName;
      final png = await widget.localStore.loadLocalScreenshot(rom.romSha256, key);
      if (mounted && png != null) {
        setState(() => _coverThumbs[rom.romSha256] = png);
      }
    }
  }

  Future<void> _connectGoogleDrive() async {
    if (_driveBusy) return;
    setState(() => _driveBusy = true);
    try {
      final ds = await widget.driveService.connectWithGoogle();
      if (!mounted) return;
      setState(() => _driveSession = ds);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ds.email.isNotEmpty
                ? 'Google Drive collegato (${ds.email})!'
                : 'Google Drive collegato!',
          ),
        ),
      );
      await _refreshCloudRoms(silent: false);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Errore collegamento Google Drive: ${e.toString().replaceFirst("Exception: ", "")}')),
        );
      }
    } finally {
      if (mounted) setState(() => _driveBusy = false);
    }
  }

  Future<void> _disconnectGoogleDrive() async {
    await widget.driveService.disconnect();
    if (!mounted) return;
    setState(() {
      _driveSession = null;
      _cloudRoms = [];
    });
  }

  Future<void> _refreshCloudRoms({bool silent = false}) async {
    if (!widget.driveService.isConnected) return;
    if (mounted) setState(() => _loadingCloudList = true);
    try {
      final list = await widget.driveService.listCloudRoms();
      if (mounted) setState(() => _cloudRoms = list);
    } catch (e) {
      if (!silent && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Errore elenco Google Drive: ${e.toString().replaceFirst("Exception: ", "")}')),
        );
      }
    } finally {
      if (mounted) setState(() => _loadingCloudList = false);
    }
  }

  Future<void> _uploadLocalRomToDrive(LocalRomEntry rom, {bool silentSuccess = false}) async {
    if (!widget.driveService.isConnected) return;
    if (_transferProgress.containsKey(rom.romSha256)) return;
    setState(() {
      _transferProgress[rom.romSha256] = 0.05;
      _transferLabel[rom.romSha256] = 'Compressione...';
    });
    try {
      final uploaded = await widget.driveService.uploadRom(
        rom,
        onProgress: (p) {
          if (!mounted) return;
          setState(() {
            _transferProgress[rom.romSha256] = p;
            _transferLabel[rom.romSha256] = p < 0.22
                ? 'Compressione...'
                : 'Caricamento ${(p * 100).toStringAsFixed(0)}%';
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _cloudRoms = [
          uploaded,
          ..._cloudRoms.where((c) => c.romSha256 != uploaded.romSha256),
        ];
      });
      if (!silentSuccess) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('"${rom.title}" caricato sul tuo Google Drive (${uploaded.compressedSizeLabel})!')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Errore upload Drive per "${rom.title}": $e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _transferProgress.remove(rom.romSha256);
          _transferLabel.remove(rom.romSha256);
        });
      }
    }
  }

  Future<void> _uploadAllMissingToDrive() async {
    final cloudShas = _cloudRoms.map((e) => e.romSha256).toSet();
    final missing = _library.where((r) => !cloudShas.contains(r.romSha256)).toList();
    for (final rom in missing) {
      await _uploadLocalRomToDrive(rom, silentSuccess: true);
    }
    if (mounted && missing.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${missing.length} giochi sincronizzati sul tuo Google Drive!')),
      );
    }
  }

  Future<void> _downloadCloudRom(CloudRomEntry cloudRom) async {
    if (_transferProgress.containsKey(cloudRom.romSha256)) return;
    setState(() {
      _transferProgress[cloudRom.romSha256] = 0.02;
      _transferLabel[cloudRom.romSha256] = 'Download...';
    });
    try {
      final localFile = await widget.driveService.downloadRom(
        cloudRom,
        onProgress: (p) {
          if (!mounted) return;
          setState(() {
            _transferProgress[cloudRom.romSha256] = p;
            _transferLabel[cloudRom.romSha256] = p < 0.82
                ? 'Download ${(p * 100 / 0.82).clamp(0, 100).toStringAsFixed(0)}%'
                : (p < 0.94 ? 'Decompressione...' : 'Verifica SHA-256...');
          });
        },
      );

      String branchId = '';
      String branchName = 'main';
      final Map<String, String?> heads = {};
      if (_session != null) {
        try {
          final mainBranch = await widget.api.upsertGame(
            session: _session!,
            romSha256: cloudRom.romSha256,
            gameCode: cloudRom.gameCode,
            title: cloudRom.title,
          );
          branchId = mainBranch.id;
          branchName = mainBranch.name;
          heads[mainBranch.id] = null; // trigger background pull of latest cloud save on launch
        } catch (_) {}
      }

      final entry = LocalRomEntry(
        romSha256: cloudRom.romSha256,
        title: cloudRom.title,
        gameCode: cloudRom.gameCode,
        romPath: localFile.path,
        activeBranchId: branchId,
        activeBranchName: branchName,
        branchHeadRevisions: heads,
      );

      final updated = List<LocalRomEntry>.from(_library)
        ..removeWhere((e) => e.romSha256 == entry.romSha256)
        ..insert(0, entry);
      await widget.localStore.saveLibrary(updated);
      if (!mounted) return;
      setState(() => _library = updated);
      unawaited(_loadCoverThumbs([entry]));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('"${cloudRom.title}" scaricato e aggiunto ai tuoi giochi!')),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Download fallito: ${e.toString().replaceFirst("Exception: ", "")}')),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _transferProgress.remove(cloudRom.romSha256);
          _transferLabel.remove(cloudRom.romSha256);
        });
      }
    }
  }

  Future<void> _deleteCloudRom(CloudRomEntry cloudRom) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Rimuovere "${cloudRom.title}" da Google Drive?'),
        content: const Text(
          'Verrà rimossa solo la copia ROM sul tuo Google Drive per liberare spazio. '
          'I salvataggi cloud e l\'eventuale ROM locale non vengono toccati.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Annulla')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Rimuovi da Drive'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      await widget.driveService.deleteCloudRom(cloudRom.fileId);
      if (mounted) {
        setState(() => _cloudRoms.removeWhere((c) => c.fileId == cloudRom.fileId));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Errore rimozione: $e')));
      }
    }
  }

  Future<void> _flushOfflineSaves({bool silent = false}) async {
    final session = _session;
    if (session == null) return;
    final res = await widget.syncService.flushPendingQueue(session);
    final refreshed = await widget.localStore.loadLibrary();
    if (!mounted) return;
    setState(() {
      _library = refreshed;
      _pendingOfflineCount = res.remainingCount;
    });
    if (res.syncedCount > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Sincronizzati ${res.syncedCount} salvataggi offline!')),
      );
    } else if (!silent && res.remainingCount > 0 && res.firstConflict == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Server non raggiungibile — i salvataggi restano al sicuro in locale.')),
      );
    }
    if (res.firstConflict != null && mounted) {
      final choice = await showDialog<ConflictResolutionChoice>(
        context: context,
        builder: (_) => ConflictDialog(conflict: res.firstConflict!),
      );
      if (choice == null) return;
      if (choice.action == ConflictAction.keepRemote) {
        await widget.syncService.resolveKeepRemote(session, res.firstConflict!);
      } else if (choice.action == ConflictAction.keepLocal) {
        await widget.syncService.resolveKeepLocal(session, res.firstConflict!);
      } else if (choice.action == ConflictAction.forkNewBranch) {
        await widget.syncService.resolveForkToNewBranch(
          session: session,
          conflict: res.firstConflict!,
          newBranchName: choice.newBranchName ?? 'offline-branch',
        );
      }
      final q = await widget.localStore.loadPendingQueue();
      q.removeWhere((p) =>
          p.romSha256 == res.firstConflict!.romSha256 &&
          p.branchId == res.firstConflict!.branchId);
      await widget.localStore.savePendingQueue(q);
      if (mounted) setState(() => _pendingOfflineCount = q.length);
    }
  }

  @override
  void dispose() {
    _presenceSub?.cancel();
    super.dispose();
  }

  Future<void> _importRom() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['gba'],
    );
    final path = result?.files.single.path;
    if (path == null) return;

    final bytes = await File(path).readAsBytes();
    final header = parseGbaRomHeader(bytes, fallbackName: result!.files.single.name);

    String branchId = '';
    String branchName = 'main';
    final Map<String, String?> heads = {};

    if (_session != null) {
      try {
        final mainBranch = await widget.api.upsertGame(
          session: _session!,
          romSha256: header.sha256Hex,
          gameCode: header.gameCode,
          title: header.title,
        );
        branchId = mainBranch.id;
        branchName = mainBranch.name;
        heads[mainBranch.id] = mainBranch.headRevisionId;
      } catch (_) {}
    }

    final entry = LocalRomEntry(
      romSha256: header.sha256Hex,
      title: header.title,
      gameCode: header.gameCode,
      romPath: path,
      activeBranchId: branchId,
      activeBranchName: branchName,
      branchHeadRevisions: heads,
    );

    final updated = List<LocalRomEntry>.from(_library)
      ..removeWhere((e) => e.romSha256 == entry.romSha256)
      ..insert(0, entry);
    await widget.localStore.saveLibrary(updated);
    if (mounted) setState(() => _library = updated);
    unawaited(_loadCoverThumbs([entry]));

    // Auto-backup compressed ROM to user's Google Drive when connected
    if (widget.driveService.isConnected) {
      unawaited(_uploadLocalRomToDrive(entry, silentSuccess: false));
    }
  }

  Future<void> _openAuth() async {
    final current = _session;
    if (current != null) {
      final isCloud = SupabaseConfig.isSupabaseUrl(current.serverUrl);
      final action = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.verified_user_outlined, color: AppColors.accent),
              SizedBox(width: 8),
              Text('Account Sync'),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Email: ${current.email}', style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              Text(
                isCloud
                    ? 'Modalità: Cloud Globale (Supabase)\nSincronizza salvataggi e branch da qualsiasi rete (Wi-Fi / 4G / 5G).'
                    : 'Modalità: Self-hosted LAN\nServer: ${current.serverUrl}',
                style: const TextStyle(fontSize: 13, color: Colors.white70),
              ),
            ],
          ),
          actions: [
            if (Platform.isLinux || Platform.isWindows)
              TextButton(
                onPressed: () => Navigator.pop(ctx, 'lan_qr'),
                child: const Text('QR Server LAN'),
              ),
            if (isCloud)
              TextButton(
                onPressed: () => Navigator.pop(ctx, 'delete_account'),
                child: const Text('Elimina account e dati', style: TextStyle(color: Colors.redAccent)),
              ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'logout'),
              child: const Text('Disconnetti'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'switch'),
              child: const Text('Cambia account'),
            ),
          ],
        ),
      );
      if (!mounted || action == null) return;
      if (action == 'lan_qr') {
        await _showServerConfigQrOnDesktop();
        return;
      }
      if (action == 'delete_account') {
        final confirm = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.warning_amber_rounded, color: Colors.redAccent),
                SizedBox(width: 8),
                Text('Eliminare definitivamente l\'account?'),
              ],
            ),
            content: Text(
              'Questa operazione rimuove per sempre l\'account "${current.email}" '
              'e TUTTI i salvataggi, branch e screenshot dal cloud Supabase.\n\n'
              'I file locali su questo dispositivo e le ROM sul tuo Google Drive non verranno toccati.',
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Annulla')),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Elimina per sempre'),
              ),
            ],
          ),
        );
        if (confirm != true || !mounted) return;
        try {
          await widget.api.deleteAccount(current);
          widget.presenceService.disconnect();
          await widget.localStore.clearSession();
          if (mounted) {
            setState(() {
              _session = null;
              _remoteActive = [];
            });
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Account e dati cloud eliminati definitivamente.')),
            );
          }
        } catch (e) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Errore eliminazione account: ${e.toString().replaceFirst("Exception: ", "")}')),
            );
          }
        }
        return;
      }
      if (action == 'logout') {
        widget.presenceService.disconnect();
        await widget.localStore.clearSession();
        if (mounted) {
          setState(() {
            _session = null;
            _remoteActive = [];
          });
        }
        return;
      }
    }

    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => AuthScreen(
          api: widget.api,
          driveService: widget.driveService,
          initialServerUrl: _session?.serverUrl ?? SupabaseConfig.defaultUrl,
          onAuthenticated: (session, {GoogleDriveSession? driveSession}) async {
            await widget.localStore.saveSession(session);
            widget.api.rememberSession(session);
            widget.presenceService.connect(session);
            _presenceSub?.cancel();
            _presenceSub = widget.presenceService.activeSessionsStream.listen((list) {
              if (mounted) setState(() => _remoteActive = list);
            });
            if (mounted) {
              setState(() {
                _session = session;
                if (driveSession != null) {
                  _driveSession = driveSession;
                }
              });
              Navigator.pop(context);
              if (driveSession != null) {
                unawaited(_refreshCloudRoms(silent: true));
              }
            }
          },
        ),
      ),
    );
  }

  Future<void> _continueHereFromPhone(RemoteActiveSession remote) async {
    final session = _session;
    if (session == null) return;

    final matching = _library.where((e) => e.romSha256 == remote.romSha256).toList();
    if (matching.isEmpty) {
      final cloudMatch = _cloudRoms.where((c) => c.romSha256 == remote.romSha256).toList();
      if (cloudMatch.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Scarica prima "${remote.gameTitle}" dalla sezione Google Drive qui sotto, poi ripremi Continua qui!',
            ),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Importa prima la ROM locale "${remote.gameTitle}" su questo PC (o caricala su Google Drive dal telefono).',
            ),
          ),
        );
      }
      return;
    }

    final rom = matching.first;
    final token = UdpControllerReceiver.generateSessionToken();
    final receiver = UdpControllerReceiver(
      expectedSessionToken: token,
      onButtonsChanged: (_) {},
    );
    final udpPort = await receiver.start();
    final lanIps = await UdpControllerReceiver.discoverLocalLanIPv4();

    final readyFuture = widget.presenceService.handoffReady
        .firstWhere((ev) => ev.romSha256 == remote.romSha256)
        .timeout(const Duration(seconds: 12));

    widget.presenceService.requestHandoff(
      targetDeviceId: remote.deviceId,
      pcLanIps: lanIps,
      udpPort: udpPort,
      udpSessionToken: token,
    );

    try {
      final ready = await readyFuture;
      final savBytes = await widget.api.downloadSav(session, ready.revisionId);
      if (!mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => EmulatorScreen(
            rom: rom,
            session: session,
            localStore: widget.localStore,
            api: widget.api,
            syncService: widget.syncService,
            presenceService: widget.presenceService,
            initialSavOverride: savBytes,
            attachedUdpReceiver: receiver,
          ),
        ),
      );
    } catch (e) {
      receiver.stop();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Handoff scaduto o fallito: $e')),
        );
      }
    }
  }

  Future<void> _updateServerUrl(String newUrl) async {
    final s = _session;
    if (s == null) return;
    final updated = s.copyWith(serverUrl: newUrl);
    await widget.localStore.saveSession(updated);
    widget.api.rememberSession(updated);
    widget.presenceService.connect(updated);
    if (mounted) setState(() => _session = updated);
    unawaited(_flushOfflineSaves(silent: true));
  }

  Future<void> _showServerConfigQrOnDesktop() async {
    final ips = await UdpControllerReceiver.discoverLocalLanIPv4();
    if (!mounted) return;
    if (ips.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nessun IP LAN rilevato su questo PC.')),
      );
      return;
    }
    var selectedIp = ips.first;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final url = 'http://$selectedIp:8080';
          final qrData = QrServerConfigPayload(
            serverUrl: url,
            label: Platform.localHostname,
          ).encode();
          return AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.qr_code_2, color: AppColors.accent),
                SizedBox(width: 8),
                Text('QR Server LAN per Telefono'),
              ],
            ),
            content: SizedBox(
              width: 340,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Inquadra dal telefono per aggiornare subito l\'indirizzo del server LAN:',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13),
                  ),
                  if (ips.length > 1) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      alignment: WrapAlignment.center,
                      children: ips
                          .map((ip) => ChoiceChip(
                                label: Text(ip, style: const TextStyle(fontSize: 11)),
                                selected: selectedIp == ip,
                                onSelected: (_) => setDialogState(() => selectedIp = ip),
                              ))
                          .toList(),
                    ),
                  ],
                  const SizedBox(height: 14),
                  Container(
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    padding: const EdgeInsets.all(14),
                    child: QrImageView(
                      data: qrData,
                      size: 210,
                      errorCorrectionLevel: QrErrorCorrectLevel.M,
                    ),
                  ),
                  const SizedBox(height: 10),
                  SelectableText(
                    url,
                    style: const TextStyle(fontWeight: FontWeight.bold, color: AppColors.accent),
                  ),
                ],
              ),
            ),
            actions: [
              FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Chiudi')),
            ],
          );
        },
      ),
    );
  }

  void _showLicenses() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Licenze Open Source'),
        content: const Text(
          'GBA LinkSync integra il core di emulazione mGBA 0.10.5 (Copyright Jeffrey Pfau), '
          'rilasciato sotto Mozilla Public License 2.0 (MPL-2.0).\n\n'
          'Nessuna ROM o BIOS proprietario è incluso o ospitato sui server di GBA LinkSync; '
          'il sync opzionale delle ROM utilizza esclusivamente lo spazio Google Drive personale dell\'utente.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Chiudi')),
        ],
      ),
    );
  }

  Future<void> _launchGame(LocalRomEntry rom) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => EmulatorScreen(
          rom: rom,
          session: _session,
          localStore: widget.localStore,
          api: widget.api,
          syncService: widget.syncService,
          presenceService: widget.presenceService,
        ),
      ),
    );
    final refreshed = await widget.localStore.loadLibrary();
    final pending = await widget.localStore.loadPendingQueue();
    if (mounted) {
      setState(() {
        _library = refreshed;
        _pendingOfflineCount = pending.length;
      });
    }
    unawaited(_loadCoverThumbs(refreshed));
    if (_session != null && pending.isNotEmpty) {
      unawaited(_flushOfflineSaves(silent: true));
    }
  }

  Future<void> _openBranchesFor(LocalRomEntry rom) async {
    final switched = await Navigator.push<BranchInfo>(
      context,
      MaterialPageRoute(
        builder: (_) => BranchManagerScreen(
          session: _session,
          rom: rom,
          api: widget.api,
          syncService: widget.syncService,
        ),
      ),
    );
    if (switched != null) {
      final refreshed = await widget.localStore.loadLibrary();
      if (mounted) setState(() => _library = refreshed);
      unawaited(_loadCoverThumbs(refreshed));
    }
  }

  List<Color> _coverGradientFor(String sha) {
    final seed = int.tryParse(sha.substring(0, 6), radix: 16) ?? 0x26A69A;
    final hue1 = (seed % 360).toDouble();
    final hue2 = ((seed ~/ 7) % 360).toDouble();
    return [
      HSLColor.fromAHSL(1.0, hue1, 0.58, 0.24).toColor(),
      HSLColor.fromAHSL(1.0, hue2, 0.65, 0.16).toColor(),
    ];
  }

  String _platformLabel(String platform) {
    switch (platform) {
      case 'linux':
        return 'PC Linux';
      case 'windows':
        return 'PC Windows';
      case 'android':
        return 'Android';
      default:
        return 'Altro dispositivo';
    }
  }

  Widget _buildDriveSyncBanner() {
    final ds = _driveSession;
    if (ds == null) {
      return Container(
        margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [AppColors.driveBannerStart, AppColors.driveBannerEnd],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: AppColors.accent.withValues(alpha: 0.28)),
        ),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: AppColors.accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(Icons.add_to_drive, color: AppColors.accent, size: 24),
            ),
            const SizedBox(width: 14),
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Sincronizza le tue ROM tra PC e Telefono',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                  ),
                  SizedBox(height: 2),
                  Text(
                    'Collega il tuo Google Drive privato (15 GB gratis): vedrai qui le ROM caricate sugli altri dispositivi pronte da scaricare con 1 click.',
                    style: TextStyle(fontSize: 12, color: Colors.white70),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            FilledButton.icon(
              onPressed: _driveBusy ? null : _connectGoogleDrive,
              icon: _driveBusy
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.cloud_outlined, size: 18),
              label: const Text('Collega Drive'),
            ),
          ],
        ),
      );
    }

    final totalMb = _cloudRoms.fold<int>(0, (sum, c) => sum + c.compressedBytes) / (1024 * 1024);
    final cloudShas = _cloudRoms.map((e) => e.romSha256).toSet();
    final missingCount = _library.where((r) => !cloudShas.contains(r.romSha256)).length;

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.driveBannerStart,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.accent.withValues(alpha: 0.25)),
      ),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        alignment: WrapAlignment.spaceBetween,
        spacing: 10,
        runSpacing: 8,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_done, color: AppColors.accent, size: 20),
              const SizedBox(width: 10),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    ds.email.isNotEmpty ? 'Google Drive • ${ds.email}' : 'Google Drive collegato',
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                  ),
                  Text(
                    '${_cloudRoms.length} ROM nel tuo Drive (${totalMb.toStringAsFixed(1)} MB compressi)',
                    style: const TextStyle(fontSize: 11, color: Colors.white60),
                  ),
                ],
              ),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (missingCount > 0)
                FilledButton.tonalIcon(
                  onPressed: _uploadAllMissingToDrive,
                  icon: const Icon(Icons.cloud_upload_outlined, size: 16),
                  label: Text('Carica $missingCount su Drive', style: const TextStyle(fontSize: 12)),
                ),
              IconButton(
                tooltip: 'Aggiorna elenco ROM da Google Drive',
                icon: _loadingCloudList
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh, size: 20),
                onPressed: _loadingCloudList ? null : () => _refreshCloudRoms(),
              ),
              IconButton(
                tooltip: 'Disconnetti Google Drive',
                icon: const Icon(Icons.link_off, size: 19, color: Colors.white60),
                onPressed: _disconnectGoogleDrive,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildGameCover({
    required String romSha256,
    required String gameCode,
    Uint8List? thumb,
    bool isCloudOnly = false,
  }) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        width: 108,
        height: 72,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (thumb != null)
              Image.memory(
                thumb,
                fit: BoxFit.cover,
                filterQuality: FilterQuality.none,
              )
            else
              Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: _coverGradientFor(romSha256),
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                ),
                child: Icon(
                  isCloudOnly ? Icons.cloud_download_outlined : Icons.videogame_asset_rounded,
                  color: Colors.white.withValues(alpha: 0.72),
                  size: 30,
                ),
              ),
            Positioned(
              left: 6,
              bottom: 6,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(5),
                ),
                child: Text(
                  gameCode.isEmpty ? 'GBA' : gameCode.replaceFirst('AGB-', ''),
                  style: const TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.5,
                    color: AppColors.accent,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLocalRomCard(LocalRomEntry rom) {
    final cloudMatch = _cloudRoms.where((c) => c.romSha256 == rom.romSha256).toList();
    final inDrive = cloudMatch.isNotEmpty;
    final progress = _transferProgress[rom.romSha256];
    final statusText = _transferLabel[rom.romSha256];
    final thumb = _coverThumbs[rom.romSha256];

    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => _launchGame(rom),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  _buildGameCover(
                    romSha256: rom.romSha256,
                    gameCode: rom.gameCode,
                    thumb: thumb,
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          rom.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            _miniBadge(
                              icon: Icons.call_split,
                              label: rom.activeBranchName,
                              color: AppColors.accent,
                            ),
                            if (_driveSession != null)
                              inDrive
                                  ? _miniBadge(
                                      icon: Icons.cloud_done,
                                      label: 'Drive ✓',
                                      color: Colors.lightGreenAccent,
                                    )
                                  : _miniBadge(
                                      icon: Icons.smartphone,
                                      label: 'Solo locale',
                                      color: Colors.white54,
                                    ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (progress != null) ...[
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: LinearProgressIndicator(value: progress, minHeight: 5),
                ),
                if (statusText != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(statusText, style: const TextStyle(fontSize: 11, color: AppColors.accent)),
                  ),
              ],
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () => _launchGame(rom),
                      icon: const Icon(Icons.play_arrow_rounded, size: 20),
                      label: const Text('Gioca'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: () => _openBranchesFor(rom),
                    icon: const Icon(Icons.call_split, size: 17),
                    label: const Text('Branch'),
                  ),
                  if (_driveSession != null && !inDrive && progress == null) ...[
                    const SizedBox(width: 6),
                    IconButton.filledTonal(
                      tooltip: 'Carica questa ROM sul tuo Google Drive',
                      icon: const Icon(Icons.cloud_upload_outlined, size: 19),
                      onPressed: () => _uploadLocalRomToDrive(rom),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCloudOnlyRomCard(CloudRomEntry cloudRom) {
    final progress = _transferProgress[cloudRom.romSha256];
    final statusText = _transferLabel[cloudRom.romSha256];

    return Card(
      color: AppColors.cardCloudSurface,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                _buildGameCover(
                  romSha256: cloudRom.romSha256,
                  gameCode: cloudRom.gameCode,
                  isCloudOnly: true,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        cloudRom.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          _miniBadge(
                            icon: Icons.devices,
                            label: 'Da ${_platformLabel(cloudRom.sourcePlatform)}',
                            color: Colors.cyanAccent,
                          ),
                          _miniBadge(
                            icon: Icons.archive_outlined,
                            label: cloudRom.compressedSizeLabel,
                            color: Colors.amberAccent,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Rimuovi copia da Google Drive',
                  icon: const Icon(Icons.delete_outline, size: 19, color: Colors.white38),
                  onPressed: progress != null ? null : () => _deleteCloudRom(cloudRom),
                ),
              ],
            ),
            if (progress != null) ...[
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(value: progress, minHeight: 6),
              ),
              if (statusText != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(statusText, style: const TextStyle(fontSize: 11, color: Colors.cyanAccent)),
                ),
            ] else ...[
              const SizedBox(height: 10),
              FilledButton.tonalIcon(
                onPressed: () => _downloadCloudRom(cloudRom),
                icon: const Icon(Icons.download_rounded, size: 19),
                label: Text('Scarica (${cloudRom.compressedSizeLabel}) e aggiungi ai giochi'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _miniBadge({
    required IconData icon,
    required String label,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: color),
          ),
        ],
      ),
    );
  }

  Widget _buildResponsiveCardGrid(List<Widget> cards, double width) {
    final cols = width >= 1100 ? 3 : (width >= 700 ? 2 : 1);
    if (cols == 1) {
      return Column(
        children: cards
            .map((c) => Padding(padding: const EdgeInsets.only(bottom: 10), child: c))
            .toList(),
      );
    }
    final rows = <Widget>[];
    for (var i = 0; i < cards.length; i += cols) {
      final slice = cards.skip(i).take(cols).toList();
      rows.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var j = 0; j < cols; j++) ...[
                if (j > 0) const SizedBox(width: 10),
                Expanded(child: j < slice.length ? slice[j] : const SizedBox.shrink()),
              ],
            ],
          ),
        ),
      );
    }
    return Column(children: rows);
  }

  @override
  Widget build(BuildContext context) {
    final localShas = _library.map((e) => e.romSha256).toSet();
    final cloudOnlyRoms = _cloudRoms.where((c) => !localShas.contains(c.romSha256)).toList();

    return Scaffold(
      appBar: AppBar(
        backgroundColor: AppColors.surfaceBar,
        title: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [AppColors.primary, AppColors.pinkHighlight],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(10),
                boxShadow: [
                  BoxShadow(
                    color: AppColors.primary.withValues(alpha: 0.4),
                    blurRadius: 10,
                  ),
                ],
              ),
              child: const Icon(Icons.sports_esports, color: Colors.white, size: 18),
            ),
            const SizedBox(width: 10),
            const Text('GBA LinkSync', style: TextStyle(fontWeight: FontWeight.bold)),
          ],
        ),
        actions: [
          if ((Platform.isLinux || Platform.isWindows) &&
              _session != null &&
              !SupabaseConfig.isSupabaseUrl(_session!.serverUrl))
            IconButton(
              tooltip: 'Mostra QR indirizzo Server LAN per il telefono',
              icon: const Icon(Icons.qr_code_2),
              onPressed: _showServerConfigQrOnDesktop,
            ),
          if (Platform.isAndroid)
            IconButton(
              tooltip: 'Usa telefono come Joystick PC (QR / PIN)',
              icon: const Icon(Icons.sports_esports_outlined),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => QrApproveScannerScreen(
                    api: widget.api,
                    session: _session,
                    controllerModeOnly: true,
                    onServerUrlUpdated: _updateServerUrl,
                  ),
                ),
              ),
            ),
          if (Platform.isAndroid || _session != null)
            IconButton(
              tooltip: 'Scanner QR Universale (Login PC / Joystick / Server)',
              icon: const Icon(Icons.qr_code_scanner),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => QrApproveScannerScreen(
                    api: widget.api,
                    session: _session,
                    onServerUrlUpdated: _updateServerUrl,
                  ),
                ),
              ),
            ),
          IconButton(
            tooltip: _session == null ? 'Accedi / QR Login' : 'Account (${_session!.email})',
            icon: Icon(
              _session == null ? Icons.login : Icons.verified_user_outlined,
              color: _session != null ? AppColors.accent : null,
            ),
            onPressed: _openAuth,
          ),
          IconButton(
            tooltip: 'Licenze Open Source (mGBA MPL-2.0)',
            icon: const Icon(Icons.info_outline),
            onPressed: _showLicenses,
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _importRom,
        icon: const Icon(Icons.folder_open),
        label: const Text('Importa ROM .gba'),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : LayoutBuilder(
              builder: (context, constraints) => RefreshIndicator(
                onRefresh: () async {
                  await _refreshCloudRoms(silent: false);
                  if (_session != null) await _flushOfflineSaves(silent: true);
                },
                child: ListView(
                  padding: const EdgeInsets.only(bottom: 92),
                  children: [
                    if (_pendingOfflineCount > 0 && _session != null)
                      MaterialBanner(
                        backgroundColor: Colors.amber.shade900.withValues(alpha: 0.4),
                        leading: const Icon(Icons.cloud_off, color: Colors.amberAccent),
                        content: Text(
                          '$_pendingOfflineCount salvataggi fatti offline pronti da sincronizzare.',
                        ),
                        actions: [
                          TextButton.icon(
                            onPressed: () => _flushOfflineSaves(),
                            icon: const Icon(Icons.sync),
                            label: const Text('Sincronizza ora'),
                          ),
                        ],
                      ),
                    for (final active in _remoteActive)
                      MaterialBanner(
                        backgroundColor: const Color(0xFF2B1650),
                        leading: const Icon(Icons.sports_esports),
                        content: Text(
                          'Stai giocando a "${active.gameTitle}" su ${active.platform}. Vuoi continuare qui e usare il telefono come joystick?',
                        ),
                        actions: [
                          FilledButton.icon(
                            onPressed: () => _continueHereFromPhone(active),
                            icon: const Icon(Icons.cast_connected),
                            label: const Text('Continua qui'),
                          ),
                        ],
                      ),
                    _buildDriveSyncBanner(),
                    // Section 1: Local installed games
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                      child: Row(
                        children: [
                          const Icon(Icons.videogame_asset, size: 18, color: AppColors.accent),
                          const SizedBox(width: 8),
                          Text(
                            'I tuoi giochi (${_library.length})',
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: _library.isEmpty
                          ? Container(
                              padding: const EdgeInsets.all(28),
                              decoration: BoxDecoration(
                                color: AppColors.cardSurface,
                                borderRadius: BorderRadius.circular(18),
                                border: Border.all(color: Colors.white10),
                              ),
                              child: const Column(
                                children: [
                                  Icon(Icons.sports_esports_outlined, size: 42, color: Colors.white30),
                                  SizedBox(height: 10),
                                  Text(
                                    'Nessuna ROM su questo dispositivo.\n'
                                    'Premi "Importa ROM .gba" oppure collega Google Drive per scaricare i giochi dagli altri tuoi dispositivi.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(color: Colors.white70, fontSize: 13),
                                  ),
                                ],
                              ),
                            )
                          : _buildResponsiveCardGrid(
                              _library.map(_buildLocalRomCard).toList(),
                              constraints.maxWidth,
                            ),
                    ),
                    // Section 2: Cloud-only ROMs on user's Google Drive (PC <-> Phone!)
                    if (cloudOnlyRoms.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
                        child: Row(
                          children: [
                            const Icon(Icons.cloud_download, size: 18, color: Colors.cyanAccent),
                            const SizedBox(width: 8),
                            Text(
                              'Disponibili sul tuo Google Drive (${cloudOnlyRoms.length})',
                              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                            ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        child: _buildResponsiveCardGrid(
                          cloudOnlyRoms.map(_buildCloudOnlyRomCard).toList(),
                          constraints.maxWidth,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
    );
  }
}
