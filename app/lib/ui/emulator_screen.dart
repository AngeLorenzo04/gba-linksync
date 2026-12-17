import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../data/local_store.dart';
import '../emulator/gba_keys.dart';
import '../emulator/mgba_ffi.dart';
import '../models/models.dart';
import '../services/api_client.dart';
import '../services/controller_udp.dart';
import '../services/desktop_window.dart';
import '../services/presence_service.dart';
import '../services/qr_protocol.dart';
import '../services/sync_service.dart';
import 'app_theme.dart';
import 'branch_manager_screen.dart';
import 'conflict_dialog.dart';
import 'controller_view.dart';

class EmulatorScreen extends StatefulWidget {
  final LocalRomEntry rom;
  final AuthSession? session;
  final LocalStore localStore;
  final ApiClient api;
  final SyncService syncService;
  final PresenceService presenceService;
  final Uint8List? initialSavOverride;
  final UdpControllerReceiver? attachedUdpReceiver;

  const EmulatorScreen({
    super.key,
    required this.rom,
    required this.session,
    required this.localStore,
    required this.api,
    required this.syncService,
    required this.presenceService,
    this.initialSavOverride,
    this.attachedUdpReceiver,
  });

  @override
  State<EmulatorScreen> createState() => _EmulatorScreenState();
}

