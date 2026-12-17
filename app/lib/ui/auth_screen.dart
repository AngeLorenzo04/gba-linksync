import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../config/supabase_config.dart';
import '../models/models.dart';
import '../services/api_client.dart';
import '../services/google_drive_service.dart';
import '../services/qr_protocol.dart';
import 'app_theme.dart';
import 'controller_view.dart';

class AuthScreen extends StatefulWidget {
  final ApiClient api;
  final GoogleDriveRomService? driveService;
  final String initialServerUrl;
  final void Function(AuthSession session, {GoogleDriveSession? driveSession}) onAuthenticated;

  const AuthScreen({
    super.key,
    required this.api,
    this.driveService,
    this.initialServerUrl = SupabaseConfig.defaultUrl,
    required this.onAuthenticated,
  });

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  late final TextEditingController _serverCtrl;
  final _emailCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  bool _isRegister = false;
  bool _loading = false;
  bool _showAdvancedServer = false;
  String? _error;
  String? _infoMessage;

  // QR login state (used on Linux/Windows Desktop)
  QrInitResponse? _qrInit;
  String? _qrEncodedPayload;
  WebSocketChannel? _qrWs;
  StreamSubscription<dynamic>? _qrSub;
  Timer? _qrPollTimer;
  Timer? _countdownTimer;
  int _remainingSeconds = 0;

  @override
  void initState() {
    super.initState();
    _serverCtrl = TextEditingController(text: widget.initialServerUrl);
    _showAdvancedServer = !SupabaseConfig.isSupabaseUrl(widget.initialServerUrl);
  }

