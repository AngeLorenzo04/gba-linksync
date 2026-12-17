import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../emulator/gba_keys.dart';
import '../services/controller_udp.dart';
import 'app_theme.dart';

/// Eyes-free landscape GBA Controller Mode for Android:
/// - Floating D-Pad on the left half (anchors wherever the left thumb touches)
/// - Oversized A / B touch targets on the right half with haptic feedback
/// - Top utility strip for L / R, Select / Start, Fast-Forward toggle, and Quick Save
/// - Wakelock enabled while active
class ControllerViewScreen extends StatefulWidget {
  final String targetHost;
  final int targetPort;
  final int sessionToken;
  final String gameTitle;

  const ControllerViewScreen({
    super.key,
    required this.targetHost,
    required this.targetPort,
    required this.sessionToken,
    required this.gameTitle,
  });

  @override
  State<ControllerViewScreen> createState() => _ControllerViewScreenState();
}

class _ControllerViewScreenState extends State<ControllerViewScreen> {
  UdpControllerSender? _sender;
  int _dpadMask = 0;
  int _buttonsMask = 0;
  bool _fastForward = false;
  Offset? _dpadCenter;
  Offset? _dpadThumb;
  String _status = 'Connessione UDP LAN...';

  @override
  void initState() {
    super.initState();
    _initController();
  }

