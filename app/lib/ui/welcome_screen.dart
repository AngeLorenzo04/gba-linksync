import 'dart:math';

import 'package:flutter/material.dart';

import '../config/supabase_config.dart';
import '../data/local_store.dart';
import '../models/models.dart';
import '../services/api_client.dart';
import '../services/google_drive_service.dart';
import '../services/presence_service.dart';
import '../services/sync_service.dart';
import 'app_theme.dart';
import 'auth_screen.dart';
import 'library_screen.dart';

/// Cyberpunk violet animated launch screen:
/// - If already authenticated -> enters the Game Hub directly.
/// - If not authenticated -> opens AuthScreen (Google+Drive / Email / QR) and then enters the Hub.
class WelcomeScreen extends StatefulWidget {
  final LocalStore localStore;
  final ApiClient api;
  final SyncService syncService;
  final PresenceService presenceService;
  final GoogleDriveRomService driveService;
  final AuthSession? initialSession;
  final GoogleDriveSession? initialDriveSession;

  const WelcomeScreen({
    super.key,
    required this.localStore,
    required this.api,
    required this.syncService,
    required this.presenceService,
    required this.driveService,
    this.initialSession,
    this.initialDriveSession,
  });

  @override
  State<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends State<WelcomeScreen> with TickerProviderStateMixin {
  late final AnimationController _gridCtrl;
  late final AnimationController _pulseCtrl;
  late final List<_NeonParticle> _particles;

  AuthSession? _session;
  GoogleDriveSession? _driveSession;
  bool _checking = true;

  @override
  void initState() {
    super.initState();
    _gridCtrl = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 6),
    )..repeat();

    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2400),
    )..repeat(reverse: true);

    final rng = Random(42);
    _particles = List.generate(
      28,
      (_) => _NeonParticle(
        x: rng.nextDouble(),
        y: rng.nextDouble(),
        speed: 0.04 + rng.nextDouble() * 0.08,
        radius: 1.4 + rng.nextDouble() * 2.8,
        color: rng.nextDouble() < 0.55
            ? AppColors.accent
            : (rng.nextDouble() < 0.6 ? AppColors.pinkHighlight : AppColors.cyanTurbo),
      ),
    );

    _session = widget.initialSession;
    _driveSession = widget.initialDriveSession;
    _checking = false;
    _loadAuthState();
  }

  Future<void> _loadAuthState() async {
    final session = await widget.localStore.loadSession();
    final drive = await widget.driveService.init();
    if (!mounted) return;
    setState(() {
      _session = session;
      _driveSession = drive;
      _checking = false;
    });
  }

  @override
  void dispose() {
    _gridCtrl.dispose();
    _pulseCtrl.dispose();
    super.dispose();
  }

  void _enterGameHub() {
    Navigator.of(context).pushReplacement(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 360),
        pageBuilder: (_, animation, _) => FadeTransition(
          opacity: CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
          child: LibraryScreen(
            localStore: widget.localStore,
            api: widget.api,
            syncService: widget.syncService,
            presenceService: widget.presenceService,
            driveService: widget.driveService,
          ),
        ),
      ),
    );
  }

  Future<void> _openLoginThenHub() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AuthScreen(
          api: widget.api,
          driveService: widget.driveService,
          initialServerUrl: _session?.serverUrl ?? SupabaseConfig.defaultUrl,
          onAuthenticated: (session, {GoogleDriveSession? driveSession}) async {
            await widget.localStore.saveSession(session);
            widget.api.rememberSession(session);
            if (!mounted) return;
            Navigator.of(context).pushAndRemoveUntil(
              PageRouteBuilder<void>(
                transitionDuration: const Duration(milliseconds: 360),
                pageBuilder: (_, animation, _) => FadeTransition(
                  opacity: CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
                  child: LibraryScreen(
                    localStore: widget.localStore,
                    api: widget.api,
                    syncService: widget.syncService,
                    presenceService: widget.presenceService,
                    driveService: widget.driveService,
                  ),
                ),
              ),
              (_) => false,
            );
          },
        ),
      ),
    );
    // Refresh session state if user pressed Back
    if (mounted) {
      await _loadAuthState();
    }
  }

  Widget _featureChip(IconData icon, String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isLoggedIn = _session != null;

    return Scaffold(
      backgroundColor: AppColors.bgDeep,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 1. Animated Cyberpunk Synthwave Grid + Neon Particles + Scanlines
          AnimatedBuilder(
            animation: _gridCtrl,
            builder: (_, _) => CustomPaint(
              painter: _CyberpunkBackdropPainter(
                progress: _gridCtrl.value,
                pulse: _pulseCtrl.value,
                particles: _particles,
              ),
            ),
          ),
          // 2. Foreground Hero Content
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 480),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 34),
                    decoration: BoxDecoration(
                      color: const Color(0xFF130D24).withValues(alpha: 0.84),
                      borderRadius: BorderRadius.circular(28),
                      border: Border.all(
                        color: AppColors.accent.withValues(alpha: 0.32),
                        width: 1.4,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: AppColors.primary.withValues(alpha: 0.28),
                          blurRadius: 48,
                          spreadRadius: 2,
                        ),
                      ],
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Pulsing Neon Console Emblem
                        AnimatedBuilder(
                          animation: _pulseCtrl,
                          builder: (_, child) {
                            final glow = 16.0 + 18.0 * _pulseCtrl.value;
                            return Container(
                              width: 84,
                              height: 84,
                              decoration: BoxDecoration(
                                gradient: const LinearGradient(
                                  colors: [
                                    AppColors.primary,
                                    AppColors.pinkHighlight,
                                  ],
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                ),
                                borderRadius: BorderRadius.circular(24),
                                boxShadow: [
                                  BoxShadow(
                                    color: AppColors.primary.withValues(alpha: 0.55),
                                    blurRadius: glow,
                                    spreadRadius: 1,
                                  ),
                                  BoxShadow(
                                    color: AppColors.pinkHighlight.withValues(alpha: 0.3),
                                    blurRadius: glow * 0.7,
                                  ),
                                ],
                              ),
                              child: child,
                            );
                          },
                          child: const Icon(
                            Icons.sports_esports_rounded,
                            size: 46,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(height: 22),
                        // Gradient Title
                        ShaderMask(
                          shaderCallback: (bounds) => const LinearGradient(
                            colors: [
                              Colors.white,
                              AppColors.accentBright,
                              AppColors.pinkHighlight,
                            ],
                          ).createShader(bounds),
                          child: const Text(
                            'GBA LinkSync',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 34,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 1.1,
                              color: Colors.white,
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        const Text(
                          'Emulatore GBA cross-platform con Cloud Sync, Branching stile Git e Smartphone come Joystick.',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 13.5, color: Colors.white70, height: 1.4),
                        ),
                        const SizedBox(height: 18),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          alignment: WrapAlignment.center,
                          children: [
                            _featureChip(Icons.memory, 'mGBA 0.10.5', AppColors.accent),
                            _featureChip(Icons.call_split, 'Git Time Machine', AppColors.pinkHighlight),
                            _featureChip(Icons.cloud_done, 'Cloud + Drive', AppColors.cyanTurbo),
                          ],
                        ),
                        const SizedBox(height: 28),
                        if (_checking)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 16),
                            child: CircularProgressIndicator(),
                          )
                        else if (isLoggedIn) ...[
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                            decoration: BoxDecoration(
                              color: AppColors.primary.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: AppColors.accent.withValues(alpha: 0.35)),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.verified_user, size: 16, color: Colors.lightGreenAccent),
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                    _session!.email,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                                  ),
                                ),
                                if (_driveSession != null) ...[
                                  const SizedBox(width: 8),
                                  const Text(
                                    '• Drive ✓',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.lightGreenAccent,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(height: 18),
                          SizedBox(
                            width: double.infinity,
                            child: _CyberpunkCtaButton(
                              label: 'Entra nell\'Hub Giochi',
                              icon: Icons.play_arrow_rounded,
                              onPressed: _enterGameHub,
                            ),
                          ),
                          const SizedBox(height: 10),
                          TextButton.icon(
                            onPressed: _openLoginThenHub,
                            icon: const Icon(Icons.switch_account_outlined, size: 17),
                            label: const Text('Cambia account'),
                          ),
                        ] else ...[
                          SizedBox(
                            width: double.infinity,
                            child: _CyberpunkCtaButton(
                              label: 'Accedi / Registrati',
                              icon: Icons.login_rounded,
                              onPressed: _openLoginThenHub,
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextButton(
                            onPressed: _enterGameHub,
                            child: const Text(
                              'Continua offline senza account',
                              style: TextStyle(color: Colors.white60, fontSize: 13),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CyberpunkCtaButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback onPressed;

  const _CyberpunkCtaButton({
    required this.label,
    required this.icon,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [AppColors.primary, Color(0xFFA855F7), AppColors.pinkHighlight],
        ),
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: AppColors.primary.withValues(alpha: 0.45),
            blurRadius: 20,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 15, horizontal: 20),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, color: Colors.white, size: 22),
                const SizedBox(width: 8),
                Text(
                  label,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.4,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _NeonParticle {
  final double x;
  final double y;
  final double speed;
  final double radius;
  final Color color;

  const _NeonParticle({
    required this.x,
    required this.y,
    required this.speed,
    required this.radius,
    required this.color,
  });
}

class _CyberpunkBackdropPainter extends CustomPainter {
  final double progress;
  final double pulse;
  final List<_NeonParticle> particles;

  _CyberpunkBackdropPainter({
    required this.progress,
    required this.pulse,
    required this.particles,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // 1. Deep Midnight Violet Sky Gradient
    final skyPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          Color(0xFF07040F),
          Color(0xFF170B33),
          Color(0xFF26104D),
          Color(0xFF0A0614),
        ],
        stops: [0.0, 0.42, 0.58, 1.0],
      ).createShader(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, skyPaint);

    final horizonY = size.height * 0.56;

    // 2. Pulsing Synthwave Horizon Glow
    final glowRadius = size.width * (0.45 + 0.05 * pulse);
    final glowPaint = Paint()
      ..shader = RadialGradient(
        colors: [
          AppColors.pinkHighlight.withValues(alpha: 0.24 + 0.08 * pulse),
          AppColors.primary.withValues(alpha: 0.16),
          Colors.transparent,
        ],
      ).createShader(
        Rect.fromCircle(center: Offset(size.width * 0.5, horizonY), radius: glowRadius),
      );
    canvas.drawRect(Offset.zero & size, glowPaint);

    // 3. Perspective Scrolling Neon Grid below horizon
    final gridPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1;

    // Horizon laser line
    canvas.drawLine(
      Offset(0, horizonY),
      Offset(size.width, horizonY),
      Paint()
        ..color = AppColors.pinkHighlight.withValues(alpha: 0.55)
        ..strokeWidth = 1.8,
    );

    // Vertical perspective lines radiating from vanishing point
    const vCount = 16;
    final vpX = size.width * 0.5;
    for (int i = -vCount; i <= vCount; i++) {
      final t = i / vCount;
      final bottomX = vpX + t * size.width * 1.45;
      final alpha = (0.36 * (1.0 - t.abs() * 0.65)).clamp(0.06, 0.36);
      gridPaint.color = AppColors.accent.withValues(alpha: alpha);
      canvas.drawLine(Offset(vpX + t * 28, horizonY), Offset(bottomX, size.height), gridPaint);
    }

    // Horizontal scrolling perspective lines (exponential depth spacing)
    const hCount = 12;
    for (int i = 0; i < hCount; i++) {
      final raw = (i + progress) / hCount;
      final depth = raw * raw; // perspective foreshortening
      final y = horizonY + depth * (size.height - horizonY);
      final alpha = (0.12 + 0.35 * depth).clamp(0.08, 0.48);
      gridPaint.color = (i % 3 == 0 ? AppColors.pinkHighlight : AppColors.accent)
          .withValues(alpha: alpha);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    // 4. Floating Neon Particles
    for (final p in particles) {
      final py = ((p.y - progress * p.speed * 6.0) % 1.0 + 1.0) % 1.0;
      final px = p.x + sin((progress * 2 * pi) + p.y * 10) * 0.012;
      final center = Offset(px * size.width, py * size.height);
      canvas.drawCircle(
        center,
        p.radius * 2.4,
        Paint()..color = p.color.withValues(alpha: 0.14),
      );
      canvas.drawCircle(
        center,
        p.radius,
        Paint()..color = p.color.withValues(alpha: 0.72),
      );
    }

    // 5. Subtle Retro CRT Scanlines
    final scanPaint = Paint()..color = Colors.black.withValues(alpha: 0.11);
    for (double y = 0; y < size.height; y += 4.0) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), scanPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _CyberpunkBackdropPainter old) =>
      old.progress != progress || old.pulse != pulse;
}