  @override
  void dispose() {
    _cancelQr();
    _serverCtrl.dispose();
    _emailCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  String get _platform => Platform.isAndroid
      ? 'android'
      : (Platform.isWindows ? 'windows' : (Platform.isLinux ? 'linux' : 'other'));
  String get _deviceName => Platform.isAndroid ? 'Android Phone' : Platform.localHostname;

  Future<void> _signInWithGoogle() async {
    final drive = widget.driveService;
    if (drive == null) return;
    setState(() {
      _loading = true;
      _error = null;
      _infoMessage = null;
    });
    try {
      final res = await drive.signInWithGoogleAndDrive(
        deviceName: _deviceName,
        platform: _platform,
      );
      if (mounted) {
        widget.onAuthenticated(res.authSession, driveSession: res.driveSession);
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _submitCredentials() async {
    setState(() {
      _loading = true;
      _error = null;
      _infoMessage = null;
    });
    try {
      final server = _serverCtrl.text.trim();
      final session = _isRegister
          ? await widget.api.register(
              serverUrl: server,
              email: _emailCtrl.text.trim(),
              password: _passCtrl.text,
              deviceName: _deviceName,
              platform: _platform,
            )
          : await widget.api.login(
              serverUrl: server,
              email: _emailCtrl.text.trim(),
              password: _passCtrl.text,
              deviceName: _deviceName,
              platform: _platform,
            );
      if (mounted) widget.onAuthenticated(session);
    } on EmailConfirmationRequiredException catch (info) {
      if (mounted) {
        setState(() {
          _infoMessage = info.message;
          _isRegister = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _startQrLogin() async {
    _cancelQr();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final server = _serverCtrl.text.trim().replaceAll(RegExp(r'/+$'), '');
      final init = await widget.api.initQrAuth(
        serverUrl: server,
        deviceName: _deviceName,
        platform: _platform,
      );

      // Build unified payload preserving the server's public URL (or entered URL) + expiry
      final parsedBackend = LinkSyncQrPayload.tryParse(init.qrPayload);
      final qrServerUrl = (parsedBackend is QrAuthPayload && parsedBackend.serverUrl.isNotEmpty)
          ? parsedBackend.serverUrl
          : server;
      final unified = QrAuthPayload(
        sessionId: init.sessionId,
        challenge: init.challenge,
        serverUrl: qrServerUrl,
        deviceName: _deviceName,
        expiresAt: init.expiresAt,
      );

      if (SupabaseConfig.isSupabaseUrl(server)) {
        _qrPollTimer = Timer.periodic(const Duration(milliseconds: 1500), (_) async {
          if (!mounted || _qrInit == null) return;
          try {
            final res = await widget.api.pollQrAuth(
              serverUrl: server,
              sessionId: init.sessionId,
              challenge: init.challenge,
            );
            if (!mounted) return;
            if (res.status == 'approved' && res.session != null) {
              _cancelQr();
              widget.onAuthenticated(res.session!);
            } else if (res.status == 'expired') {
              _cancelQr();
              setState(() => _error = 'QR Code scaduto. Premi "Rigenera" per crearne uno nuovo.');
            }
          } catch (_) {}
        });
      } else {
        final ws = widget.api.connectQrWaiter(server, init.sessionId);
        _qrWs = ws;
        _qrSub = ws.stream.listen(
          (raw) {
            if (raw is! String) return;
            final msg = jsonDecode(raw) as Map<String, dynamic>;
            if (msg['type'] == 'qr_approved') {
              final session = AuthSession.fromApiResponse(server, msg);
              _cancelQr();
              if (mounted) widget.onAuthenticated(session);
            } else if (msg['type'] == 'qr_expired') {
              _cancelQr();
              if (mounted) {
                setState(() => _error = 'QR Code scaduto. Premi "Rigenera" per crearne uno nuovo.');
              }
            }
          },
          onError: (e) {
            if (mounted) setState(() => _error = 'Errore connessione QR: $e');
          },
        );
      }

      _remainingSeconds = init.expiresAt.difference(DateTime.now().toUtc()).inSeconds.clamp(0, 120);
      _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted || _qrInit == null) return;
        final left = _qrInit!.expiresAt.difference(DateTime.now().toUtc()).inSeconds;
        if (left <= 0) {
          _cancelQr();
          setState(() {
            _remainingSeconds = 0;
            _error = 'QR Code scaduto. Generane uno nuovo.';
          });
        } else {
          setState(() => _remainingSeconds = left);
        }
      });

      if (mounted) {
        setState(() {
          _qrInit = init;
          _qrEncodedPayload = unified.encode();
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _cancelQr() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    _qrPollTimer?.cancel();
    _qrPollTimer = null;
    _qrSub?.cancel();
    _qrSub = null;
    _qrWs?.sink.close();
    _qrWs = null;
    _qrInit = null;
    _qrEncodedPayload = null;
    _remainingSeconds = 0;
  }

  Future<void> _scanServerConfigOnMobile() async {
    final result = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => QrApproveScannerScreen(
          api: widget.api,
          session: null,
          serverConfigOnly: true,
        ),
      ),
    );
    if (result != null && result.isNotEmpty && mounted) {
      setState(() => _serverCtrl.text = result);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Server impostato a $result')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Accedi a GBA LinkSync')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  decoration: BoxDecoration(
                    color: SupabaseConfig.isSupabaseUrl(_serverCtrl.text)
                        ? AppColors.accent.withValues(alpha: 0.12)
                        : Colors.amberAccent.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: SupabaseConfig.isSupabaseUrl(_serverCtrl.text)
                          ? AppColors.accent.withValues(alpha: 0.35)
                          : Colors.amberAccent.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        SupabaseConfig.isSupabaseUrl(_serverCtrl.text)
                            ? Icons.cloud_done_outlined
                            : Icons.dns_outlined,
                        color: SupabaseConfig.isSupabaseUrl(_serverCtrl.text)
                            ? AppColors.accent
                            : Colors.amberAccent,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          SupabaseConfig.isSupabaseUrl(_serverCtrl.text)
                              ? 'Cloud Globale attivo — sincronizza da qualsiasi Wi-Fi o 4G/5G'
                              : 'Server self-hosted: ${_serverCtrl.text.trim()}',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                      TextButton(
                        onPressed: () => setState(() => _showAdvancedServer = !_showAdvancedServer),
                        child: Text(
                          _showAdvancedServer ? 'Nascondi' : 'Server',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ],
                  ),
                ),
                if (_showAdvancedServer) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _serverCtrl,
                          onChanged: (_) => setState(() {}),
                          decoration: InputDecoration(
                            labelText: 'URL Server di Sync',
                            hintText: SupabaseConfig.defaultUrl,
                            prefixIcon: const Icon(Icons.dns_outlined),
                            border: const OutlineInputBorder(),
                            suffixIcon: !SupabaseConfig.isSupabaseUrl(_serverCtrl.text)
                                ? IconButton(
                                    tooltip: 'Ripristina Cloud Globale (Supabase)',
                                    icon: const Icon(Icons.cloud_outlined),
                                    onPressed: () => setState(
                                      () => _serverCtrl.text = SupabaseConfig.defaultUrl,
                                    ),
                                  )
                                : null,
                          ),
                        ),
                      ),
                      if (Platform.isAndroid) ...[
                        const SizedBox(width: 8),
                        IconButton.filledTonal(
                          tooltip: 'Inquadra QR Server LAN dal PC',
                          icon: const Icon(Icons.qr_code_scanner),
                          onPressed: _scanServerConfigOnMobile,
                        ),
                      ],
                    ],
                  ),
                ],
                const SizedBox(height: 16),
                if (_qrInit != null && _qrEncodedPayload != null) ...[
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        children: [
                          const Text(
                            'Inquadra dal telefono già loggato',
                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Scade tra ${_remainingSeconds}s',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: _remainingSeconds <= 20 ? Colors.amberAccent : AppColors.accent,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Container(
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            padding: const EdgeInsets.all(14),
                            child: QrImageView(
                              data: _qrEncodedPayload!,
                              size: 230,
                              errorCorrectionLevel: QrErrorCorrectLevel.M,
                            ),
                          ),
                          const SizedBox(height: 12),
                          const Text(
                            'In attesa di conferma sullo smartphone...',
                            style: TextStyle(fontSize: 12, color: Colors.white70),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            alignment: WrapAlignment.center,
                            children: [
                              OutlinedButton.icon(
                                onPressed: () {
                                  Clipboard.setData(ClipboardData(text: _qrEncodedPayload!));
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(content: Text('Codice QR copiato negli appunti')),
                                  );
                                },
                                icon: const Icon(Icons.copy, size: 16),
                                label: const Text('Copia codice'),
                              ),
                              FilledButton.tonalIcon(
                                onPressed: _loading ? null : _startQrLogin,
                                icon: const Icon(Icons.refresh, size: 16),
                                label: const Text('Rigenera'),
                              ),
                              TextButton(
                                onPressed: () => setState(_cancelQr),
                                child: const Text('Annulla'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ] else ...[
                  if (SupabaseConfig.isSupabaseUrl(_serverCtrl.text) &&
                      widget.driveService != null) ...[
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
                      ),
                      onPressed: _loading ? null : _signInWithGoogle,
                      icon: const Icon(Icons.add_to_drive_rounded, size: 20),
                      label: const Text(
                        'Continua con Google (Cloud + Drive)',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Accesso immediato: sincronizza salvataggi e collega automaticamente il tuo Google Drive per le ROM.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 11, color: Colors.white60),
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 16),
                      child: Row(
                        children: [
                          Expanded(child: Divider()),
                          Padding(
                            padding: EdgeInsets.symmetric(horizontal: 10),
                            child: Text(
                              'oppure con email e password',
                              style: TextStyle(fontSize: 12, color: Colors.white54),
                            ),
                          ),
                          Expanded(child: Divider()),
                        ],
                      ),
                    ),
                  ],
                  TextField(
                    controller: _emailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    decoration: const InputDecoration(
                      labelText: 'Email',
                      prefixIcon: Icon(Icons.email_outlined),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _passCtrl,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Password (min 6 caratteri)',
                      prefixIcon: Icon(Icons.lock_outline),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _loading ? null : _submitCredentials,
                    child: Text(_isRegister ? 'Crea Account' : 'Accedi'),
                  ),
                  TextButton(
                    onPressed: _loading ? null : () => setState(() => _isRegister = !_isRegister),
                    child: Text(
                      _isRegister
                          ? 'Hai già un account? Accedi'
                          : 'Nuovo utente? Registrati',
                    ),
                  ),
                  const Divider(height: 32),
                  OutlinedButton.icon(
                    onPressed: _loading ? null : _startQrLogin,
                    icon: const Icon(Icons.qr_code_2),
                    label: const Text('Collega subito con QR Code dal telefono'),
                  ),
                ],
                if (_infoMessage != null) ...[
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.primary.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppColors.accent.withValues(alpha: 0.5)),
                    ),
                    child: Text(_infoMessage!, style: const TextStyle(color: AppColors.accent)),
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 16),
                  Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum _ScannerTab { camera, pin, paste }

/// Universal QR Scanner screen supporting:
/// - "qr_auth"  (approve Linux Desktop login)
/// - "udp_pad"  (start LAN Joystick Controller Mode)
/// - "srv_cfg"  (update sync server URL on LAN/Hotspot switch)
/// Plus manual 6-digit PIN and paste-code fallbacks.
class QrApproveScannerScreen extends StatefulWidget {
  final ApiClient api;
  final AuthSession? session;
  final bool controllerModeOnly;
  final bool serverConfigOnly;
  final Future<void> Function(String newServerUrl)? onServerUrlUpdated;

  const QrApproveScannerScreen({
    super.key,
    required this.api,
    required this.session,
    this.controllerModeOnly = false,
    this.serverConfigOnly = false,
    this.onServerUrlUpdated,
  });

  @override
  State<QrApproveScannerScreen> createState() => _QrApproveScannerScreenState();
}

class _QrApproveScannerScreenState extends State<QrApproveScannerScreen> with WidgetsBindingObserver {
  late final MobileScannerController _scannerCtrl;
  bool _processing = false;
  bool _torchOn = false;
  _ScannerTab _tab = Platform.isAndroid ? _ScannerTab.camera : _ScannerTab.paste;

  final _pasteCtrl = TextEditingController();
  late final TextEditingController _ipCtrl;
  final _portCtrl = TextEditingController();
  final _pinCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scannerCtrl = MobileScannerController(
      formats: const [BarcodeFormat.qrCode],
      detectionSpeed: DetectionSpeed.noDuplicates,
      autoStart: true,
    );
    final url = widget.session?.serverUrl;
    final defaultIp = (url != null && !SupabaseConfig.isSupabaseUrl(url))
        ? (_extractHost(url) ?? '192.168.1.10')
        : '192.168.1.10';
    _ipCtrl = TextEditingController(text: defaultIp);
  }

  static String? _extractHost(String? url) {
    if (url == null || url.isEmpty) return null;
    try {
      final host = Uri.parse(url).host;
      return host.isEmpty ? null : host;
    } catch (_) {
      return null;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!Platform.isAndroid || _tab != _ScannerTab.camera) return;
    if (state == AppLifecycleState.resumed) {
      // Automatically restarts camera when user returns after granting Camera permission in Android Settings
      _scannerCtrl.start();
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      _scannerCtrl.stop();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scannerCtrl.dispose();
    _pasteCtrl.dispose();
    _ipCtrl.dispose();
    _portCtrl.dispose();
    _pinCtrl.dispose();
    super.dispose();
  }

  Future<void> _connectManualJoystick() async {
    final ip = _ipCtrl.text.trim();
    final port = int.tryParse(_portCtrl.text.trim());
    final pin = int.tryParse(_pinCtrl.text.trim());
    if (ip.isEmpty || port == null || pin == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Inserisci IP, Porta UDP e PIN validi mostrati sul PC.')),
      );
      return;
    }
    await Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => ControllerViewScreen(
          targetHost: ip,
          targetPort: port,
          sessionToken: pin,
          gameTitle: 'GBA PC',
        ),
      ),
    );
  }

  Future<void> _handleRawQr(String raw) async {
    if (_processing) return;
    final payload = LinkSyncQrPayload.tryParse(raw);
    if (payload == null) {
      if (_tab == _ScannerTab.paste && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Codice QR non riconosciuto da GBA LinkSync.')),
        );
      }
      return;
    }

    _processing = true;
    HapticFeedback.mediumImpact();

    try {
      switch (payload) {
        case QrServerConfigPayload():
          await _handleServerConfig(payload);
          return;
        case QrControllerPayload():
          if (widget.serverConfigOnly) {
            _processing = false;
            return;
          }
          await _handleControllerQr(payload);
          return;
        case QrAuthPayload():
          if (widget.serverConfigOnly || widget.controllerModeOnly) {
            _processing = false;
            return;
          }
          await _handleAuthQr(payload);
          return;
      }
    } catch (e) {
      _processing = false;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Errore QR: $e')));
      }
    }
  }

  Future<void> _handleServerConfig(QrServerConfigPayload cfg) async {
    if (widget.serverConfigOnly) {
      if (mounted) Navigator.pop(context, cfg.serverUrl);
      return;
    }
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Aggiornare Server di Sync?'),
        content: Text('Nuovo server (${cfg.label}):\n${cfg.serverUrl}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Aggiorna')),
        ],
      ),
    );
    if (confirm != true) {
      _processing = false;
      return;
    }
    if (widget.onServerUrlUpdated != null) {
      await widget.onServerUrlUpdated!(cfg.serverUrl);
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Server aggiornato a ${cfg.serverUrl}')),
      );
      Navigator.pop(context, cfg.serverUrl);
    }
  }

  Future<void> _handleControllerQr(QrControllerPayload pad) async {
    if (!mounted) return;
    await Navigator.pushReplacement(
      context,
      MaterialPageRoute(
        builder: (_) => ControllerViewScreen(
          targetHost: pad.primaryIp,
          targetPort: pad.port,
          sessionToken: pad.token,
          gameTitle: pad.gameTitle,
        ),
      ),
    );
  }

  Future<void> _handleAuthQr(QrAuthPayload authQr) async {
    final session = widget.session;
    if (session == null) {
      _processing = false;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Accedi prima sul telefono per autorizzare il PC.')),
        );
      }
      return;
    }
    if (authQr.isExpired) {
      _processing = false;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Questo QR di login è scaduto. Rigeneralo sul PC.')),
        );
      }
      return;
    }

    final targetServer = authQr.serverUrl.isNotEmpty && !authQr.serverUrl.contains('localhost')
        ? authQr.serverUrl
        : session.serverUrl;
    final serverChanged = targetServer != session.serverUrl;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Autorizzare "${authQr.deviceName}"?'),
        content: Text(
          'Collegherai il dispositivo desktop all\'account ${session.email}.'
          '${serverChanged ? '\n\nNota: il PC usa $targetServer (aggiornerò anche l\'URL server sul telefono).' : ''}',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Annulla')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Autorizza')),
        ],
      ),
    );

    if (confirmed != true) {
      _processing = false;
      return;
    }

    final effectiveSession = serverChanged
        ? AuthSession(
            serverUrl: targetServer,
            accessToken: session.accessToken,
            refreshToken: session.refreshToken,
            userId: session.userId,
            email: session.email,
            deviceId: session.deviceId,
            deviceName: session.deviceName,
            platform: session.platform,
          )
        : session;

    await widget.api.approveQrAuth(
      session: effectiveSession,
      sessionId: authQr.sessionId,
      challenge: authQr.challenge,
    );
    if (serverChanged && widget.onServerUrlUpdated != null) {
      await widget.onServerUrlUpdated!(targetServer);
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${authQr.deviceName} collegato con successo!')),
      );
      Navigator.pop(context, true);
    }
  }

  Widget _buildCameraView() {
    return Stack(
      children: [
        MobileScanner(
          controller: _scannerCtrl,
          errorBuilder: (context, error, _) => Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.videocam_off, size: 52, color: Colors.amberAccent),
                  const SizedBox(height: 12),
                  Text(
                    'Fotocamera non pronta (${error.errorCode.name})',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    error.errorCode == MobileScannerErrorCode.permissionDenied
                        ? 'Consenti l\'accesso alla Fotocamera in Impostazioni → App → GBA LinkSync → Autorizzazioni, poi torna qui.'
                        : (error.errorDetails?.message ?? 'Controlla i permessi Fotocamera o usa il PIN manuale.'),
                    style: const TextStyle(fontSize: 13, color: Colors.white70),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 18),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => _scannerCtrl.start(),
                        icon: const Icon(Icons.refresh),
                        label: const Text('Riprova Fotocamera'),
                      ),
                      FilledButton.icon(
                        onPressed: () => setState(() => _tab = _ScannerTab.pin),
                        icon: const Icon(Icons.pin_outlined),
                        label: const Text('Connetti con PIN'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          onDetect: (capture) {
            for (final barcode in capture.barcodes) {
              final raw = barcode.rawValue;
              if (raw != null && raw.isNotEmpty) {
                _handleRawQr(raw);
                break;
              }
            }
          },
        ),
        // Viewfinder reticle overlay
        IgnorePointer(
          child: Center(
            child: Container(
              width: 240,
              height: 240,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: AppColors.accent.withValues(alpha: 0.85), width: 3),
              ),
            ),
          ),
        ),
        // Camera controls (torch + switch camera) + hint
        Positioned(
          left: 16,
          right: 16,
          bottom: 20,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton.filledTonal(
                    tooltip: 'Torcia',
                    icon: Icon(_torchOn ? Icons.flash_on : Icons.flash_off),
                    onPressed: () {
                      _scannerCtrl.toggleTorch();
                      setState(() => _torchOn = !_torchOn);
                    },
                  ),
                  const SizedBox(width: 14),
                  IconButton.filledTonal(
                    tooltip: 'Cambia fotocamera',
                    icon: const Icon(Icons.cameraswitch),
                    onPressed: () => _scannerCtrl.switchCamera(),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: Colors.black87,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  widget.serverConfigOnly
                      ? 'Inquadra il QR "Server LAN" mostrato sul PC.'
                      : widget.controllerModeOnly
                          ? 'Inquadra il QR Controller dentro un gioco sul PC (o usa PIN).'
                          : 'Riconosce automaticamente: Login PC, Joystick LAN e Server URL.',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildManualPinForm() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Connessione Joystick via PIN (senza fotocamera)',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 6),
          const Text(
            'Sul PC apri un gioco, clicca l\'icona Gamepad in alto e inserisci IP, Porta e PIN a 6 cifre:',
            style: TextStyle(fontSize: 13, color: Colors.white70),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _ipCtrl,
            decoration: const InputDecoration(labelText: 'IP del PC', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _portCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Porta UDP', border: OutlineInputBorder()),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _pinCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'PIN (6 cifre)', border: OutlineInputBorder()),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: _connectManualJoystick,
            icon: const Icon(Icons.sports_esports),
            label: const Text('Avvia Joystick'),
          ),
        ],
      ),
    );
  }

  Widget _buildPasteForm() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Incolla codice QR copiato dal PC',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _pasteCtrl,
            maxLines: 4,
            decoration: const InputDecoration(
              hintText: '{"v":1,"t":"qr_auth",...}',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: () => _handleRawQr(_pasteCtrl.text),
            icon: const Icon(Icons.check),
            label: const Text('Usa codice'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.serverConfigOnly
              ? 'Scansiona QR Server'
              : widget.controllerModeOnly
                  ? 'Joystick PC (QR / PIN)'
                  : 'Scanner QR Universale',
        ),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 8),
            child: SegmentedButton<_ScannerTab>(
              segments: [
                if (Platform.isAndroid)
                  const ButtonSegment(
                    value: _ScannerTab.camera,
                    icon: Icon(Icons.qr_code_scanner, size: 18),
                    label: Text('QR'),
                  ),
                const ButtonSegment(
                  value: _ScannerTab.pin,
                  icon: Icon(Icons.pin_outlined, size: 18),
                  label: Text('PIN Pad'),
                ),
                const ButtonSegment(
                  value: _ScannerTab.paste,
                  icon: Icon(Icons.paste, size: 18),
                  label: Text('Codice'),
                ),
              ],
              selected: {_tab},
              onSelectionChanged: (sel) => setState(() => _tab = sel.first),
            ),
          ),
          Expanded(
            child: switch (_tab) {
              _ScannerTab.camera => _buildCameraView(),
              _ScannerTab.pin => _buildManualPinForm(),
              _ScannerTab.paste => _buildPasteForm(),
            },
          ),
        ],
      ),
    );
  }
}
