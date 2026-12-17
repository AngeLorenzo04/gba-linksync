import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:image/image.dart' as img;

import 'gba_keys.dart';

const int gbaWidth = 240;
const int gbaHeight = 160;
const int gbaRgbaSize = gbaWidth * gbaHeight * 4;

final class _MgbaBridgeOpaque extends ffi.Opaque {}

typedef _CoreVersionNative = ffi.Pointer<Utf8> Function();
typedef _CoreVersionDart = ffi.Pointer<Utf8> Function();

typedef _CreateNative = ffi.Pointer<_MgbaBridgeOpaque> Function(ffi.Uint32 sampleRate);
typedef _CreateDart = ffi.Pointer<_MgbaBridgeOpaque> Function(int sampleRate);

typedef _DestroyNative = ffi.Void Function(ffi.Pointer<_MgbaBridgeOpaque> ctx);
typedef _DestroyDart = void Function(ffi.Pointer<_MgbaBridgeOpaque> ctx);

typedef _LoadRomNative = ffi.Int32 Function(
  ffi.Pointer<_MgbaBridgeOpaque> ctx,
  ffi.Pointer<ffi.Uint8> data,
  ffi.Size size,
);
typedef _LoadRomDart = int Function(
  ffi.Pointer<_MgbaBridgeOpaque> ctx,
  ffi.Pointer<ffi.Uint8> data,
  int size,
);

typedef _ResetNative = ffi.Void Function(ffi.Pointer<_MgbaBridgeOpaque> ctx);
typedef _ResetDart = void Function(ffi.Pointer<_MgbaBridgeOpaque> ctx);

typedef _SetKeysNative = ffi.Void Function(ffi.Pointer<_MgbaBridgeOpaque> ctx, ffi.Uint16 mask);
typedef _SetKeysDart = void Function(ffi.Pointer<_MgbaBridgeOpaque> ctx, int mask);

typedef _StepFrameNative = ffi.Void Function(ffi.Pointer<_MgbaBridgeOpaque> ctx);
typedef _StepFrameDart = void Function(ffi.Pointer<_MgbaBridgeOpaque> ctx);

typedef _StepFramesNative = ffi.Void Function(
  ffi.Pointer<_MgbaBridgeOpaque> ctx,
  ffi.Int32 count,
  ffi.Int32 renderLast,
);
typedef _StepFramesDart = void Function(
  ffi.Pointer<_MgbaBridgeOpaque> ctx,
  int count,
  int renderLast,
);

typedef _SramHashNative = ffi.Uint64 Function(ffi.Pointer<_MgbaBridgeOpaque> ctx);
typedef _SramHashDart = int Function(ffi.Pointer<_MgbaBridgeOpaque> ctx);

typedef _VideoBufNative = ffi.Pointer<ffi.Uint8> Function(ffi.Pointer<_MgbaBridgeOpaque> ctx);
typedef _VideoBufDart = ffi.Pointer<ffi.Uint8> Function(ffi.Pointer<_MgbaBridgeOpaque> ctx);

typedef _CopyRgbaNative = ffi.Void Function(
  ffi.Pointer<_MgbaBridgeOpaque> ctx,
  ffi.Pointer<ffi.Uint8> outRgba,
);
typedef _CopyRgbaDart = void Function(
  ffi.Pointer<_MgbaBridgeOpaque> ctx,
  ffi.Pointer<ffi.Uint8> outRgba,
);

typedef MgbaPresentCallbackNative = ffi.Void Function(ffi.Pointer<ffi.Uint8> rgba);

typedef _StartLoopNative = ffi.Int32 Function(
  ffi.Pointer<_MgbaBridgeOpaque> ctx,
  ffi.Int32 targetFps,
  ffi.Pointer<ffi.NativeFunction<MgbaPresentCallbackNative>> presentCb,
);
typedef _StartLoopDart = int Function(
  ffi.Pointer<_MgbaBridgeOpaque> ctx,
  int targetFps,
  ffi.Pointer<ffi.NativeFunction<MgbaPresentCallbackNative>> presentCb,
);

typedef _StopLoopNative = ffi.Void Function(ffi.Pointer<_MgbaBridgeOpaque> ctx);
typedef _StopLoopDart = void Function(ffi.Pointer<_MgbaBridgeOpaque> ctx);

typedef _SetTargetFpsNative = ffi.Void Function(ffi.Pointer<_MgbaBridgeOpaque> ctx, ffi.Int32 targetFps);
typedef _SetTargetFpsDart = void Function(ffi.Pointer<_MgbaBridgeOpaque> ctx, int targetFps);

