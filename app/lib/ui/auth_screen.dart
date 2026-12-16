import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../models/models.dart';
import '../services/api_client.dart';
import 'controller_view.dart';

class AuthScreen extends StatefulWidget {
  final ApiClient api;
  final String initialServerUrl;
  final void Function(AuthSession session) onAuthenticated;

  const AuthScreen({
    super.key,
    required this.api,
    this.initialServerUrl = 'http://localhost:8080',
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
  String? _error;

  // QR login state (used on Linux Desktop)
  QrInitResponse? _qrInit;
  WebSocketChannel? _qrWs;
  StreamSubscription<dynamic>? _qrSub;

  @override
  void initState() {
    super.initState();
    _serverCtrl = TextEditingController(text: widget.initialServerUrl);
  }

  @override
  void dispose() {
    _cancelQr();
    _serverCtrl.dispose();
    _emailCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  String get _platform => Platform.isAndroid ? 'android' : (Platform.isLinux ? 'linux' : 'other');
  String get _deviceName => Platform.isAndroid ? 'Android Phone' : Platform.localHostname;

  Future<void> _submitCredentials() async {
    setState(() {
      _loading = true;
      _error = null;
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
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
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
      final server = _serverCtrl.text.trim();
      final init = await widget.api.initQrAuth(
        serverUrl: server,
        deviceName: _deviceName,
        platform: _platform,
      );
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
              setState(() => _error = 'QR Code scaduto. Generane uno nuovo.');
            }
          }
        },
        onError: (e) {
          if (mounted) setState(() => _error = 'Errore connessione QR: $e');
        },
      );
      if (mounted) setState(() => _qrInit = init);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _cancelQr() {
    _qrSub?.cancel();
    _qrSub = null;
    _qrWs?.sink.close();
    _qrWs = null;
    _qrInit = null;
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
                TextField(
                  controller: _serverCtrl,
                  decoration: const InputDecoration(
                    labelText: 'URL Server di Sync',
                    hintText: 'http://192.168.1.10:8080',
                    prefixIcon: Icon(Icons.dns_outlined),
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                if (_qrInit != null) ...[
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        children: [
                          const Text(
                            'Inquadra dal telefono già loggato',
                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                          ),
                          const SizedBox(height: 12),
                          Container(
                            color: Colors.white,
                            padding: const EdgeInsets.all(12),
                            child: QrImageView(
                              data: _qrInit!.qrPayload,
                              size: 220,
                            ),
                          ),
                          const SizedBox(height: 12),
                          const Text('In attesa di conferma sullo smartphone...'),
                          const SizedBox(height: 8),
                          TextButton(
                            onPressed: () => setState(_cancelQr),
                            child: const Text('Annulla QR'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ] else ...[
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

/// Shown on an Android phone to scan either:
/// - a PC login QR ("t": "qr_auth") to authenticate Linux Desktop, or
/// - a PC controller QR ("t": "udp_pad") to jump straight into LAN Joystick Mode!
class QrApproveScannerScreen extends StatefulWidget {
  final ApiClient api;
  final AuthSession? session;
  final bool controllerModeOnly;

  const QrApproveScannerScreen({
    super.key,
    required this.api,
    required this.session,
    this.controllerModeOnly = false,
  });

  @override
  State<QrApproveScannerScreen> createState() => _QrApproveScannerScreenState();
}

class _QrApproveScannerScreenState extends State<QrApproveScannerScreen> {
  final MobileScannerController _scannerCtrl = MobileScannerController();
  bool _processing = false;
  bool _manualMode = false;
  final _manualCtrl = TextEditingController();
  final _ipCtrl = TextEditingController(text: '192.168.0.231');
  final _portCtrl = TextEditingController();
  final _pinCtrl = TextEditingController();

  @override
  void dispose() {
    _scannerCtrl.dispose();
    _manualCtrl.dispose();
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
        const SnackBar(content: Text('Inserisci IP, Porta e PIN validi mostrati sul PC.')),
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

  Future<void> _handlePayload(String raw) async {
    if (_processing) return;
    Map<String, dynamic> data;
    try {
      data = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return;
    }

    final type = data['t'];
    if (type == 'udp_pad') {
      final ip = data['ip'] as String?;
      final port = (data['port'] as num?)?.toInt();
      final tok = (data['tok'] as num?)?.toInt();
      final title = (data['title'] as String?) ?? 'GBA PC';
      if (ip == null || port == null || tok == null) return;
      _processing = true;
      if (mounted) {
        await Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (_) => ControllerViewScreen(
              targetHost: ip,
              targetPort: port,
              sessionToken: tok,
              gameTitle: title,
            ),
          ),
        );
      }
      return;
    }

    if (type != 'qr_auth' || widget.session == null) return;
    _processing = true;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Autorizzare questo PC?'),
        content: Text(
          'Collegherai il dispositivo desktop all\'account ${widget.session!.email}.',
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

    try {
      await widget.api.approveQrAuth(
        session: widget.session!,
        sessionId: data['s'] as String,
        challenge: data['c'] as String,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('PC collegato con successo!')),
        );
        Navigator.pop(context, true);
      }
    } catch (e) {
      _processing = false;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Errore: $e')));
      }
    }
  }

  Widget _buildManualPinForm() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Connessione Joystick senza fotocamera',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 6),
          const Text(
            'Sul PC apri un gioco, clicca l\'icona Gamepad in alto e copia IP, Porta e PIN a 6 cifre:',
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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.controllerModeOnly
              ? 'Joystick PC (QR o PIN)'
              : 'Inquadra QR (Login PC o Joystick)',
        ),
        actions: [
          if (Platform.isAndroid)
            TextButton.icon(
              onPressed: () => setState(() => _manualMode = !_manualMode),
              icon: Icon(_manualMode ? Icons.qr_code_scanner : Icons.pin_outlined),
              label: Text(_manualMode ? 'Usa QR' : 'Usa PIN'),
            ),
        ],
      ),
      body: Platform.isAndroid
          ? (_manualMode
              ? _buildManualPinForm()
              : Stack(
                  children: [
                    MobileScanner(
                      controller: _scannerCtrl,
                      errorBuilder: (context, error, _) => Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.videocam_off, size: 48, color: Colors.amberAccent),
                              const SizedBox(height: 12),
                              Text(
                                'Fotocamera non disponibile (${error.errorCode.name})',
                                style: const TextStyle(fontWeight: FontWeight.bold),
                                textAlign: TextAlign.center,
                              ),
                              if (error.errorDetails?.message != null) ...[
                                const SizedBox(height: 6),
                                Text(
                                  error.errorDetails!.message!,
                                  style: const TextStyle(fontSize: 12, color: Colors.white60),
                                  textAlign: TextAlign.center,
                                ),
                              ],
                              const SizedBox(height: 16),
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
                                    onPressed: () => setState(() => _manualMode = true),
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
                          if (raw != null) {
                            _handlePayload(raw);
                            break;
                          }
                        }
                      },
                    ),
                    Align(
                      alignment: Alignment.bottomCenter,
                      child: Container(
                        margin: const EdgeInsets.all(20),
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                        decoration: BoxDecoration(
                          color: Colors.black87,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          widget.controllerModeOnly
                              ? 'Inquadra il QR sul PC oppure tocca "Usa PIN" in alto.'
                              : 'Inquadra il QR di Login PC oppure il QR Controller.',
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 13),
                        ),
                      ),
                    ),
                  ],
                ))
          : Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text('Incolla il payload QR (modalità test desktop):'),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _manualCtrl,
                    maxLines: 3,
                    decoration: const InputDecoration(border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 12),
                  FilledButton(
                    onPressed: () => _handlePayload(_manualCtrl.text.trim()),
                    child: const Text('Conferma Payload'),
                  ),
                ],
              ),
            ),
    );
  }
}
