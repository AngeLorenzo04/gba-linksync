import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../config/supabase_config.dart';
import '../data/local_store.dart';
import '../emulator/gba_keys.dart';
import '../models/models.dart';
import '../services/api_client.dart';
import '../services/controller_udp.dart';
import '../services/presence_service.dart';
import '../services/qr_protocol.dart';
import '../services/sync_service.dart';
import 'auth_screen.dart';
import 'branch_manager_screen.dart';
import 'conflict_dialog.dart';
import 'emulator_screen.dart';

class LibraryScreen extends StatefulWidget {
  final LocalStore localStore;
  final ApiClient api;
  final SyncService syncService;
  final PresenceService presenceService;

  const LibraryScreen({
    super.key,
    required this.localStore,
    required this.api,
    required this.syncService,
    required this.presenceService,
  });

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  AuthSession? _session;
  List<LocalRomEntry> _library = [];
  List<RemoteActiveSession> _remoteActive = [];
  int _pendingOfflineCount = 0;
  StreamSubscription<List<RemoteActiveSession>>? _presenceSub;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    final session = await widget.localStore.loadSession();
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
        _library = lib;
        _pendingOfflineCount = pending.length;
        _loading = false;
      });
    }
    if (session != null && pending.isNotEmpty) {
      unawaited(_flushOfflineSaves(silent: true));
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
              Icon(Icons.verified_user_outlined, color: Colors.tealAccent),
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
                    ? 'Modalità: Cloud Globale (Supabase)\nSincronizza da qualsiasi rete (Wi-Fi / 4G / 5G).'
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
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'logout'),
              child: const Text('Disconnetti', style: TextStyle(color: Colors.redAccent)),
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
          initialServerUrl: _session?.serverUrl ?? SupabaseConfig.defaultUrl,
          onAuthenticated: (session) async {
            await widget.localStore.saveSession(session);
            widget.api.rememberSession(session);
            widget.presenceService.connect(session);
            _presenceSub?.cancel();
            _presenceSub = widget.presenceService.activeSessionsStream.listen((list) {
              if (mounted) setState(() => _remoteActive = list);
            });
            if (mounted) {
              setState(() => _session = session);
              Navigator.pop(context);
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
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Importa prima la ROM locale "${remote.gameTitle}" su questo PC (le ROM restano solo in locale).',
          ),
        ),
      );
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
    final updated = AuthSession(
      serverUrl: newUrl,
      accessToken: s.accessToken,
      refreshToken: s.refreshToken,
      userId: s.userId,
      email: s.email,
      deviceId: s.deviceId,
      deviceName: s.deviceName,
      platform: s.platform,
    );
    await widget.localStore.saveSession(updated);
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
                Icon(Icons.qr_code_2, color: Colors.tealAccent),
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
                    'Inquadra dal telefono per aggiornare subito l\'indirizzo del server quando cambi Wi-Fi o Hotspot:',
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
                    style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.tealAccent),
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
          'Nessuna ROM o BIOS proprietario è incluso o trasmesso ai server.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Chiudi')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('GBA LinkSync'),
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
            icon: Icon(_session == null ? Icons.login : Icons.verified_user_outlined),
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
          : Column(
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
                // "Continua qui" handoff banner when another device on the same account is playing
                for (final active in _remoteActive)
                  MaterialBanner(
                    backgroundColor: Colors.teal.shade900,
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
                Expanded(
                  child: _library.isEmpty
                      ? const Center(
                          child: Padding(
                            padding: EdgeInsets.all(24),
                            child: Text(
                              'Nessuna ROM locale importata.\n'
                              'Premi "Importa ROM .gba" per iniziare — le ROM restano solo sul tuo dispositivo, '
                              'nel cloud viaggiano solo i salvataggi .sav e i tuoi branch.',
                              textAlign: TextAlign.center,
                            ),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.all(12),
                          itemCount: _library.length,
                          itemBuilder: (_, idx) {
                            final rom = _library[idx];
                            return Card(
                              child: ListTile(
                                leading: const CircleAvatar(child: Icon(Icons.videogame_asset)),
                                title: Text(rom.title, style: const TextStyle(fontWeight: FontWeight.bold)),
                                subtitle: Text(
                                  '${rom.gameCode.isEmpty ? "GBA" : rom.gameCode} • Branch: ${rom.activeBranchName}',
                                ),
                                trailing: Wrap(
                                  spacing: 8,
                                  children: [
                                    OutlinedButton.icon(
                                      onPressed: () async {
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
                                        }
                                      },
                                      icon: const Icon(Icons.call_split, size: 18),
                                      label: const Text('Branch'),
                                    ),
                                    FilledButton.icon(
                                      onPressed: () async {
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
                                        if (_session != null && pending.isNotEmpty) {
                                          unawaited(_flushOfflineSaves(silent: true));
                                        }
                                      },
                                      icon: const Icon(Icons.play_arrow),
                                      label: const Text('Gioca'),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
    );
  }
}
