import 'dart:io';

import 'package:flutter/services.dart';

/// Thin native bridge for true OS fullscreen on Linux GTK and Windows Win32.
class DesktopWindow {
  static const MethodChannel _channel = MethodChannel('gba_linksync/window');

  static Future<void> setFullscreen(bool enabled) async {
    if (!Platform.isLinux && !Platform.isWindows) return;
    try {
      await _channel.invokeMethod<bool>('setFullscreen', enabled);
    } catch (_) {
      // Safe fallback in unit tests or unsupported environments
    }
  }
}