  Future<void> _initController() async {
    try {
      await WakelockPlus.enable();
      if (Platform.isAndroid) {
        await SystemChrome.setPreferredOrientations([
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
      }
      final addr = InternetAddress(widget.targetHost);
      final sender = UdpControllerSender(
        targetAddress: addr,
        targetPort: widget.targetPort,
        sessionToken: widget.sessionToken,
      );
      await sender.start();
      if (mounted) {
        setState(() {
          _sender = sender;
          _status = 'Connesso a ${widget.targetHost}:${widget.targetPort}';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _status = 'Errore LAN UDP: $e (controlla Wi-Fi / Firewall PC)');
      }
    }
  }

  @override
  void dispose() {
    _sender?.stop();
    WakelockPlus.disable();
    if (Platform.isAndroid) {
      SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    }
    super.dispose();
  }

  void _emitState() {
    final full = _dpadMask | _buttonsMask | (_fastForward ? GbaKeys.fastForward : 0);
    _sender?.updateButtons(full);
  }

  void _setButton(int bit, bool pressed) {
    final prev = (_buttonsMask & bit) != 0;
    if (prev == pressed) return;
    HapticFeedback.lightImpact();
    setState(() {
      if (pressed) {
        _buttonsMask |= bit;
      } else {
        _buttonsMask &= ~bit;
      }
    });
    _emitState();
  }

  void _updateDpad(Offset localPos) {
    final center = _dpadCenter ?? localPos;
    final delta = localPos - center;
    const deadzone = 16.0;
    int next = 0;
    if (delta.distance > deadzone) {
      final angle = atan2(delta.dy, delta.dx);
      final deg = angle * 180 / pi;
      if (deg >= -67.5 && deg <= 67.5) next |= GbaKeys.right;
      if (deg >= 112.5 || deg <= -112.5) next |= GbaKeys.left;
      if (deg >= 22.5 && deg <= 157.5) next |= GbaKeys.down;
      if (deg <= -22.5 && deg >= -157.5) next |= GbaKeys.up;
    }
    if (next != _dpadMask) {
      HapticFeedback.selectionClick();
      _dpadMask = next;
      _emitState();
    }
    setState(() => _dpadThumb = localPos);
  }

  void _releaseDpad() {
    if (_dpadMask != 0) {
      _dpadMask = 0;
      _emitState();
    }
    setState(() {
      _dpadCenter = null;
      _dpadThumb = null;
    });
  }

  Widget _roundButton(String label, int bit, Color color, {double size = 96}) {
    final pressed = (_buttonsMask & bit) != 0;
    return Listener(
      onPointerDown: (_) => _setButton(bit, true),
      onPointerUp: (_) => _setButton(bit, false),
      onPointerCancel: (_) => _setButton(bit, false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 50),
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: pressed ? color : color.withValues(alpha: 0.25),
          border: Border.all(color: color, width: 3),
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
  }

  Widget _shoulderButton(String label, int bit) {
    final pressed = (_buttonsMask & bit) != 0;
    return Listener(
      onPointerDown: (_) => _setButton(bit, true),
      onPointerUp: (_) => _setButton(bit, false),
      onPointerCancel: (_) => _setButton(bit, false),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          color: pressed ? Colors.indigoAccent : Colors.white12,
          border: Border.all(color: Colors.indigoAccent),
        ),
        child: Text(label, style: const TextStyle(fontWeight: FontWeight.bold)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0E1016),
      body: SafeArea(
        child: Column(
          children: [
            // Top shoulder & second-screen utility bar
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  _shoulderButton('L', GbaKeys.l),
                  const SizedBox(width: 12),
                  IconButton(
                    tooltip: 'Esci da Controller Mode',
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                  Expanded(
                    child: Column(
                      children: [
                        Text(
                          '${widget.gameTitle} • Controller PC',
                          style: const TextStyle(fontWeight: FontWeight.bold),
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(_status, style: const TextStyle(fontSize: 11, color: Colors.white60)),
                      ],
                    ),
                  ),
                  FilterChip(
                    label: const Text('2x'),
                    selected: _fastForward,
                    onSelected: (v) {
                      HapticFeedback.mediumImpact();
                      setState(() => _fastForward = v);
                      _emitState();
                    },
                  ),
                  const SizedBox(width: 8),
                  IconButton.filledTonal(
                    tooltip: 'Quick Save su PC',
                    icon: const Icon(Icons.save_outlined),
                    onPressed: () {
                      HapticFeedback.mediumImpact();
                      _sender?.pulseQuickSave();
                    },
                  ),
                  const SizedBox(width: 12),
                  _shoulderButton('R', GbaKeys.r),
                ],
              ),
            ),
            // Main eyes-free control surface
            Expanded(
              child: Row(
                children: [
                  // Left half: Floating D-Pad
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onPanDown: (d) {
                        setState(() => _dpadCenter = d.localPosition);
                        _updateDpad(d.localPosition);
                      },
                      onPanUpdate: (d) => _updateDpad(d.localPosition),
                      onPanEnd: (_) => _releaseDpad(),
                      onPanCancel: _releaseDpad,
                      child: CustomPaint(
                        painter: _FloatingDpadPainter(
                          center: _dpadCenter,
                          thumb: _dpadThumb,
                          mask: _dpadMask,
                        ),
                        child: const Center(
                          child: Text(
                            'D-PAD FLOTTANTE\n(Appoggia il pollice qui)',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.white24, fontSize: 12),
                          ),
                        ),
                      ),
                    ),
                  ),
                  // Center Start / Select
                  Column(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      Row(
                        children: [
                          _shoulderButton('SELECT', GbaKeys.select),
                          const SizedBox(width: 10),
                          _shoulderButton('START', GbaKeys.start),
                        ],
                      ),
                      const SizedBox(height: 16),
                    ],
                  ),
                  // Right half: Large A & B buttons
                  Expanded(
                    child: Center(
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 48),
                            child: _roundButton('B', GbaKeys.b, Colors.amberAccent),
                          ),
                          Padding(
                            padding: const EdgeInsets.only(bottom: 48),
                            child: _roundButton('A', GbaKeys.a, AppColors.accent),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FloatingDpadPainter extends CustomPainter {
  final Offset? center;
  final Offset? thumb;
  final int mask;

  _FloatingDpadPainter({required this.center, required this.thumb, required this.mask});

  @override
  void paint(Canvas canvas, Size size) {
    final c = center ?? Offset(size.width / 2, size.height / 2);
    final ringPaint = Paint()
      ..color = Colors.white24
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    canvas.drawCircle(c, 74, ringPaint);

    final knobPaint = Paint()
      ..color = mask != 0 ? AppColors.accent : Colors.white38
      ..style = PaintingStyle.fill;
    final knob = thumb ?? c;
    final clamped = (knob - c).distance > 58
        ? c + Offset.fromDirection((knob - c).direction, 58)
        : knob;
    canvas.drawCircle(clamped, 26, knobPaint);
  }

  @override
  bool shouldRepaint(covariant _FloatingDpadPainter oldDelegate) =>
      oldDelegate.center != center || oldDelegate.thumb != thumb || oldDelegate.mask != mask;
}