typedef _SetPausedNative = ffi.Void Function(ffi.Pointer<_MgbaBridgeOpaque> ctx, ffi.Int32 paused);
typedef _SetPausedDart = void Function(ffi.Pointer<_MgbaBridgeOpaque> ctx, int paused);

typedef _GetMeasuredFpsX10Native = ffi.Uint32 Function(ffi.Pointer<_MgbaBridgeOpaque> ctx);
typedef _GetMeasuredFpsX10Dart = int Function(ffi.Pointer<_MgbaBridgeOpaque> ctx);

typedef _PresentAndroidSurfaceNative = ffi.Int32 Function(ffi.Pointer<_MgbaBridgeOpaque> ctx);
typedef _PresentAndroidSurfaceDart = int Function(ffi.Pointer<_MgbaBridgeOpaque> ctx);

typedef _SetAudioEnabledNative = ffi.Int32 Function(ffi.Pointer<_MgbaBridgeOpaque> ctx, ffi.Int32 enabled);
typedef _SetAudioEnabledDart = int Function(ffi.Pointer<_MgbaBridgeOpaque> ctx, int enabled);

typedef _SetAudioVolumeNative = ffi.Void Function(ffi.Pointer<_MgbaBridgeOpaque> ctx, ffi.Float volume);
typedef _SetAudioVolumeDart = void Function(ffi.Pointer<_MgbaBridgeOpaque> ctx, double volume);

typedef _IsAudioActiveNative = ffi.Int32 Function(ffi.Pointer<_MgbaBridgeOpaque> ctx);
typedef _IsAudioActiveDart = int Function(ffi.Pointer<_MgbaBridgeOpaque> ctx);

typedef _CloneSramNative = ffi.Size Function(
  ffi.Pointer<_MgbaBridgeOpaque> ctx,
  ffi.Pointer<ffi.Pointer<ffi.Uint8>> outBuf,
);
typedef _CloneSramDart = int Function(
  ffi.Pointer<_MgbaBridgeOpaque> ctx,
  ffi.Pointer<ffi.Pointer<ffi.Uint8>> outBuf,
);

typedef _RestoreSramNative = ffi.Int32 Function(
  ffi.Pointer<_MgbaBridgeOpaque> ctx,
  ffi.Pointer<ffi.Uint8> data,
  ffi.Size size,
);
typedef _RestoreSramDart = int Function(
  ffi.Pointer<_MgbaBridgeOpaque> ctx,
  ffi.Pointer<ffi.Uint8> data,
  int size,
);

typedef _FreeNative = ffi.Void Function(ffi.Pointer<ffi.Void> ptr);
typedef _FreeDart = void Function(ffi.Pointer<ffi.Void> ptr);

class MgbaBridgeBindings {
  final ffi.DynamicLibrary _lib;

  late final _CoreVersionDart _coreVersion;
  late final _CreateDart _create;
  late final _DestroyDart _destroy;
  late final _LoadRomDart _loadRomBytes;
  late final _ResetDart _reset;
  late final _SetKeysDart _setKeys;
  late final _StepFrameDart _stepFrame;
  late final _StepFrameDart _stepFrameFast;
  late final _StepFramesDart _stepFrames;
  late final _SramHashDart _sramHash;
  late final _VideoBufDart _videoBuffer;
  late final _CopyRgbaDart _copyRgba;
  late final _StartLoopDart _startLoop;
  late final _StopLoopDart _stopLoop;
  late final _SetTargetFpsDart _setTargetFps;
  late final _SetPausedDart _setPaused;
  late final _GetMeasuredFpsX10Dart _getMeasuredFpsX10;
  late final _PresentAndroidSurfaceDart _presentAndroidSurface;
  late final _SetAudioEnabledDart _setAudioEnabled;
  late final _SetAudioVolumeDart _setAudioVolume;
  late final _IsAudioActiveDart _isAudioActive;
  late final _CloneSramDart _cloneSram;
  late final _RestoreSramDart _restoreSram;
  late final _FreeDart _nativeFree;