class _EmulatorScreenState extends State<EmulatorScreen>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  static const double _gbaFrameMs = 1000.0 / 59.7275;

  late LocalRomEntry _rom;
  MgbaEmulator? _emu;
  Ticker? _ticker;
  Duration _lastTick = Duration.zero;
  double _frameAccumulatorMs = 0;
  int _frameSkipCounter = 0;
  bool _halfRate120HzToggle = false;

  // Emulation tuning parameters: targetFps 0 = MAX (Turbo uncapped)
  // Desktop defaults to 120 FPS (snappy high-FPS play); Android defaults to 60 FPS (battery friendly)
  int _targetFps = Platform.isAndroid ? 60 : 120;
  int _frameSkip = 0;
  bool _smoothFilter = false;
  bool _showFps = true;
  bool _audioMuted = false;
  double _audioVolume = 0.85;
  double _controlsOpacity = 0.72;
  bool _turboTabHeld = false;
  bool _isFullscreen = false;
  bool _fullscreenHudVisible = false;

  // Non-blocking background cloud update banner (when offline-first boot finds a newer cloud save)
  BranchInfo? _newerCloudBranch;

  // Double-buffered RGBA fallback buffers (used on Android/Windows); Linux uses zero-copy native GPU Texture
  final Uint8List _rgbaBufA = Uint8List(gbaRgbaSize);
  final Uint8List _rgbaBufB = Uint8List(gbaRgbaSize);
  bool _useBufA = true;
  int _inFlightDecodes = 0;
  int? _nativeTextureId;
  bool _usingNativeLoop = false;
  Timer? _nativeFpsTimer;
  final ValueNotifier<ui.Image?> _frameNotifier = ValueNotifier<ui.Image?>(null);
  final ValueNotifier<double> _fpsNotifier = ValueNotifier<double>(0.0);
  final ValueNotifier<int> _touchVisualMask = ValueNotifier<int>(0);
  int _fpsFrameCount = 0;
  DateTime _fpsWindowStart = DateTime.now();

  bool _paused = false;
  bool _fastForwardHeld = false;
  bool _syncInFlight = false;
  String? _initError;
  String _syncToast = '';
  Timer? _toastTimer;
  DateTime _sessionStart = DateTime.now();

  // Ultra-lightweight native C FNV-1a auto-save watcher
  Timer? _autoSaveWatcher;
  int _lastSavedSramHash = 0;

  int _localDpadMask = 0;
  int _localButtonsMask = 0;
  int _remoteKeyMask = 0;
  bool _remoteControllerConnected = false;

  UdpControllerReceiver? _udpReceiver;
  bool _ownsUdpReceiver = false;
  StreamSubscription<HandoffRequestEvent>? _handoffSub;
  final FocusNode _focusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    _rom = widget.rom;
    WidgetsBinding.instance.addObserver(this);
    if (!Platform.isAndroid) {
      HardwareKeyboard.instance.addHandler(_onHardwareKey);
    }
    if (Platform.isAndroid) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
    _loadSavedPrefs();
    _bootEmulator();
  }

  Future<void> _loadSavedPrefs() async {
    final prefs = await widget.localStore.loadPrefs();
    final savedFps = prefs['target_fps'];
    final savedSmooth = prefs['smooth_filter'];
    final savedMuted = prefs['audio_muted'];
    final savedVol = prefs['audio_volume'];
    if (!mounted) return;
    setState(() {
      if (savedFps is int) _targetFps = savedFps;
      if (savedSmooth is bool) _smoothFilter = savedSmooth;
      if (savedMuted is bool) _audioMuted = savedMuted;
      if (savedVol is num) _audioVolume = savedVol.toDouble().clamp(0.0, 1.0);
    });
    _syncAudioConfig();
    _syncNativeLoopConfig();
  }

  void _syncAudioConfig() {
    final emu = _emu;
    if (emu == null) return;
    emu.setAudioVolume((_audioMuted || _paused) ? 0.0 : _audioVolume);
  }

  Future<void> _toggleAudioMute() async {
    setState(() => _audioMuted = !_audioMuted);
    _syncAudioConfig();
    final prefs = await widget.localStore.loadPrefs();
    prefs['audio_muted'] = _audioMuted;
    await widget.localStore.savePrefs(prefs);
  }

  Future<void> _setAudioVolume(double vol) async {
    final clamped = vol.clamp(0.0, 1.0);
    setState(() {
      _audioVolume = clamped;
      if (clamped > 0 && _audioMuted) _audioMuted = false;
    });
    _syncAudioConfig();
    final prefs = await widget.localStore.loadPrefs();
    prefs['audio_volume'] = _audioVolume;
    prefs['audio_muted'] = _audioMuted;
    await widget.localStore.savePrefs(prefs);
  }

  int _computeEffectiveNativeTargetFps() {
    if (_turboTabHeld || _targetFps == 0 || (_fastForwardHeld && _targetFps >= 240)) {
      return 0; // MAX Turbo
    }
    if (_fastForwardHeld) {
      return _targetFps < 240 ? 240 : _targetFps;
    }
    return _targetFps;
  }

  void _syncNativeLoopConfig() {
    _syncAudioConfig();
    if (!_usingNativeLoop) return;
    _emu?.setNativeTargetFps(_computeEffectiveNativeTargetFps());
    _emu?.setNativePaused(_paused);
  }

  Future<void> _setTargetFps(int fps) async {
    setState(() => _targetFps = fps);
    _syncNativeLoopConfig();
    final prefs = await widget.localStore.loadPrefs();
    prefs['target_fps'] = fps;
    await widget.localStore.savePrefs(prefs);
  }

  Future<void> _toggleFullscreen([bool? force]) async {
    final next = force ?? !_isFullscreen;
    if (next == _isFullscreen) return;
    setState(() {
      _isFullscreen = next;
      _fullscreenHudVisible = false;
    });
    await DesktopWindow.setFullscreen(next);
  }

  void _showSyncToast(String msg) {
    _toastTimer?.cancel();
    if (!mounted) return;
    setState(() => _syncToast = msg);
    _toastTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _syncToast = '');
    });
  }

  Future<void> _bootEmulator() async {
    try {
      final romFile = File(_rom.romPath);
      if (!await romFile.exists()) {
        setState(() => _initError = 'File ROM non trovato: ${_rom.romPath}');
        return;
      }
      final romBytes = await romFile.readAsBytes();
      final emu = MgbaEmulator();
      if (!emu.loadRomBytes(romBytes)) {
        emu.dispose();
        setState(() => _initError = 'Impossibile caricare la ROM GBA nel core mGBA.');
        return;
      }

      // OFFLINE-FIRST INSTANT BOOT: always load local save immediately (0ms network wait!)
      final branchKey = _rom.activeBranchId.isNotEmpty ? _rom.activeBranchId : _rom.activeBranchName;
      final savBytes = widget.initialSavOverride ??
          await widget.localStore.loadLocalSav(
            _rom.romSha256,
            branchKey,
            fallbackBranchName: _rom.activeBranchName,
          );

      if (savBytes != null && savBytes.isNotEmpty) {
        emu.restoreSram(savBytes);
        emu.reset();
        _lastSavedSramHash = emu.sramHash();
      }

      _emu = emu;
      emu.setAudioVolume(_audioMuted ? 0.0 : _audioVolume);
      emu.setAudioEnabled(true);
      _nativeTextureId = await DesktopWindow.getVideoTextureId();
      _sessionStart = DateTime.now();
      _fpsWindowStart = DateTime.now();

      // Attach or start UDP controller receiver on Linux Desktop
      if (widget.attachedUdpReceiver != null) {
        _udpReceiver = widget.attachedUdpReceiver;
        _udpReceiver!.setHandlers(
          onButtonsChanged: _onRemoteButtons,
          onQuickSaveTriggered: () => _saveAndSyncNow(note: 'Quick Save da Controller'),
          onConnectionStateChanged: (connected) {
            if (mounted) setState(() => _remoteControllerConnected = connected);
          },
        );
        _ownsUdpReceiver = true;
      } else if (Platform.isLinux || Platform.isWindows) {
        // Use a readable 6-digit PIN as session token so manual PIN pairing works too
        final pinToken = 100000 + Random.secure().nextInt(900000);
        final rx = UdpControllerReceiver(
          expectedSessionToken: pinToken,
          onButtonsChanged: _onRemoteButtons,
          onQuickSaveTriggered: () => _saveAndSyncNow(note: 'Quick Save da Controller'),
          onConnectionStateChanged: (connected) {
            if (mounted) setState(() => _remoteControllerConnected = connected);
          },
        );
        await rx.start();
        _udpReceiver = rx;
        _ownsUdpReceiver = true;
      }

      if (widget.session != null) {
        widget.presenceService.announcePlaying(
          romSha256: _rom.romSha256,
          gameTitle: _rom.title,
          branchId: _rom.activeBranchId,
        );
        _handoffSub = widget.presenceService.handoffRequests.listen(_handleIncomingHandoff);
      }

      _autoSaveWatcher = Timer.periodic(const Duration(seconds: 2), (_) => _checkInGameSave());
      final presentPtr = DesktopWindow.presentFrameNativePointer;
      if (_nativeTextureId != null &&
          presentPtr != null &&
          emu.startNativeLoop(
            targetFps: _computeEffectiveNativeTargetFps(),
            presentCallback: presentPtr,
          )) {
        // Dedicated native C pthread runs mGBA decoupled from GTK/Dart UI thread
        // (zero Dart per-frame work, exact CLOCK_MONOTONIC pacing).
        _usingNativeLoop = true;
        _syncNativeLoopConfig();
        _nativeFpsTimer = Timer.periodic(const Duration(milliseconds: 400), (_) {
          if (mounted && _emu != null) {
            _fpsNotifier.value = _emu!.nativeMeasuredFps;
          }
        });
      } else {
        _ticker = createTicker(_onTick)..start();
      }
      if (mounted) setState(() {});

      // Check cloud for a newer save in background without EVER blocking gameplay
      if (widget.initialSavOverride == null && widget.session != null) {
        unawaited(_checkCloudUpdateInBackground());
      }
    } catch (e) {
      if (mounted) setState(() => _initError = 'Errore avvio core mGBA: $e');
    }
  }

  void _onTick(Duration elapsed) {
    final emu = _emu;
    if (emu == null || _paused) {
      _lastTick = elapsed;
      return;
    }

    final dtMs = _lastTick == Duration.zero
        ? _gbaFrameMs
        : (elapsed - _lastTick).inMicroseconds / 1000.0;
    _lastTick = elapsed;

    final isUncapped = _turboTabHeld || _targetFps == 0 || (_fastForwardHeld && _targetFps >= 240);
    final effectiveFps = _fastForwardHeld
        ? (_targetFps < 240 ? 240 : _targetFps)
        : _targetFps;

    _frameSkipCounter++;
    final useNativeTex = _nativeTextureId != null;
    final shouldRender = (useNativeTex || _inFlightDecodes < 2) &&
        (_frameSkip == 0 || (_frameSkipCounter % (_frameSkip + 1) == 0));

    int framesRun = 0;

    if (isUncapped) {
      // Adaptive Turbo budget: run as many PPU-skipped GBA frames as fit inside ~11ms per VSync
      final sw = Stopwatch()..start();
      const maxTurboFrames = 28;
      while (framesRun < maxTurboFrames - 1 && sw.elapsedMicroseconds < 10500) {
        emu.stepFrames(2, renderLast: false);
        framesRun += 2;
      }
      emu.stepFrames(1, renderLast: shouldRender);
      framesRun += 1;
      _frameAccumulatorMs = 0;
    } else if (dtMs >= 13.0 && dtMs <= 21.0 && effectiveFps % 60 == 0 && effectiveFps <= 240) {
      // Exact integer VSync lock on 60Hz monitors (60->1f, 120->2f, 180->3f, 240->4f):
      // eliminates 1-2-1-3 beat judder completely!
      _frameAccumulatorMs = 0;
      framesRun = effectiveFps ~/ 60;
      emu.stepFrames(framesRun, renderLast: shouldRender);
    } else if (dtMs >= 6.5 && dtMs <= 10.5 && (effectiveFps == 60 || effectiveFps == 120 || effectiveFps == 240)) {
      // Exact integer VSync lock on 120Hz OLED displays (e.g. Pixel 9a):
      // 60 FPS -> clean 1-on/1-off cadence; 120 FPS -> 1f/VSync; 240 FPS -> 2f/VSync!
      _frameAccumulatorMs = 0;
      if (effectiveFps == 60) {
        _halfRate120HzToggle = !_halfRate120HzToggle;
        if (!_halfRate120HzToggle) return;
        framesRun = 1;
      } else {
        framesRun = effectiveFps ~/ 120;
      }
      emu.stepFrames(framesRun, renderLast: shouldRender);
    } else {
      final targetStepMs = 1000.0 / effectiveFps;
      _frameAccumulatorMs += dtMs.clamp(0.0, _gbaFrameMs * 2.5);
      final maxBurst = ((effectiveFps / 30.0).ceil()).clamp(2, 24);
      while (_frameAccumulatorMs >= targetStepMs && framesRun < maxBurst) {
        _frameAccumulatorMs -= targetStepMs;
        framesRun++;
      }
      if (framesRun == 0) return;
      emu.stepFrames(framesRun, renderLast: shouldRender);
    }

    if (shouldRender) {
      final presentedNatively = useNativeTex &&
          (Platform.isAndroid
              ? emu.presentAndroidSurface()
              : DesktopWindow.presentFramePointer(emu.videoBufferPointer));
      if (presentedNatively) {
        // Zero-copy native GPU Texture (Linux FlPixelBuffer / Windows PixelBuffer / Android SurfaceTexture)
      } else {
        _inFlightDecodes++;
        final buf = _useBufA ? _rgbaBufA : _rgbaBufB;
        _useBufA = !_useBufA;
        emu.copyRgbaFrameInto(buf);
        ui.decodeImageFromPixels(
          buf,
          gbaWidth,
          gbaHeight,
          ui.PixelFormat.rgba8888,
          (image) {
            _inFlightDecodes = (_inFlightDecodes - 1).clamp(0, 4);
            if (!mounted) {
              image.dispose();
              return;
            }
            final old = _frameNotifier.value;
            _frameNotifier.value = image;
            old?.dispose();
          },
        );
      }
    }

    _fpsFrameCount += framesRun;
    final now = DateTime.now();
    final windowMs = now.difference(_fpsWindowStart).inMilliseconds;
    if (windowMs >= 400) {
      _fpsNotifier.value = (_fpsFrameCount * 1000.0) / windowMs;
      _fpsFrameCount = 0;
      _fpsWindowStart = now;
    }
  }

  Future<void> _checkInGameSave() async {
    final emu = _emu;
    if (emu == null || _paused || _syncInFlight) return;
    final currentHash = emu.sramHash();
    if (currentHash == 0 || currentHash == _lastSavedSramHash) return;
    _lastSavedSramHash = currentHash;
    await _saveAndSyncNow(note: 'Salvataggio in-game');
  }

  void _onRemoteButtons(int mask) {
    _remoteKeyMask = mask & GbaKeys.gbaHardwareMask;
    final remoteFF = (mask & GbaKeys.fastForward) != 0;
    if (remoteFF != _fastForwardHeld) {
      _fastForwardHeld = remoteFF;
      _syncNativeLoopConfig();
    }
    _applyCombinedKeys();
  }

  void _applyCombinedKeys() {
    final local = (_localDpadMask | _localButtonsMask) & GbaKeys.gbaHardwareMask;
    _touchVisualMask.value = local;
    _emu?.setKeys((local | _remoteKeyMask) & GbaKeys.gbaHardwareMask);
  }

  Future<void> _checkCloudUpdateInBackground() async {
    final session = widget.session;
    if (session == null) return;
    try {
      // Flush any queued offline saves first
      await widget.syncService.flushPendingQueue(session);

      final branches = await widget.api.listBranches(
        session,
        _rom.romSha256,
        timeout: const Duration(milliseconds: 2500),
      );
      for (final b in branches) {
        if (b.id == _rom.activeBranchId || b.name == _rom.activeBranchName) {
          final localHead = _rom.branchHeadRevisions[b.id];
          if (b.headRevisionId != null && b.headRevisionId != localHead) {
            if (mounted) setState(() => _newerCloudBranch = b);
          }
          break;
        }
      }
    } catch (_) {
      // Offline / unreachable: stay silently in local offline mode
    }
  }

  Future<void> _applyCloudUpdate() async {
    final session = widget.session;
    final branch = _newerCloudBranch;
    final emu = _emu;
    if (session == null || branch == null || emu == null) return;
    try {
      final sav = await widget.syncService.pullBranchHead(session, _rom, branch);
      if (sav != null && sav.isNotEmpty) {
        emu.restoreSram(sav);
        emu.reset();
        _lastSavedSramHash = emu.sramHash();
      }
      final refreshedLib = await widget.localStore.loadLibrary();
      for (final item in refreshedLib) {
        if (item.romSha256 == _rom.romSha256) {
          _rom = item;
          break;
        }
      }
      if (mounted) setState(() => _newerCloudBranch = null);
      _showSyncToast('Caricato salvataggio Cloud più recente!');
    } catch (e) {
      _showSyncToast('Errore download Cloud: $e');
    }
  }

  /// Fast local-only atomic flush (used on exit/background so leaving a game never blocks offline).
  Future<void> _saveLocalImmediately({String note = ''}) async {
    final emu = _emu;
    if (emu == null) return;
    // Never overwrite local/cloud save with a completely blank (0x00/0xFF) Flash/SRAM buffer
    final hash = emu.sramHash();
    if (hash == 0) return;
    final sram = emu.cloneSram();
    if (sram == null || sram.isEmpty) return;
    _lastSavedSramHash = hash;
    final branchKey = _rom.activeBranchId.isNotEmpty ? _rom.activeBranchId : _rom.activeBranchName;
    await widget.localStore.saveLocalSav(_rom.romSha256, branchKey, sram);
    // Fire-and-forget cloud sync so UI never freezes if offline
    unawaited(_saveAndSyncNow(note: note));
  }

  Future<void> _showPhoneControllerQrDialog() async {
    final rx = _udpReceiver;
    if (rx == null || rx.port == 0) return;
    final ips = await UdpControllerReceiver.discoverLocalLanIPv4();
    if (!mounted) return;
    if (ips.isEmpty) {
      _showSyncToast('Nessun IP LAN trovato sul PC.');
      return;
    }

    var selectedIp = ips.first;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final orderedIps = [selectedIp, ...ips.where((e) => e != selectedIp)];
          final qrData = QrControllerPayload(
            ips: orderedIps,
            port: rx.port,
            token: rx.expectedSessionToken,
            gameTitle: _rom.title,
          ).encode();

          return AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.sports_esports, color: AppColors.accent),
                SizedBox(width: 8),
                Text('Collega Telefono come Joystick'),
              ],
            ),
            content: SizedBox(
              width: 360,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Sul telefono apri lo Scanner QR (o icona Gamepad) e inquadra il QR oppure inserisci il PIN:',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13),
                  ),
                  if (ips.length > 1) ...[
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      alignment: WrapAlignment.center,
                      children: ips.map((ip) {
                        return ChoiceChip(
                          label: Text(ip, style: const TextStyle(fontSize: 11)),
                          selected: selectedIp == ip,
                          onSelected: (_) => setDialogState(() => selectedIp = ip),
                        );
                      }).toList(),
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
                      size: 220,
                      errorCorrectionLevel: QrErrorCorrectLevel.M,
                    ),
                  ),
                  const SizedBox(height: 12),
                  SelectableText(
                    'IP: $selectedIp   •   Porta: ${rx.port}\nPIN: ${rx.expectedSessionToken}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: AppColors.accent,
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton.icon(
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: qrData));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Codice Joystick copiato negli appunti')),
                  );
                },
                icon: const Icon(Icons.copy, size: 16),
                label: const Text('Copia codice'),
              ),
              FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Chiudi')),
            ],
          );
        },
      ),
    );
  }

  Future<void> _handleIncomingHandoff(HandoffRequestEvent event) async {
    if (!mounted) return;
    setState(() => _paused = true);
    _syncNativeLoopConfig();
    _showSyncToast('Handoff verso PC in corso...');

    final revId = await _saveAndSyncNow(note: 'Handoff verso PC');
    if (revId != null && widget.session != null) {
      widget.presenceService.notifyHandoffReady(
        targetDeviceId: event.fromDeviceId,
        revisionId: revId,
        romSha256: _rom.romSha256,
        branchId: _rom.activeBranchId,
      );
      if (event.pcLanIps.isNotEmpty && event.udpPort > 0 && mounted) {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (_) => ControllerViewScreen(
              targetHost: event.pcLanIps.first,
              targetPort: event.udpPort,
              sessionToken: event.udpSessionToken,
              gameTitle: _rom.title,
            ),
          ),
        );
      }
    }
    if (mounted) {
      setState(() => _paused = false);
      _syncNativeLoopConfig();
    }
  }

  Future<String?> _saveAndSyncNow({String note = ''}) async {
    final emu = _emu;
    if (emu == null || _syncInFlight) return null;
    _syncInFlight = true;

    try {
      final hash = emu.sramHash();
      if (hash == 0) {
        if (note == 'Salvataggio manuale') {
          _showSyncToast('Salva prima dal menu interno del gioco (cartuccia vuota).');
        }
        return null;
      }
      final sram = emu.cloneSram();
      if (sram == null || sram.isEmpty) {
        _showSyncToast('Salva prima dal menu interno del gioco (SRAM vuota).');
        return null;
      }
      _lastSavedSramHash = hash;
      final png = await emu.capturePngScreenshotAsync();
      final deltaSec = DateTime.now().difference(_sessionStart).inSeconds;
      _sessionStart = DateTime.now();

      final outcome = await widget.syncService.saveAndSync(
        session: widget.session,
        rom: _rom,
        savBytes: sram,
        screenshotPng: png,
        playtimeDeltaSec: deltaSec,
        note: note,
      );

      final refreshedLib = await widget.localStore.loadLibrary();
      for (final item in refreshedLib) {
        if (item.romSha256 == _rom.romSha256) {
          _rom = item;
          break;
        }
      }

      _showSyncToast(outcome.message);

      if (outcome.status == SyncOutcomeStatus.conflict &&
          outcome.conflict != null &&
          widget.session != null &&
          mounted) {
        final choice = await showDialog<ConflictResolutionChoice>(
          context: context,
          barrierDismissible: false,
          builder: (_) => ConflictDialog(conflict: outcome.conflict!),
        );
        if (choice == null) return null;

        if (choice.action == ConflictAction.keepRemote) {
          final remoteSav = await widget.syncService.resolveKeepRemote(widget.session!, outcome.conflict!);
          emu.restoreSram(remoteSav);
          emu.reset();
          _lastSavedSramHash = emu.sramHash();
          _showSyncToast('Ripristinato salvataggio Cloud.');
          return outcome.conflict!.remoteHead.id;
        } else if (choice.action == ConflictAction.keepLocal) {
          final rev = await widget.syncService.resolveKeepLocal(widget.session!, outcome.conflict!);
          _showSyncToast('Mantenuto salvataggio locale in testa.');
          return rev.id;
        } else if (choice.action == ConflictAction.forkNewBranch) {
          final newBranch = await widget.syncService.resolveForkToNewBranch(
            session: widget.session!,
            conflict: outcome.conflict!,
            newBranchName: choice.newBranchName ?? 'offline-branch',
          );
          setState(() {
            _rom = _rom.copyWith(activeBranchId: newBranch.id, activeBranchName: newBranch.name);
          });
          _showSyncToast('Creato nuovo branch "${newBranch.name}".');
          return newBranch.headRevisionId;
        }
      }
      return outcome.revision?.id;
    } finally {
      _syncInFlight = false;
    }
  }

  Future<void> _openBranches() async {
    _paused = true;
    _syncNativeLoopConfig();
    await _saveAndSyncNow(note: 'Auto-save prima del cambio branch');
    if (!mounted) return;
    if (Platform.isAndroid) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    final switched = await Navigator.push<BranchInfo>(
      context,
      MaterialPageRoute(
        builder: (_) => BranchManagerScreen(
          session: widget.session,
          rom: _rom,
          api: widget.api,
          syncService: widget.syncService,
        ),
      ),
    );
    if (Platform.isAndroid) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
    if (switched != null) {
      final sav = await widget.localStore.loadLocalSav(
        _rom.romSha256,
        switched.id,
        fallbackBranchName: switched.name,
      );
      if (sav != null && _emu != null) {
        _emu!.restoreSram(sav);
        _emu!.reset();
        _lastSavedSramHash = _emu!.sramHash();
      }
      setState(() {
        _rom = _rom.copyWith(activeBranchId: switched.id, activeBranchName: switched.name);
      });
      _showSyncToast('Ramo attivo: ${switched.name}');
    }
    _paused = false;
    _syncNativeLoopConfig();
  }

  void _openEmulationSettings() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Impostazioni Emulazione',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 14),
              const Text('Limite FPS / Velocità (salvato in automatico)', style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  (60, '60 FPS (1x GBA)'),
                  (90, '90 FPS (1.5x)'),
                  (120, '120 FPS (2x)'),
                  (144, '144 FPS (2.4x)'),
                  (240, '240 FPS (4x)'),
                  (0, 'MAX (Turbo)'),
                ].map((pair) {
                  return ChoiceChip(
                    label: Text(pair.$2),
                    selected: _targetFps == pair.$1,
                    onSelected: (_) {
                      _setTargetFps(pair.$1);
                      setSheetState(() {});
                    },
                  );
                }).toList(),
              ),
              const SizedBox(height: 14),
              const Text('Frame Skip', style: TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [(0, '0 (60 FPS)'), (1, '1 (Leggero)'), (2, '2 (Turbo)')].map((pair) {
                  return ChoiceChip(
                    label: Text(pair.$2),
                    selected: _frameSkip == pair.$1,
                    onSelected: (_) {
                      setState(() => _frameSkip = pair.$1);
                      setSheetState(() {});
                    },
                  );
                }).toList(),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Filtro Video Smooth (Bilinear)'),
                subtitle: const Text('Disattivo = Pixel-Perfect nitido'),
                value: _smoothFilter,
                onChanged: (v) {
                  setState(() => _smoothFilter = v);
                  setSheetState(() {});
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Mostra contatore FPS'),
                value: _showFps,
                onChanged: (v) {
                  setState(() => _showFps = v);
                  setSheetState(() {});
                },
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      _audioMuted || _audioVolume == 0
                          ? Icons.volume_off_rounded
                          : Icons.volume_up_rounded,
                      color: _audioMuted ? Colors.white38 : AppColors.accent,
                    ),
                    onPressed: () {
                      _toggleAudioMute();
                      setSheetState(() {});
                    },
                  ),
                  Expanded(
                    child: Text(
                      _audioMuted
                          ? 'Audio disattivato (Muto)'
                          : 'Volume Audio (${(_audioVolume * 100).round()}%)',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
              Slider(
                value: _audioMuted ? 0.0 : _audioVolume,
                min: 0.0,
                max: 1.0,
                divisions: 20,
                onChanged: (v) {
                  _setAudioVolume(v);
                  setSheetState(() {});
                },
              ),
              if (Platform.isAndroid) ...[
                const SizedBox(height: 6),
                Text(
                  'Opacità controlli in orizzontale (${(_controlsOpacity * 100).round()}%)',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Slider(
                  value: _controlsOpacity,
                  min: 0.25,
                  max: 1.0,
                  divisions: 15,
                  onChanged: (v) {
                    setState(() => _controlsOpacity = v);
                    setSheetState(() {});
                  },
                ),
              ],
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _saveAndSyncNow(note: 'Salvataggio manuale');
                    },
                    icon: const Icon(Icons.cloud_upload_outlined),
                    label: const Text('Salva & Sync ora'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _openBranches();
                    },
                    icon: const Icon(Icons.call_split),
                    label: const Text('Branch & Time Machine'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () {
                      _emu?.reset();
                      Navigator.pop(ctx);
                    },
                    icon: const Icon(Icons.restart_alt),
                    label: const Text('Riavvia GBA'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  String get _speedLabel {
    if (_turboTabHeld || _targetFps == 0) return 'MAX';
    if (_fastForwardHeld) return _targetFps < 240 ? '240 FPS' : 'MAX';
    return '$_targetFps FPS';
  }

  void _cycleSpeedPreset() {
    const presets = [60, 90, 120, 144, 240, 0];
    final idx = presets.indexOf(_targetFps);
    _setTargetFps(presets[(idx + 1) % presets.length]);
  }

  bool _onHardwareKey(KeyEvent event) {
    if (!mounted) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;

    if (event is KeyDownEvent) {
      if (event.logicalKey == LogicalKeyboardKey.f11) {
        _toggleFullscreen();
        return true;
      }
      if (event.logicalKey == LogicalKeyboardKey.escape && _isFullscreen) {
        _toggleFullscreen(false);
        return true;
      }
      if (event.logicalKey == LogicalKeyboardKey.keyM) {
        _toggleAudioMute();
        _showSyncToast(
          _audioMuted
              ? 'Audio disattivato'
              : 'Audio attivo (${(_audioVolume * 100).round()}%)',
        );
        return true;
      }
    }

    if (_paused) return false;

    if (event.logicalKey == LogicalKeyboardKey.tab) {
      final down = event is KeyDownEvent || event is KeyRepeatEvent;
      if (_turboTabHeld != down) {
        setState(() => _turboTabHeld = down);
        _syncNativeLoopConfig();
      }
      return true;
    }

    final bit = _mapLogicalKey(event.logicalKey);
    if (bit == null) return false;

    final down = event is KeyDownEvent || event is KeyRepeatEvent;
    if (bit == GbaKeys.fastForward) {
      if (_fastForwardHeld != down) {
        setState(() => _fastForwardHeld = down);
        _syncNativeLoopConfig();
      }
      return true;
    }

    if (down) {
      _localButtonsMask |= bit;
    } else {
      _localButtonsMask &= ~bit;
    }
    _applyCombinedKeys();
    return true;
  }

  KeyEventResult _handleKeyboard(FocusNode _, KeyEvent event) {
    // Desktop keys are handled globally via HardwareKeyboard so AppBar clicks never steal focus
    if (!Platform.isAndroid) return KeyEventResult.ignored;
    final bit = _mapLogicalKey(event.logicalKey);
    if (bit == null) return KeyEventResult.ignored;

    final down = event is KeyDownEvent || event is KeyRepeatEvent;
    if (bit == GbaKeys.fastForward) {
      _fastForwardHeld = down;
      return KeyEventResult.handled;
    }

    if (down) {
      _localButtonsMask |= bit;
    } else {
      _localButtonsMask &= ~bit;
    }
    _applyCombinedKeys();
    return KeyEventResult.handled;
  }

  int? _mapLogicalKey(LogicalKeyboardKey key) {
    if (key == LogicalKeyboardKey.keyZ) return GbaKeys.a;
    if (key == LogicalKeyboardKey.keyX) return GbaKeys.b;
    if (key == LogicalKeyboardKey.keyA) return GbaKeys.l;
    if (key == LogicalKeyboardKey.keyS) return GbaKeys.r;
    if (key == LogicalKeyboardKey.enter) return GbaKeys.start;
    if (key == LogicalKeyboardKey.backspace || key == LogicalKeyboardKey.shiftRight) return GbaKeys.select;
    if (key == LogicalKeyboardKey.arrowRight) return GbaKeys.right;
    if (key == LogicalKeyboardKey.arrowLeft) return GbaKeys.left;
    if (key == LogicalKeyboardKey.arrowUp) return GbaKeys.up;
    if (key == LogicalKeyboardKey.arrowDown) return GbaKeys.down;
    if (key == LogicalKeyboardKey.space) return GbaKeys.fastForward;
    return null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      _emu?.setAudioEnabled(false);
      _saveLocalImmediately(note: 'Auto-save in background');
    } else if (state == AppLifecycleState.resumed) {
      if (!_paused) {
        _syncAudioConfig();
        _emu?.setAudioEnabled(true);
      }
    }
  }

  @override
  void dispose() {
    if (_isFullscreen) {
      DesktopWindow.setFullscreen(false);
    }
    if (!Platform.isAndroid) {
      HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    }
    WidgetsBinding.instance.removeObserver(this);
    if (Platform.isAndroid) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    _toastTimer?.cancel();
    _autoSaveWatcher?.cancel();
    _nativeFpsTimer?.cancel();
    _handoffSub?.cancel();
    _ticker?.dispose();
    _emu?.stopNativeLoop();
    widget.presenceService.announceIdle();
    if (_ownsUdpReceiver) _udpReceiver?.stop();
    _frameNotifier.value?.dispose();
    _frameNotifier.dispose();
    _fpsNotifier.dispose();
    _touchVisualMask.dispose();
    _emu?.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Widget _buildGameScreen({bool borderless = false}) {
    final screenContent = RepaintBoundary(
      child: _nativeTextureId != null
          ? Texture(
              textureId: _nativeTextureId!,
              filterQuality: _smoothFilter ? FilterQuality.medium : FilterQuality.none,
            )
          : ValueListenableBuilder<ui.Image?>(
              valueListenable: _frameNotifier,
              builder: (_, image, _) {
                if (image == null) {
                  return const Center(child: CircularProgressIndicator());
                }
                return RawImage(
                  image: image,
                  fit: BoxFit.contain,
                  filterQuality: _smoothFilter ? FilterQuality.medium : FilterQuality.none,
                );
              },
            ),
    );

    return AspectRatio(
      aspectRatio: gbaWidth / gbaHeight,
      child: borderless
          ? ColoredBox(color: Colors.black, child: screenContent)
          : Container(
              padding: const EdgeInsets.all(1.5),
              decoration: BoxDecoration(
                color: const Color(0xFF0A0812),
                border: Border.all(
                  color: AppColors.accent.withValues(alpha: 0.42),
                  width: 1.5,
                ),
              ),
              child: screenContent,
            ),
    );
  }

  void _setTouchButton(int bit, bool down) {
    final prev = (_localButtonsMask & bit) != 0;
    if (prev == down) return;
    if (down) {
      HapticFeedback.lightImpact();
      _localButtonsMask |= bit;
    } else {
      _localButtonsMask &= ~bit;
    }
    _applyCombinedKeys();
  }

  void _updateCrossDpad(Offset localPos, double size) {
    final center = Offset(size / 2, size / 2);
    final delta = localPos - center;
    const deadzone = 12.0;
    int next = 0;
    if (delta.distance > deadzone) {
      final deg = atan2(delta.dy, delta.dx) * 180 / pi;
      if (deg >= -67.5 && deg <= 67.5) next |= GbaKeys.right;
      if (deg >= 112.5 || deg <= -112.5) next |= GbaKeys.left;
      if (deg >= 22.5 && deg <= 157.5) next |= GbaKeys.down;
      if (deg <= -22.5 && deg >= -157.5) next |= GbaKeys.up;
    }
    if (next != _localDpadMask) {
      if (next != 0) HapticFeedback.selectionClick();
      _localDpadMask = next;
      _applyCombinedKeys();
    }
  }

  Widget _buildCrossDpad({double size = 148}) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanDown: (d) => _updateCrossDpad(d.localPosition, size),
      onPanUpdate: (d) => _updateCrossDpad(d.localPosition, size),
      onPanEnd: (_) {
        _localDpadMask = 0;
        _applyCombinedKeys();
      },
      onPanCancel: () {
        _localDpadMask = 0;
        _applyCombinedKeys();
      },
      child: ValueListenableBuilder<int>(
        valueListenable: _touchVisualMask,
        builder: (_, mask, _) => SizedBox(
          width: size,
          height: size,
          child: CustomPaint(painter: _CrossDpadPainter(mask)),
        ),
      ),
    );
  }

  Widget _buildActionButton(String label, int bit, Color accent, {double size = 66}) {
    return ValueListenableBuilder<int>(
      valueListenable: _touchVisualMask,
      builder: (_, mask, _) {
        final pressed = (mask & bit) != 0;
        return Listener(
          onPointerDown: (_) => _setTouchButton(bit, true),
          onPointerUp: (_) => _setTouchButton(bit, false),
          onPointerCancel: (_) => _setTouchButton(bit, false),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 45),
            width: size,
            height: size,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: pressed ? accent : accent.withValues(alpha: 0.22),
              border: Border.all(color: accent.withValues(alpha: 0.85), width: 2.5),
              boxShadow: pressed
                  ? [BoxShadow(color: accent.withValues(alpha: 0.4), blurRadius: 12)]
                  : null,
            ),
            alignment: Alignment.center,
            child: Text(
              label,
              style: TextStyle(
                fontSize: size * 0.34,
                fontWeight: FontWeight.w800,
                color: pressed ? Colors.black : Colors.white,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildPillButton(String label, int bit, {double width = 68, double height = 34}) {
    return ValueListenableBuilder<int>(
      valueListenable: _touchVisualMask,
      builder: (_, mask, _) {
        final pressed = (mask & bit) != 0;
        return Listener(
          onPointerDown: (_) => _setTouchButton(bit, true),
          onPointerUp: (_) => _setTouchButton(bit, false),
          onPointerCancel: (_) => _setTouchButton(bit, false),
          child: Container(
            width: width,
            height: height,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              color: pressed ? Colors.indigoAccent : Colors.white.withValues(alpha: 0.12),
              border: Border.all(color: Colors.white30),
            ),
            alignment: Alignment.center,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: pressed ? Colors.white : Colors.white70,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSyncToastOverlay() {
    return Stack(
      children: [
        if (_newerCloudBranch != null)
          Positioned(
            top: 8,
            left: 16,
            right: 16,
            child: Center(
              child: Material(
                color: const Color(0xFF2B1650),
                elevation: 4,
                borderRadius: BorderRadius.circular(24),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.cloud_download, size: 16, color: AppColors.accent),
                      const SizedBox(width: 8),
                      const Text('Salvataggio Cloud più recente', style: TextStyle(fontSize: 12)),
                      const SizedBox(width: 8),
                      TextButton(
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                        onPressed: _applyCloudUpdate,
                        child: const Text('Carica'),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.close, size: 16),
                        onPressed: () => setState(() => _newerCloudBranch = null),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (_syncToast.isNotEmpty)
          Positioned(
            top: _newerCloudBranch != null ? 54 : 10,
            left: 0,
            right: 0,
            child: Center(
              child: IgnorePointer(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.black87,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: AppColors.accent.withValues(alpha: 0.6)),
                  ),
                  child: Text(
                    _syncToast,
                    style: const TextStyle(fontSize: 12, color: AppColors.accent),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// Full-height landscape GBA screen with translucent corner touch controls overlaid on the edges.
  Widget _buildAndroidLandscape() {
    return Stack(
      fit: StackFit.expand,
      children: [
        // 100% full-height centered GBA display (zero-copy SurfaceTexture on Android!)
        Positioned.fill(
          child: Center(
            child: _buildGameScreen(borderless: true),
          ),
        ),
        // Translucent ergonomic controls overlaid along left and right edges
        SafeArea(
          child: Opacity(
            opacity: _controlsOpacity,
            child: Stack(
              children: [
                // Top-left: L + Back
                Positioned(
                  top: 6,
                  left: 10,
                  child: Row(
                    children: [
                      _buildPillButton('L', GbaKeys.l, width: 72, height: 34),
                      const SizedBox(width: 6),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        style: IconButton.styleFrom(backgroundColor: Colors.black45),
                        icon: const Icon(Icons.arrow_back, size: 18),
                        onPressed: () => Navigator.maybePop(context),
                      ),
                    ],
                  ),
                ),
                // Top-right: Audio + Settings + Pause + R
                Positioned(
                  top: 6,
                  right: 10,
                  child: Row(
                    children: [
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        style: IconButton.styleFrom(backgroundColor: Colors.black45),
                        icon: Icon(
                          _audioMuted || _audioVolume == 0
                              ? Icons.volume_off_rounded
                              : Icons.volume_up_rounded,
                          size: 18,
                        ),
                        onPressed: _toggleAudioMute,
                      ),
                      const SizedBox(width: 4),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        style: IconButton.styleFrom(backgroundColor: Colors.black45),
                        icon: const Icon(Icons.tune, size: 18),
                        onPressed: _openEmulationSettings,
                      ),
                      const SizedBox(width: 4),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        style: IconButton.styleFrom(backgroundColor: Colors.black45),
                        icon: Icon(_paused ? Icons.play_arrow : Icons.pause, size: 18),
                        onPressed: () {
                          setState(() => _paused = !_paused);
                          _syncNativeLoopConfig();
                        },
                      ),
                      const SizedBox(width: 6),
                      _buildPillButton('R', GbaKeys.r, width: 72, height: 34),
                    ],
                  ),
                ),
                // Bottom-left: Cross D-Pad
                Positioned(
                  left: 14,
                  bottom: 44,
                  child: _buildCrossDpad(size: 136),
                ),
                // Bottom-left corner: SELECT
                Positioned(
                  left: 34,
                  bottom: 6,
                  child: _buildPillButton('SELECT', GbaKeys.select, width: 78, height: 28),
                ),
                // Bottom-right: B & A angled buttons
                Positioned(
                  right: 14,
                  bottom: 44,
                  child: SizedBox(
                    width: 144,
                    height: 124,
                    child: Stack(
                      children: [
                        Positioned(
                          left: 0,
                          bottom: 4,
                          child: _buildActionButton('B', GbaKeys.b, Colors.amberAccent, size: 64),
                        ),
                        Positioned(
                          right: 0,
                          top: 4,
                          child: _buildActionButton('A', GbaKeys.a, AppColors.accent, size: 64),
                        ),
                      ],
                    ),
                  ),
                ),
                // Bottom-right corner: START
                Positioned(
                  right: 34,
                  bottom: 6,
                  child: _buildPillButton('START', GbaKeys.start, width: 78, height: 28),
                ),
              ],
            ),
          ),
        ),
        if (_showFps)
          Positioned(
            top: 4,
            left: 0,
            right: 0,
            child: IgnorePointer(
              child: Center(
                child: ValueListenableBuilder<double>(
                  valueListenable: _fpsNotifier,
                  builder: (_, fps, _) => Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '${_rom.activeBranchName} • ${fps.toStringAsFixed(0)} FPS',
                      style: const TextStyle(fontSize: 10, color: Colors.white70),
                    ),
                  ),
                ),
              ),
            ),
          ),
        _buildSyncToastOverlay(),
      ],
    );
  }

  Widget _buildAndroidPortrait() {
    return SafeArea(
      child: Stack(
        children: [
          Column(
            children: [
              // Compact top bar
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.arrow_back),
                      onPressed: () => Navigator.maybePop(context),
                    ),
                    Expanded(
                      child: Text(
                        '${_rom.title} [${_rom.activeBranchName}]',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (_showFps)
                      ValueListenableBuilder<double>(
                        valueListenable: _fpsNotifier,
                        builder: (_, fps, _) => Text(
                          '${fps.toStringAsFixed(0)} FPS',
                          style: const TextStyle(fontSize: 11, color: AppColors.accent),
                        ),
                      ),
                    IconButton(
                      icon: Icon(
                        _audioMuted || _audioVolume == 0
                            ? Icons.volume_off_rounded
                            : Icons.volume_up_rounded,
                      ),
                      onPressed: _toggleAudioMute,
                    ),
                    IconButton(icon: const Icon(Icons.call_split), onPressed: _openBranches),
                    IconButton(icon: const Icon(Icons.tune), onPressed: _openEmulationSettings),
                  ],
                ),
              ),
              // Full-width GBA display
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: _buildGameScreen(),
              ),
              // Ergonomic handheld deck below
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(18, 14, 18, 22),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          _buildPillButton('L', GbaKeys.l, width: 92, height: 38),
                          IconButton.filledTonal(
                            icon: Icon(_paused ? Icons.play_arrow : Icons.pause),
                            onPressed: () {
                              setState(() => _paused = !_paused);
                              _syncNativeLoopConfig();
                            },
                          ),
                          _buildPillButton('R', GbaKeys.r, width: 92, height: 38),
                        ],
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          _buildCrossDpad(size: 156),
                          SizedBox(
                            width: 156,
                            height: 136,
                            child: Stack(
                              children: [
                                Positioned(
                                  left: 4,
                                  bottom: 8,
                                  child: _buildActionButton('B', GbaKeys.b, Colors.amberAccent, size: 70),
                                ),
                                Positioned(
                                  right: 4,
                                  top: 8,
                                  child: _buildActionButton('A', GbaKeys.a, AppColors.accent, size: 70),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _buildPillButton('SELECT', GbaKeys.select, width: 92, height: 34),
                          const SizedBox(width: 24),
                          _buildPillButton('START', GbaKeys.start, width: 92, height: 34),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          _buildSyncToastOverlay(),
        ],
      ),
    );
  }

  Widget _buildDesktopLayout() {
    if (_isFullscreen) {
      return Scaffold(
        backgroundColor: AppColors.bgDeep,
        body: MouseRegion(
          onHover: (_) {
            if (!_fullscreenHudVisible) setState(() => _fullscreenHudVisible = true);
          },
          onExit: (_) {
            if (_fullscreenHudVisible) setState(() => _fullscreenHudVisible = false);
          },
          child: Stack(
            fit: StackFit.expand,
            children: [
              Center(child: _buildGameScreen(borderless: true)),
              Positioned(
                top: 14,
                right: 16,
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 180),
                  opacity: _fullscreenHudVisible ? 0.92 : 0.22,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.78),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_showFps)
                          ValueListenableBuilder<double>(
                            valueListenable: _fpsNotifier,
                            builder: (_, fps, _) => Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: Text(
                                '${fps.toStringAsFixed(0)} FPS',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: fps >= 80 ? Colors.cyanAccent : AppColors.accent,
                                ),
                              ),
                            ),
                          ),
                        InkWell(
                          onTap: _cycleSpeedPreset,
                          borderRadius: BorderRadius.circular(14),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            child: Text(
                              _speedLabel,
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: Colors.amberAccent,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: _audioMuted ? 'Attiva Audio (M)' : 'Muta Audio (M)',
                          icon: Icon(
                            _audioMuted || _audioVolume == 0
                                ? Icons.volume_off_rounded
                                : Icons.volume_up_rounded,
                            size: 18,
                          ),
                          onPressed: _toggleAudioMute,
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: 'Esci da Fullscreen (F11 / Esc)',
                          icon: const Icon(Icons.fullscreen_exit, size: 18),
                          onPressed: () => _toggleFullscreen(false),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              _buildSyncToastOverlay(),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: AppColors.bgDeep,
      appBar: AppBar(
        title: Row(
          children: [
            Flexible(child: Text(_rom.title, overflow: TextOverflow.ellipsis)),
            const SizedBox(width: 10),
            InkWell(
              onTap: _openBranches,
              borderRadius: BorderRadius.circular(16),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.2),
                  border: Border.all(color: AppColors.accent.withValues(alpha: 0.6)),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.call_split, size: 14, color: AppColors.accent),
                    const SizedBox(width: 4),
                    Text(
                      _rom.activeBranchName,
                      style: const TextStyle(fontSize: 12, color: AppColors.accent),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: ActionChip(
              tooltip: 'Cambia limite FPS (60 → 90 → 120 → 144 → 240 → MAX)',
              avatar: Icon(
                _targetFps == 0 || _turboTabHeld || _fastForwardHeld
                    ? Icons.bolt
                    : Icons.speed,
                size: 16,
                color: _targetFps != 60 || _turboTabHeld || _fastForwardHeld
                    ? Colors.amberAccent
                    : AppColors.accent,
              ),
              label: Text(
                _speedLabel,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: _targetFps != 60 || _turboTabHeld || _fastForwardHeld
                      ? Colors.amberAccent
                      : Colors.white,
                ),
              ),
              onPressed: _cycleSpeedPreset,
            ),
          ),
          if (_showFps)
            ValueListenableBuilder<double>(
              valueListenable: _fpsNotifier,
              builder: (_, fps, _) => Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Text(
                    '${fps.toStringAsFixed(0)} FPS',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: fps >= 80
                          ? Colors.cyanAccent
                          : (fps >= 55 ? AppColors.accent : Colors.amberAccent),
                    ),
                  ),
                ),
              ),
            ),
          if (_remoteControllerConnected)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 6),
              child: Chip(
                avatar: Icon(Icons.sports_esports, size: 16, color: AppColors.accent),
                label: Text('Joystick Android'),
              ),
            )
          else
            IconButton(
              tooltip: 'Collega Telefono come Joystick (QR)',
              icon: const Icon(Icons.sports_esports_outlined),
              onPressed: _showPhoneControllerQrDialog,
            ),
          IconButton(
            tooltip: 'Salva & Sync ora',
            icon: const Icon(Icons.cloud_upload_outlined),
            onPressed: () => _saveAndSyncNow(note: 'Salvataggio manuale'),
          ),
          IconButton(
            tooltip: 'Branch & Time Machine',
            icon: const Icon(Icons.call_split),
            onPressed: _openBranches,
          ),
          IconButton(
            tooltip: _audioMuted ? 'Attiva Audio (M)' : 'Muta Audio (M)',
            icon: Icon(
              _audioMuted || _audioVolume == 0
                  ? Icons.volume_off_rounded
                  : Icons.volume_up_rounded,
              color: _audioMuted ? Colors.white38 : null,
            ),
            onPressed: _toggleAudioMute,
          ),
          IconButton(
            tooltip: 'Schermo intero (F11)',
            icon: const Icon(Icons.fullscreen),
            onPressed: () => _toggleFullscreen(true),
          ),
          IconButton(
            tooltip: 'Impostazioni Emulazione (FPS / Frame Skip)',
            icon: const Icon(Icons.tune),
            onPressed: _openEmulationSettings,
          ),
          IconButton(
            tooltip: _paused ? 'Riprendi' : 'Pausa',
            icon: Icon(_paused ? Icons.play_arrow : Icons.pause),
            onPressed: () {
              setState(() => _paused = !_paused);
              _syncNativeLoopConfig();
            },
          ),
        ],
      ),
      body: Stack(
        children: [
          Column(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Center(child: _buildGameScreen()),
                ),
              ),
              const Padding(
                padding: EdgeInsets.only(bottom: 8),
                child: Text(
                  'Frecce = D-Pad • Z = A • X = B • A/S = L/R • Enter = Start • Backspace = Select • Spazio = 240 FPS • Tab = MAX • M = Muto • F11 = Fullscreen',
                  style: TextStyle(fontSize: 11, color: Colors.white54),
                ),
              ),
            ],
          ),
          _buildSyncToastOverlay(),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget body;
    if (_initError != null) {
      body = Scaffold(
        appBar: AppBar(title: Text(_rom.title)),
        body: Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_initError!))),
      );
    } else if (Platform.isAndroid) {
      body = Scaffold(
        backgroundColor: const Color(0xFF0D0F14),
        body: OrientationBuilder(
          builder: (_, orientation) => orientation == Orientation.landscape
              ? _buildAndroidLandscape()
              : _buildAndroidPortrait(),
        ),
      );
    } else {
      body = _buildDesktopLayout();
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        await _saveLocalImmediately(note: 'Chiusura partita');
        if (context.mounted) Navigator.pop(context);
      },
      child: Focus(
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: _handleKeyboard,
        child: body,
      ),
    );
  }
}

/// Crisp vector GBA cross D-Pad with directional press highlights (no emoji artifacts).
class _CrossDpadPainter extends CustomPainter {
  final int mask;
  _CrossDpadPainter(this.mask);

  @override
  void paint(Canvas canvas, Size size) {
    final arm = size.width * 0.34;
    final offset = (size.width - arm) / 2;

    final basePaint = Paint()..color = const Color(0xFF232734);
    final borderPaint = Paint()
      ..color = Colors.white24
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;

    final path = Path()
      ..addRRect(RRect.fromRectAndRadius(Rect.fromLTWH(offset, 0, arm, size.height), const Radius.circular(10)))
      ..addRRect(RRect.fromRectAndRadius(Rect.fromLTWH(0, offset, size.width, arm), const Radius.circular(10)));
    canvas.drawPath(path, basePaint);
    canvas.drawPath(path, borderPaint);

    void drawDir(Rect r, bool active) {
      if (!active) return;
      canvas.drawRRect(
        RRect.fromRectAndRadius(r.deflate(3), const Radius.circular(8)),
        Paint()..color = AppColors.accent.withValues(alpha: 0.55),
      );
    }

    drawDir(Rect.fromLTWH(offset, 0, arm, offset), (mask & GbaKeys.up) != 0);
    drawDir(Rect.fromLTWH(offset, offset + arm, arm, offset), (mask & GbaKeys.down) != 0);
    drawDir(Rect.fromLTWH(0, offset, offset, arm), (mask & GbaKeys.left) != 0);
    drawDir(Rect.fromLTWH(offset + arm, offset, offset, arm), (mask & GbaKeys.right) != 0);

    // Subtle center pivot circle
    canvas.drawCircle(
      Offset(size.width / 2, size.height / 2),
      arm * 0.28,
      Paint()..color = const Color(0xFF171A24),
    );
  }

  @override
  bool shouldRepaint(covariant _CrossDpadPainter old) => old.mask != mask;
}
