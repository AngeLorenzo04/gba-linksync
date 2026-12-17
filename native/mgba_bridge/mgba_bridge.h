#ifndef MGBA_BRIDGE_H
#define MGBA_BRIDGE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#if defined(_WIN32)
#define MGBA_BRIDGE_API __declspec(dllexport)
#else
#define MGBA_BRIDGE_API __attribute__((visibility("default")))
#endif

#define MGBA_BRIDGE_WIDTH 240
#define MGBA_BRIDGE_HEIGHT 160
#define MGBA_BRIDGE_RGBA_SIZE (MGBA_BRIDGE_WIDTH * MGBA_BRIDGE_HEIGHT * 4)

typedef struct MgbaBridge MgbaBridge;

MGBA_BRIDGE_API const char* mgba_bridge_core_version(void);
MGBA_BRIDGE_API MgbaBridge* mgba_bridge_create(uint32_t sample_rate);
MGBA_BRIDGE_API void mgba_bridge_destroy(MgbaBridge* ctx);

/* Load a GBA ROM from memory bytes (copied internally so caller may free). Returns 1 on success, 0 on failure. */
MGBA_BRIDGE_API int mgba_bridge_load_rom_bytes(MgbaBridge* ctx, const uint8_t* data, size_t size);

/* Reset the GBA core. */
MGBA_BRIDGE_API void mgba_bridge_reset(MgbaBridge* ctx);

/* Set active GBA buttons bitmask (bits 0..9 match GBAKey & LinkSync UDP protocol). */
MGBA_BRIDGE_API void mgba_bridge_set_keys(MgbaBridge* ctx, uint16_t keys_mask);

/* Run one GBA video frame (~59.7275 Hz) and update internal RGBA framebuffer. */
MGBA_BRIDGE_API void mgba_bridge_step_frame(MgbaBridge* ctx);

/* Run one GBA frame without copying RGBA pixels (used for fast-forward / frameskip). */
MGBA_BRIDGE_API void mgba_bridge_step_frame_fast(MgbaBridge* ctx);

/* Run `count` GBA frames in a single native C batch, skipping PPU software rendering on
   intermediate frames for ultra-fast Turbo / Fast-Forward (500-1000+ FPS on desktop). */
MGBA_BRIDGE_API void mgba_bridge_step_frames(MgbaBridge* ctx, int count, int render_last);

/* Fast 64-bit FNV-1a hash of current SRAM/Flash/EEPROM (0 if empty/uninitialized). */
MGBA_BRIDGE_API uint64_t mgba_bridge_sram_hash(MgbaBridge* ctx);

/* Pointer to internal 240x160x4 RGBA8888 framebuffer (valid until destroy). */
MGBA_BRIDGE_API const uint8_t* mgba_bridge_video_buffer(const MgbaBridge* ctx);

/* Thread-safe copy of the latest 240x160x4 RGBA8888 framebuffer into caller buffer. */
MGBA_BRIDGE_API void mgba_bridge_copy_rgba(MgbaBridge* ctx, uint8_t* out_rgba);

/* Callback invoked by the dedicated native emulation thread whenever a new RGBA frame is ready. */
typedef void (*MgbaPresentCallback)(const uint8_t* rgba);

/* Start a dedicated native emulation thread decoupled from the UI thread (Linux desktop).
   target_fps: 60/90/120/144/240, or 0 for MAX Turbo.
   Returns 1 if started, 0 if unsupported on this platform or ROM not loaded. */
MGBA_BRIDGE_API int mgba_bridge_start_loop(MgbaBridge* ctx, int target_fps, MgbaPresentCallback present_cb);

/* Stop and join the native emulation thread (safe to call even if not running). */
MGBA_BRIDGE_API void mgba_bridge_stop_loop(MgbaBridge* ctx);

/* Atomically update target FPS (0 = MAX Turbo) while the native emulation loop is running. */
MGBA_BRIDGE_API void mgba_bridge_set_target_fps(MgbaBridge* ctx, int target_fps);

/* Atomically pause/resume (1 = paused, 0 = running) the native emulation loop. */
MGBA_BRIDGE_API void mgba_bridge_set_paused(MgbaBridge* ctx, int paused);

/* Atomically read measured emulation FPS * 10 (e.g., 600 = 60.0 FPS, 1200 = 120.0 FPS). */
MGBA_BRIDGE_API uint32_t mgba_bridge_get_measured_fps_x10(const MgbaBridge* ctx);

/* Present current 240x160 RGBA frame directly to Android SurfaceTexture ANativeWindow (zero-copy).
   Returns 1 on success, 0 if no surface is bound or on non-Android platforms. */
MGBA_BRIDGE_API int mgba_bridge_present_android_surface(MgbaBridge* ctx);

/* Enable (1) or disable (0) native low-latency stereo audio output via miniaudio
   (PulseAudio/PipeWire/ALSA on Linux, WASAPI on Windows, AAudio/OpenSL ES on Android).
   Returns 1 if audio playback is active, 0 if disabled or no audio device available. */
MGBA_BRIDGE_API int mgba_bridge_set_audio_enabled(MgbaBridge* ctx, int enabled);

/* Set master audio volume in [0.0f .. 1.0f] (lock-free, safe to call at any time). */
MGBA_BRIDGE_API void mgba_bridge_set_audio_volume(MgbaBridge* ctx, float volume);

/* Returns 1 if native audio output device is currently active and running, 0 otherwise. */
MGBA_BRIDGE_API int mgba_bridge_is_audio_active(const MgbaBridge* ctx);

/* Drain interleaved stereo int16 PCM samples produced since last call. Returns number of stereo frames written. */
MGBA_BRIDGE_API int mgba_bridge_read_audio(MgbaBridge* ctx, int16_t* out_stereo_pcm, int max_frames);

/* Clone SRAM/Flash/EEPROM save data into a newly allocated buffer (caller frees via mgba_bridge_free). Returns size in bytes. */
MGBA_BRIDGE_API size_t mgba_bridge_clone_sram(MgbaBridge* ctx, uint8_t** out_buf);

/* Restore SRAM/Flash/EEPROM save data into the running core. Returns 1 on success, 0 on failure. */
MGBA_BRIDGE_API int mgba_bridge_restore_sram(MgbaBridge* ctx, const uint8_t* data, size_t size);

/* Free buffer allocated by mgba_bridge_clone_sram. */
MGBA_BRIDGE_API void mgba_bridge_free(void* ptr);

/* Read title (up to 12 chars) and game code (e.g. "AGB-XXXX") from loaded ROM header. */
MGBA_BRIDGE_API void mgba_bridge_get_game_info(const MgbaBridge* ctx, char* title_out16, char* code_out16);

#ifdef __cplusplus
}
#endif

#endif /* MGBA_BRIDGE_H */