  MgbaBridgeBindings._(this._lib) {
    _coreVersion = _lib.lookupFunction<_CoreVersionNative, _CoreVersionDart>('mgba_bridge_core_version');
    _create = _lib.lookupFunction<_CreateNative, _CreateDart>('mgba_bridge_create');
    _destroy = _lib.lookupFunction<_DestroyNative, _DestroyDart>('mgba_bridge_destroy');
    _loadRomBytes = _lib.lookupFunction<_LoadRomNative, _LoadRomDart>('mgba_bridge_load_rom_bytes');
    _reset = _lib.lookupFunction<_ResetNative, _ResetDart>('mgba_bridge_reset');
    _setKeys = _lib.lookupFunction<_SetKeysNative, _SetKeysDart>('mgba_bridge_set_keys', isLeaf: true);
    _stepFrame = _lib.lookupFunction<_StepFrameNative, _StepFrameDart>('mgba_bridge_step_frame', isLeaf: true);
    _stepFrameFast = _lib.lookupFunction<_StepFrameNative, _StepFrameDart>('mgba_bridge_step_frame_fast', isLeaf: true);
    _stepFrames = _lib.lookupFunction<_StepFramesNative, _StepFramesDart>('mgba_bridge_step_frames', isLeaf: true);
    _sramHash = _lib.lookupFunction<_SramHashNative, _SramHashDart>('mgba_bridge_sram_hash', isLeaf: true);
    _videoBuffer = _lib.lookupFunction<_VideoBufNative, _VideoBufDart>('mgba_bridge_video_buffer', isLeaf: true);
    _copyRgba = _lib.lookupFunction<_CopyRgbaNative, _CopyRgbaDart>('mgba_bridge_copy_rgba', isLeaf: true);
    _startLoop = _lib.lookupFunction<_StartLoopNative, _StartLoopDart>('mgba_bridge_start_loop');
    _stopLoop = _lib.lookupFunction<_StopLoopNative, _StopLoopDart>('mgba_bridge_stop_loop');
    _setTargetFps = _lib.lookupFunction<_SetTargetFpsNative, _SetTargetFpsDart>('mgba_bridge_set_target_fps', isLeaf: true);
    _setPaused = _lib.lookupFunction<_SetPausedNative, _SetPausedDart>('mgba_bridge_set_paused', isLeaf: true);
    _getMeasuredFpsX10 = _lib.lookupFunction<_GetMeasuredFpsX10Native, _GetMeasuredFpsX10Dart>(
      'mgba_bridge_get_measured_fps_x10',
      isLeaf: true,
    );
    _presentAndroidSurface = _lib.lookupFunction<_PresentAndroidSurfaceNative, _PresentAndroidSurfaceDart>(
      'mgba_bridge_present_android_surface',
      isLeaf: true,
    );
    _setAudioEnabled = _lib.lookupFunction<_SetAudioEnabledNative, _SetAudioEnabledDart>(
      'mgba_bridge_set_audio_enabled',
    );
    _setAudioVolume = _lib.lookupFunction<_SetAudioVolumeNative, _SetAudioVolumeDart>(
      'mgba_bridge_set_audio_volume',
      isLeaf: true,
    );
    _isAudioActive = _lib.lookupFunction<_IsAudioActiveNative, _IsAudioActiveDart>(
      'mgba_bridge_is_audio_active',
      isLeaf: true,
    );
    _cloneSram = _lib.lookupFunction<_CloneSramNative, _CloneSramDart>('mgba_bridge_clone_sram');
    _restoreSram = _lib.lookupFunction<_RestoreSramNative, _RestoreSramDart>('mgba_bridge_restore_sram');
    _nativeFree = _lib.lookupFunction<_FreeNative, _FreeDart>('mgba_bridge_free');
  }

  static MgbaBridgeBindings? _cached;

  /// Opens libmgba_bridge.so from standard bundle paths or local dev build dir.
  static MgbaBridgeBindings open({String? overridePath}) {
    if (_cached != null && overridePath == null) return _cached!;

    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final candidates = <String>[
      ?overridePath,
      if (Platform.isWindows) ...[
        '$exeDir\\mgba_bridge.dll',
        'mgba_bridge.dll',
        '../native/mgba_bridge/build-windows/Release/mgba_bridge.dll',
      ] else ...[
        if (Platform.isLinux) '$exeDir/lib/libmgba_bridge.so',
        'libmgba_bridge.so',
        '../native/mgba_bridge/build-linux/libmgba_bridge.so',
        'native/mgba_bridge/build-linux/libmgba_bridge.so',
      ],
    ];

    Object? lastErr;
    for (final path in candidates) {
      try {
        final lib = ffi.DynamicLibrary.open(path);
        final b = MgbaBridgeBindings._(lib);
        if (overridePath == null) _cached = b;
        return b;
      } catch (e) {
        lastErr = e;
      }
    }
    throw StateError('Failed to load libmgba_bridge.so (checked $candidates): $lastErr');
  }
}

