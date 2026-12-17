import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:flutter/services.dart';

typedef _PresentFrameNative = ffi.Void Function(ffi.Pointer<ffi.Uint8> rgba);
typedef _PresentFrameDart = void Function(ffi.Pointer<ffi.Uint8> rgba);

/// Native desktop bridge for:
/// 1) True OS fullscreen on Linux GTK and Windows Win32.
/// 2) Zero-copy persistent OpenGL FlPixelBufferTexture presentation on Linux Desktop.
class DesktopWindow {
  static const MethodChannel _channel = MethodChannel('gba_linksync/window');

  static _PresentFrameDart? _presentFn;
  static bool _presentLookupDone = false;

  static Future<void> setFullscreen(bool enabled) async {
    if (!Platform.isLinux && !Platform.isWindows) return;
    try {
      await _channel.invokeMethod<bool>('setFullscreen', enabled);
    } catch (_) {
      // Safe fallback in unit tests or unsupported environments
    }
  }

  /// Returns the registered Flutter external texture ID on Linux desktop, or null if unavailable.
  static Future<int?> getVideoTextureId() async {
    if (!Platform.isLinux) return null;
    try {
      final id = await _channel.invokeMethod<int>('getVideoTextureId');
      if (id == null || id < 0) return null;
      _ensurePresentFn();
      if (_presentFn == null) return null;
      return id;
    } catch (_) {
      return null;
    }
  }

  static void _ensurePresentFn() {
    if (_presentLookupDone) return;
    _presentLookupDone = true;
    try {
      final exe = ffi.DynamicLibrary.executable();
      _presentFn = exe.lookupFunction<_PresentFrameNative, _PresentFrameDart>(
        'gba_linksync_present_frame',
        isLeaf: true,
      );
    } catch (_) {
      _presentFn = null;
    }
  }

  /// Uploads the native 240x160 RGBA pointer straight into the persistent triple-buffered GPU texture.
  static bool presentFramePointer(ffi.Pointer<ffi.Uint8> rgbaPtr) {
    final fn = _presentFn;
    if (fn == null || rgbaPtr == ffi.nullptr) return false;
    fn(rgbaPtr);
    return true;
  }
}
