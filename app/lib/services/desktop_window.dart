import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:flutter/services.dart';

typedef PresentFrameNative = ffi.Void Function(ffi.Pointer<ffi.Uint8> rgba);
typedef _PresentFrameDart = void Function(ffi.Pointer<ffi.Uint8> rgba);

/// Native platform bridge for:
/// 1) True OS fullscreen on Linux GTK and Windows Win32.
/// 2) Zero-copy persistent external GPU textures across Linux (FlPixelBufferTexture),
///    Windows (FlutterDesktopPixelBufferTexture), and Android (SurfaceTexture / ANativeWindow).
class DesktopWindow {
  static const MethodChannel _channel = MethodChannel('gba_linksync/window');

  static _PresentFrameDart? _presentFn;
  static ffi.Pointer<ffi.NativeFunction<PresentFrameNative>>? _presentNativePtr;
  static bool _presentLookupDone = false;

  static Future<void> setFullscreen(bool enabled) async {
    if (!Platform.isLinux && !Platform.isWindows) return;
    try {
      await _channel.invokeMethod<bool>('setFullscreen', enabled);
    } catch (_) {
      // Safe fallback in unit tests or unsupported environments
    }
  }

  /// Returns the registered Flutter external texture ID on Linux, Windows, or Android, or null.
  static Future<int?> getVideoTextureId() async {
    if (!Platform.isLinux && !Platform.isWindows && !Platform.isAndroid) return null;
    try {
      final id = await _channel.invokeMethod<int>('getVideoTextureId');
      if (id == null || id < 0) return null;
      if (Platform.isLinux || Platform.isWindows) {
        _ensurePresentFn();
        if (_presentFn == null) return null;
      }
      return id;
    } catch (_) {
      return null;
    }
  }

  /// Native C function pointer for gba_linksync_present_frame (passed directly to the
  /// dedicated native mGBA emulation thread on Linux & Windows for 0%-Dart-overhead presentation).
  static ffi.Pointer<ffi.NativeFunction<PresentFrameNative>>? get presentFrameNativePointer {
    if (!Platform.isLinux && !Platform.isWindows) return null;
    _ensurePresentFn();
    return _presentNativePtr;
  }

  static void _ensurePresentFn() {
    if (_presentLookupDone) return;
    _presentLookupDone = true;
    try {
      final exe = ffi.DynamicLibrary.executable();
      final ptr = exe.lookup<ffi.NativeFunction<PresentFrameNative>>(
        'gba_linksync_present_frame',
      );
      _presentNativePtr = ptr;
      _presentFn = ptr.asFunction<_PresentFrameDart>(isLeaf: true);
    } catch (_) {
      _presentNativePtr = null;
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