/// High-level wrapper around a single live mGBA core instance.
class MgbaEmulator {
  final MgbaBridgeBindings _bindings;
  ffi.Pointer<_MgbaBridgeOpaque>? _ctx;
  bool _romLoaded = false;

  MgbaEmulator({MgbaBridgeBindings? bindings, int sampleRate = 44100})
      : _bindings = bindings ?? MgbaBridgeBindings.open() {
    _ctx = _bindings._create(sampleRate);
    if (_ctx == null || _ctx == ffi.nullptr) {
      throw StateError('mgba_bridge_create returned nullptr');
    }
  }

  String get coreVersion => _bindings._coreVersion().toDartString();
  bool get isRomLoaded => _romLoaded;

  bool loadRomBytes(Uint8List romBytes) {
    final ctx = _ensureOpen();
    final ptr = calloc<ffi.Uint8>(romBytes.length);
    try {
      ptr.asTypedList(romBytes.length).setAll(0, romBytes);
      final ok = _bindings._loadRomBytes(ctx, ptr, romBytes.length) == 1;
      _romLoaded = ok;
      return ok;
    } finally {
      calloc.free(ptr);
    }
  }

  void setKeys(int mask) {
    final ctx = _ensureOpen();
    _bindings._setKeys(ctx, mask & GbaKeys.gbaHardwareMask);
  }

  void reset() {
    final ctx = _ensureOpen();
    _bindings._reset(ctx);
  }

  void stepFrame() {
    final ctx = _ensureOpen();
    if (!_romLoaded) return;
    _bindings._stepFrame(ctx);
  }

  /// Steps one frame without RGBA conversion (for frameskip / fast-forward intermediate frames).
  void stepFrameFast() {
    final ctx = _ensureOpen();
    if (!_romLoaded) return;
    _bindings._stepFrameFast(ctx);
  }

  /// Steps [count] frames in a single native C batch, skipping intermediate PPU software rendering.
  void stepFrames(int count, {bool renderLast = true}) {
    final ctx = _ensureOpen();
    if (!_romLoaded || count <= 0) return;
    _bindings._stepFrames(ctx, count, renderLast ? 1 : 0);
  }

  /// Fast native C FNV-1a hash of non-blank SRAM/Flash/EEPROM (0 if uninitialized/blank).
  int sramHash() {
    final ctx = _ensureOpen();
    if (!_romLoaded) return 0;
    return _bindings._sramHash(ctx);
  }

  /// Raw native pointer to the internal 240x160x4 RGBA8888 framebuffer (zero-copy for native GPU textures).
  ffi.Pointer<ffi.Uint8> get videoBufferPointer {
    final ctx = _ensureOpen();
    return _bindings._videoBuffer(ctx);
  }

  /// Copies the current 240x160 RGBA8888 frame into a reusable buffer (zero per-frame alloc).
  void copyRgbaFrameInto(Uint8List target) {
    final ctx = _ensureOpen();
    final ptr = _bindings._videoBuffer(ctx);
    if (ptr == ffi.nullptr) return;
    target.setRange(0, gbaRgbaSize, ptr.asTypedList(gbaRgbaSize));
  }

  /// Starts the dedicated native C emulation thread (Linux Desktop) with direct GPU texture presentation.
  bool startNativeLoop({
    required int targetFps,
    required ffi.Pointer<ffi.NativeFunction<MgbaPresentCallbackNative>> presentCallback,
  }) {
    final ctx = _ensureOpen();
    if (!_romLoaded || presentCallback == ffi.nullptr) return false;
    return _bindings._startLoop(ctx, targetFps, presentCallback) == 1;
  }

  /// Stops and joins the native C emulation thread if running.
  void stopNativeLoop() {
    final ctx = _ctx;
    if (ctx == null || ctx == ffi.nullptr) return;
    _bindings._stopLoop(ctx);
  }

  /// Atomically updates the target FPS (0 = MAX Turbo) of the running native C thread.
  void setNativeTargetFps(int targetFps) {
    final ctx = _ctx;
    if (ctx == null || ctx == ffi.nullptr) return;
    _bindings._setTargetFps(ctx, targetFps);
  }

  /// Atomically pauses or resumes the running native C thread.
  void setNativePaused(bool paused) {
    final ctx = _ctx;
    if (ctx == null || ctx == ffi.nullptr) return;
    _bindings._setPaused(ctx, paused ? 1 : 0);
  }

  /// Reads the atomically measured emulation FPS from the native C thread.
  double get nativeMeasuredFps {
    final ctx = _ctx;
    if (ctx == null || ctx == ffi.nullptr) return 0.0;
    return _bindings._getMeasuredFpsX10(ctx) / 10.0;
  }

  /// Presents the current 240x160 RGBA frame directly to Android's zero-copy SurfaceTexture ANativeWindow.
  bool presentAndroidSurface() {
    final ctx = _ctx;
    if (ctx == null || ctx == ffi.nullptr) return false;
    return _bindings._presentAndroidSurface(ctx) == 1;
  }

  /// Starts or stops native low-latency stereo audio playback (PulseAudio/PipeWire/ALSA, WASAPI, AAudio).
  bool setAudioEnabled(bool enabled) {
    final ctx = _ctx;
    if (ctx == null || ctx == ffi.nullptr) return false;
    return _bindings._setAudioEnabled(ctx, enabled ? 1 : 0) == 1;
  }

  /// Adjusts master stereo volume in [0.0 .. 1.0] (lock-free).
  void setAudioVolume(double volume) {
    final ctx = _ctx;
    if (ctx == null || ctx == ffi.nullptr) return;
    _bindings._setAudioVolume(ctx, volume.clamp(0.0, 1.0));
  }

  /// Whether the native audio output device is currently active.
  bool get isAudioActive {
    final ctx = _ctx;
    if (ctx == null || ctx == ffi.nullptr) return false;
    return _bindings._isAudioActive(ctx) == 1;
  }

  /// Copies the current 240x160 RGBA8888 frame out of native memory (thread-safe).
  Uint8List copyRgbaFrame() {
    final ctx = _ensureOpen();
    final ptr = calloc<ffi.Uint8>(gbaRgbaSize);
    try {
      _bindings._copyRgba(ctx, ptr);
      return Uint8List.fromList(ptr.asTypedList(gbaRgbaSize));
    } finally {
      calloc.free(ptr);
    }
  }

  /// Encodes the current framebuffer into a PNG screenshot synchronously.
  Uint8List capturePngScreenshot() {
    return _encodeRgbaToPng(copyRgbaFrame());
  }

  /// Encodes the current framebuffer into PNG on a background Isolate (zero UI frame drops).
  Future<Uint8List> capturePngScreenshotAsync() {
    final rgbaCopy = copyRgbaFrame();
    return Isolate.run(() => _encodeRgbaToPng(rgbaCopy));
  }

  static Uint8List _encodeRgbaToPng(Uint8List rgba) {
    final image = img.Image.fromBytes(
      width: gbaWidth,
      height: gbaHeight,
      bytes: rgba.buffer,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
    return Uint8List.fromList(img.encodePng(image, level: 1));
  }

  /// Clones SRAM/Flash/EEPROM save data from the running core.
  Uint8List? cloneSram() {
    final ctx = _ensureOpen();
    if (!_romLoaded) return null;
    final outPtr = calloc<ffi.Pointer<ffi.Uint8>>();
    try {
      final size = _bindings._cloneSram(ctx, outPtr);
      final dataPtr = outPtr.value;
      if (size == 0 || dataPtr == ffi.nullptr) {
        return null;
      }
      final copy = Uint8List.fromList(dataPtr.asTypedList(size));
      _bindings._nativeFree(dataPtr.cast<ffi.Void>());
      return copy;
    } finally {
      calloc.free(outPtr);
    }
  }

  /// Restores SRAM/Flash/EEPROM save data into the running core.
  bool restoreSram(Uint8List sramBytes) {
    final ctx = _ensureOpen();
    if (!_romLoaded || sramBytes.isEmpty) return false;
    final ptr = calloc<ffi.Uint8>(sramBytes.length);
    try {
      ptr.asTypedList(sramBytes.length).setAll(0, sramBytes);
      return _bindings._restoreSram(ctx, ptr, sramBytes.length) == 1;
    } finally {
      calloc.free(ptr);
    }
  }

  void dispose() {
    final ctx = _ctx;
    if (ctx != null && ctx != ffi.nullptr) {
      _bindings._destroy(ctx);
      _ctx = null;
      _romLoaded = false;
    }
  }

  ffi.Pointer<_MgbaBridgeOpaque> _ensureOpen() {
    final ctx = _ctx;
    if (ctx == null || ctx == ffi.nullptr) {
      throw StateError('MgbaEmulator has been disposed');
    }
    return ctx;
  }
}

/// Atomic file write helper: writes to .tmp and renames so saves are never half-written.
Future<void> writeBytesAtomically(File target, Uint8List data) async {
  await target.parent.create(recursive: true);
  final tmp = File('${target.path}.tmp');
  await tmp.writeAsBytes(data, flush: true);
  await tmp.rename(target.path);
}
