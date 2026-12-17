#if defined(__linux__) && !defined(__ANDROID__)
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#define MGBA_BRIDGE_HAS_PTHREAD 1
#define MGBA_BRIDGE_HAS_WINTHREAD 0
#include <errno.h>
#include <pthread.h>
#include <sched.h>
#include <stdatomic.h>
#include <sys/prctl.h>
#include <time.h>
#elif defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <mmsystem.h>
#define MGBA_BRIDGE_HAS_PTHREAD 0
#define MGBA_BRIDGE_HAS_WINTHREAD 1
#else
#define MGBA_BRIDGE_HAS_PTHREAD 0
#define MGBA_BRIDGE_HAS_WINTHREAD 0
#endif

#if defined(__ANDROID__)
#include <android/native_window.h>
#include <android/native_window_jni.h>
#include <jni.h>
#include <pthread.h>
#endif

#include "mgba_bridge.h"
#include "miniaudio_config.h"

#include <stdlib.h>
#include <string.h>

#define MGBA_AUDIO_RB_FRAMES 8192
#define GBA_CYCLES_PER_FRAME 280896.0
#define GBA_CLOCK_60HZ (GBA_CYCLES_PER_FRAME * 60.0)

#include <mgba/core/blip_buf.h>
#include <mgba/core/core.h>
#include <mgba/core/log.h>
#include <mgba/core/version.h>
#include <mgba/gba/core.h>
#include <mgba/gba/interface.h>
#include <mgba/internal/gba/gba.h>
#include <mgba/internal/gba/savedata.h>
#include <mgba-util/vfs.h>

struct MgbaBridge {
    struct mCore* core;
    color_t video_buf[MGBA_BRIDGE_WIDTH * MGBA_BRIDGE_HEIGHT];
    uint8_t rgba_buf[MGBA_BRIDGE_RGBA_SIZE];
    uint32_t sample_rate;
    int rom_loaded;
    uint64_t cached_sram_hash;
    int sram_hash_dirty;
    ma_pcm_rb audio_rb;
    ma_device audio_dev;
    int audio_rb_inited;
    int audio_dev_inited;
    int audio_dev_started;
    volatile int audio_volume_q8;
    int16_t last_audio_l;
    int16_t last_audio_r;
    int drc_state;
#if MGBA_BRIDGE_HAS_PTHREAD
    pthread_mutex_t core_mutex;
    pthread_t worker_thread;
    int thread_created;
    atomic_int loop_active;
    atomic_int loop_paused;
    atomic_int target_fps;
    atomic_uint_fast16_t atomic_keys;
    atomic_uint_fast32_t measured_fps_x10;
    MgbaPresentCallback present_cb;
#elif MGBA_BRIDGE_HAS_WINTHREAD
    CRITICAL_SECTION core_mutex;
    HANDLE worker_thread;
    int thread_created;
    volatile LONG loop_active;
    volatile LONG loop_paused;
    volatile LONG target_fps;
    volatile LONG atomic_keys;
    volatile LONG measured_fps_x10;
    MgbaPresentCallback present_cb;
#endif
};

#if MGBA_BRIDGE_HAS_PTHREAD
#define CORE_LOCK(ctx) pthread_mutex_lock(&(ctx)->core_mutex)
#define CORE_UNLOCK(ctx) pthread_mutex_unlock(&(ctx)->core_mutex)

static inline int64_t monotonic_now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000000000LL + (int64_t)ts.tv_nsec;
}

/* High-resolution monotonic sleep using kernel HRtimer (PR_SET_TIMERSLACK = 1ns).
   Avoids sched_yield() spin-loops which surrender CFS timeslices to sibling OpenGL/UI
   threads on power-throttled laptop CPUs! */
static inline void sleep_until_monotonic_ns(int64_t target_ns) {
    struct timespec ts;
    ts.tv_sec = (time_t)(target_ns / 1000000000LL);
    ts.tv_nsec = (long)(target_ns % 1000000000LL);
    while (clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &ts, NULL) == EINTR) {
        /* Resume if interrupted */
    }
}
#elif MGBA_BRIDGE_HAS_WINTHREAD
#define CORE_LOCK(ctx) EnterCriticalSection(&(ctx)->core_mutex)
#define CORE_UNLOCK(ctx) LeaveCriticalSection(&(ctx)->core_mutex)

static double g_qpc_ns_scale = 0.0;

static inline int64_t monotonic_now_ns(void) {
    LARGE_INTEGER cnt;
    QueryPerformanceCounter(&cnt);
    return (int64_t)((double)cnt.QuadPart * g_qpc_ns_scale);
}

static inline void sleep_until_monotonic_ns(int64_t target_ns) {
    const int64_t kSpinMarginNs = 1800000LL; /* 1.8 ms hybrid spin margin for Windows timer */
    int64_t now = monotonic_now_ns();
    while (target_ns - now > kSpinMarginNs) {
        DWORD ms = (DWORD)((target_ns - now - kSpinMarginNs) / 1000000LL);
        Sleep(ms > 0 ? ms : 1);
        now = monotonic_now_ns();
    }
    while (monotonic_now_ns() < target_ns) {
        SwitchToThread();
    }
}
#else
#define CORE_LOCK(ctx) ((void)0)
#define CORE_UNLOCK(ctx) ((void)0)
#endif

static void silent_log_handler(struct mLogger* logger, int category, enum mLogLevel level, const char* format, va_list args) {
    (void)logger;
    (void)category;
    (void)level;
    (void)format;
    (void)args;
}

static struct mLogger g_silent_logger = {
    .log = silent_log_handler,
};

const char* mgba_bridge_core_version(void) {
    return projectVersion;
}

MgbaBridge* mgba_bridge_create(uint32_t sample_rate) {
    mLogSetDefaultLogger(&g_silent_logger);

    MgbaBridge* ctx = (MgbaBridge*)calloc(1, sizeof(MgbaBridge));
    if (!ctx) {
        return NULL;
    }

    ctx->sram_hash_dirty = 1;
    ctx->cached_sram_hash = 0;
    ctx->audio_volume_q8 = 230; /* Default ~90% master volume */
    ctx->drc_state = 0;

#if MGBA_BRIDGE_HAS_PTHREAD
    pthread_mutex_init(&ctx->core_mutex, NULL);
    atomic_init(&ctx->loop_active, 0);
    atomic_init(&ctx->loop_paused, 0);
    atomic_init(&ctx->target_fps, 60);
    atomic_init(&ctx->atomic_keys, 0);
    atomic_init(&ctx->measured_fps_x10, 0);
#elif MGBA_BRIDGE_HAS_WINTHREAD
    InitializeCriticalSection(&ctx->core_mutex);
    ctx->loop_active = 0;
    ctx->loop_paused = 0;
    ctx->target_fps = 60;
    ctx->atomic_keys = 0;
    ctx->measured_fps_x10 = 0;
    if (g_qpc_ns_scale == 0.0) {
        LARGE_INTEGER freq;
        QueryPerformanceFrequency(&freq);
        g_qpc_ns_scale = 1e9 / (double)freq.QuadPart;
    }
#endif

    ctx->sample_rate = sample_rate > 0 ? sample_rate : 44100;
    ctx->core = GBACoreCreate();
    if (!ctx->core) {
#if MGBA_BRIDGE_HAS_PTHREAD
        pthread_mutex_destroy(&ctx->core_mutex);
#elif MGBA_BRIDGE_HAS_WINTHREAD
        DeleteCriticalSection(&ctx->core_mutex);
#endif
        free(ctx);
        return NULL;
    }

    ctx->core->init(ctx->core);
    mCoreInitConfig(ctx->core, NULL);

    struct mCoreOptions opts;
    memset(&opts, 0, sizeof(opts));
    opts.useBios = false;
    opts.skipBios = true;
    opts.sampleRate = ctx->sample_rate;
    opts.audioBuffers = 1024;
    opts.volume = 0x100; /* 100% GBA master mixer volume (0x100 = GBA_AUDIO_VOLUME_MAX) */
    opts.mute = false;
    opts.frameskip = 0;
    opts.videoSync = false;
    opts.audioSync = false;
    opts.rewindEnable = false;
    opts.interframeBlending = false;
    mCoreConfigLoadDefaults(&ctx->core->config, &opts);
    mCoreLoadConfig(ctx->core);

    ctx->core->setVideoBuffer(ctx->core, ctx->video_buf, MGBA_BRIDGE_WIDTH);
    ctx->core->setAudioBufferSize(ctx->core, 2048);

    double freq = (double)ctx->core->frequency(ctx->core);
    struct blip_t* left = ctx->core->getAudioChannel(ctx->core, 0);
    struct blip_t* right = ctx->core->getAudioChannel(ctx->core, 1);
    if (left) {
        blip_set_rates(left, freq, (double)ctx->sample_rate);
    }
    if (right) {
        blip_set_rates(right, freq, (double)ctx->sample_rate);
    }

    return ctx;
}

void mgba_bridge_destroy(MgbaBridge* ctx) {
    if (!ctx) {
        return;
    }
    mgba_bridge_stop_loop(ctx);
    if (ctx->audio_dev_inited) {
        ctx->audio_dev_started = 0;
        ma_device_uninit(&ctx->audio_dev);
        ctx->audio_dev_inited = 0;
    }
    if (ctx->audio_rb_inited) {
        ma_pcm_rb_uninit(&ctx->audio_rb);
        ctx->audio_rb_inited = 0;
    }
    if (ctx->core) {
        if (ctx->rom_loaded) {
            ctx->core->unloadROM(ctx->core);
        }
        mCoreConfigDeinit(&ctx->core->config);
        ctx->core->deinit(ctx->core);
    }
#if MGBA_BRIDGE_HAS_PTHREAD
    pthread_mutex_destroy(&ctx->core_mutex);
#elif MGBA_BRIDGE_HAS_WINTHREAD
    DeleteCriticalSection(&ctx->core_mutex);
#endif
    free(ctx);
}

int mgba_bridge_load_rom_bytes(MgbaBridge* ctx, const uint8_t* data, size_t size) {
    if (!ctx || !ctx->core || !data || size == 0) {
        return 0;
    }
    CORE_LOCK(ctx);
    if (ctx->rom_loaded) {
        ctx->core->unloadROM(ctx->core);
        ctx->rom_loaded = 0;
    }

    struct VFile* vf = VFileMemChunk(data, size);
    if (!vf) {
        CORE_UNLOCK(ctx);
        return 0;
    }
    if (!ctx->core->loadROM(ctx->core, vf)) {
        vf->close(vf);
        CORE_UNLOCK(ctx);
        return 0;
    }
    ctx->core->reset(ctx->core);
    ctx->rom_loaded = 1;
    ctx->sram_hash_dirty = 1;
    ctx->cached_sram_hash = 0;
    ctx->audio_volume_q8 = 230; /* Default ~90% master volume */
    ctx->drc_state = 0;
    CORE_UNLOCK(ctx);
    return 1;
}

void mgba_bridge_reset(MgbaBridge* ctx) {
    if (!ctx || !ctx->core) {
        return;
    }
    CORE_LOCK(ctx);
    if (ctx->rom_loaded) {
        ctx->core->reset(ctx->core);
        ctx->sram_hash_dirty = 1;
    }
    CORE_UNLOCK(ctx);
}

void mgba_bridge_set_keys(MgbaBridge* ctx, uint16_t keys_mask) {
    if (!ctx || !ctx->core) {
        return;
    }
    uint16_t masked = (uint16_t)(keys_mask & 0x03FFu);
#if MGBA_BRIDGE_HAS_PTHREAD
    atomic_store_explicit(&ctx->atomic_keys, masked, memory_order_relaxed);
    if (atomic_load_explicit(&ctx->loop_active, memory_order_acquire)) {
        return;
    }
#elif MGBA_BRIDGE_HAS_WINTHREAD
    InterlockedExchange(&ctx->atomic_keys, (LONG)masked);
    if (InterlockedCompareExchange(&ctx->loop_active, 0, 0) != 0) {
        return;
    }
#endif
    CORE_LOCK(ctx);
    ctx->core->setKeys(ctx->core, (uint32_t)masked);
    CORE_UNLOCK(ctx);
}

static inline void drain_unused_audio(MgbaBridge* ctx) {
    struct blip_t* left = ctx->core->getAudioChannel(ctx->core, 0);
    struct blip_t* right = ctx->core->getAudioChannel(ctx->core, 1);
    if (left && blip_samples_avail(left) > 4096) {
        blip_clear(left);
    }
    if (right && blip_samples_avail(right) > 4096) {
        blip_clear(right);
    }
}

static void mgba_audio_data_callback(ma_device* pDevice, void* pOutput, const void* pInput, ma_uint32 frameCount) {
    (void)pInput;
    MgbaBridge* ctx = (MgbaBridge*)pDevice->pUserData;
    int16_t* out = (int16_t*)pOutput;
    if (!ctx || !ctx->audio_rb_inited) {
        memset(out, 0, (size_t)frameCount * 2 * sizeof(int16_t));
        return;
    }

    const int vol = ctx->audio_volume_q8;
    int16_t last_l = ctx->last_audio_l;
    int16_t last_r = ctx->last_audio_r;
    ma_uint32 written = 0;

    while (written < frameCount) {
        ma_uint32 chunk = frameCount - written;
        void* rb_ptr = NULL;
        if (ma_pcm_rb_acquire_read(&ctx->audio_rb, &chunk, &rb_ptr) != MA_SUCCESS || chunk == 0) {
            break;
        }
        const int16_t* src = (const int16_t*)rb_ptr;
        int16_t* dst = out + written * 2;
        if (vol <= 0) {
            memset(dst, 0, (size_t)chunk * 2 * sizeof(int16_t));
            last_l = 0;
            last_r = 0;
        } else {
            for (ma_uint32 i = 0; i < chunk; ++i) {
                last_l = (int16_t)(((int)src[i * 2] * vol) >> 8);
                last_r = (int16_t)(((int)src[i * 2 + 1] * vol) >> 8);
                dst[i * 2] = last_l;
                dst[i * 2 + 1] = last_r;
            }
        }
        ma_pcm_rb_commit_read(&ctx->audio_rb, chunk);
        written += chunk;
    }

    /* Smooth exponential anti-pop decay to 0 on pause or temporary buffer underrun */
    while (written < frameCount) {
        last_l = (int16_t)(((int)last_l * 31) / 32);
        last_r = (int16_t)(((int)last_r * 31) / 32);
        out[written * 2] = last_l;
        out[written * 2 + 1] = last_r;
        written++;
    }

    ctx->last_audio_l = last_l;
    ctx->last_audio_r = last_r;
}

static void pump_audio_to_ringbuffer_locked(MgbaBridge* ctx, int batch_frames) {
    if (!ctx->audio_rb_inited) {
        drain_unused_audio(ctx);
        return;
    }
    struct blip_t* left = ctx->core->getAudioChannel(ctx->core, 0);
    struct blip_t* right = ctx->core->getAudioChannel(ctx->core, 1);
    if (!left || !right) {
        return;
    }

    int avail_l = blip_samples_avail(left);
    int avail_r = blip_samples_avail(right);
    int avail = avail_l < avail_r ? avail_l : avail_r;
    if (avail <= 0) {
        return;
    }

    int16_t tmp[2048 * 2];
    while (avail > 0) {
        int to_read = avail > 2048 ? 2048 : avail;
        blip_read_samples(left, tmp, to_read, 1);
        blip_read_samples(right, tmp + 1, to_read, 1);
        avail -= to_read;

        ma_uint32 rb_queued = ma_pcm_rb_available_read(&ctx->audio_rb);

        /* Subtle +/-0.3% Dynamic Rate Control at 1x (60Hz) keeps latency pinned at ~35ms
           indefinitely without buffer underruns or overflows. */
        if (batch_frames == 1) {
            int desired_drc = ctx->drc_state;
            if (rb_queued < 900) {
                desired_drc = 1;
            } else if (rb_queued > 2400) {
                desired_drc = -1;
            } else if (rb_queued >= 1200 && rb_queued <= 2000) {
                desired_drc = 0;
            }
            if (desired_drc != ctx->drc_state) {
                double mult = (desired_drc > 0) ? 1.003 : ((desired_drc < 0) ? 0.997 : 1.0);
                blip_set_rates(left, GBA_CLOCK_60HZ, (double)ctx->sample_rate * mult);
                blip_set_rates(right, GBA_CLOCK_60HZ, (double)ctx->sample_rate * mult);
                ctx->drc_state = desired_drc;
            }
        }

        /* Clean fast-forward / turbo decimation so ringbuffer never overflows */
        int stride = 1;
        if (batch_frames > 1) {
            stride = batch_frames > 16 ? 16 : batch_frames;
        } else if (rb_queued > 3600) {
            stride = 2;
        }

        int out_frames = to_read;
        if (stride > 1) {
            out_frames = to_read / stride;
            for (int k = 0; k < out_frames; ++k) {
                tmp[k * 2] = tmp[k * stride * 2];
                tmp[k * 2 + 1] = tmp[k * stride * 2 + 1];
            }
        }

        int pushed = 0;
        while (pushed < out_frames) {
            ma_uint32 wchunk = (ma_uint32)(out_frames - pushed);
            void* wptr = NULL;
            if (ma_pcm_rb_acquire_write(&ctx->audio_rb, &wchunk, &wptr) != MA_SUCCESS || wchunk == 0) {
                break;
            }
            memcpy(wptr, tmp + pushed * 2, (size_t)wchunk * 2 * sizeof(int16_t));
            ma_pcm_rb_commit_write(&ctx->audio_rb, wchunk);
            pushed += (int)wchunk;
        }
    }
}

static inline void copy_video_to_rgba(MgbaBridge* ctx) {
    /* Fast 64-bit (2 pixels/iter) copy enforcing opaque alpha (0xFF) for RGBA8888. */
    const uint64_t* src = (const uint64_t*)ctx->video_buf;
    uint64_t* dst = (uint64_t*)ctx->rgba_buf;
    const int pairs = (MGBA_BRIDGE_WIDTH * MGBA_BRIDGE_HEIGHT) / 2;
    for (int i = 0; i < pairs; ++i) {
        dst[i] = src[i] | 0xFF000000FF000000ULL;
    }
}

static void step_frames_locked(MgbaBridge* ctx, int count, int render_last) {
    if (!ctx->rom_loaded || count <= 0) {
        return;
    }
    struct GBA* gba = (struct GBA*)ctx->core->board;
    gba->video.frameskip = 0;
    for (int i = 0; i < count; ++i) {
        int want_render = (i == count - 1) && render_last;
        /* Skip expensive 160-scanline software PPU rendering on non-displayed frames */
        gba->video.frameskipCounter = want_render ? 0 : 1;
        ctx->core->runFrame(ctx->core);
        /* Latch dirty flag immediately on any SRAM/Flash/EEPROM write (~0.3 ns check) */
        if (gba->memory.savedata.dirty) {
            ctx->sram_hash_dirty = 1;
        }
        if (ctx->audio_dev_started) {
            pump_audio_to_ringbuffer_locked(ctx, count);
        } else {
            drain_unused_audio(ctx);
        }
    }
    gba->video.frameskipCounter = 0;
    if (render_last) {
        copy_video_to_rgba(ctx);
    }
}

void mgba_bridge_step_frames(MgbaBridge* ctx, int count, int render_last) {
    if (!ctx || !ctx->core || count <= 0) {
        return;
    }
    CORE_LOCK(ctx);
    step_frames_locked(ctx, count, render_last);
    CORE_UNLOCK(ctx);
}

void mgba_bridge_step_frame_fast(MgbaBridge* ctx) {
    mgba_bridge_step_frames(ctx, 1, 0);
}

void mgba_bridge_step_frame(MgbaBridge* ctx) {
    mgba_bridge_step_frames(ctx, 1, 1);
}

uint64_t mgba_bridge_sram_hash(MgbaBridge* ctx) {
    if (!ctx || !ctx->core) {
        return 0;
    }
    CORE_LOCK(ctx);
    if (!ctx->rom_loaded) {
        CORE_UNLOCK(ctx);
        return 0;
    }
    struct GBA* gba = (struct GBA*)ctx->core->board;
    /* Zero-cost fast path (<0.05 us): return cached hash if no save write occurred */
    if (!ctx->sram_hash_dirty && !gba->memory.savedata.dirty) {
        uint64_t cached = ctx->cached_sram_hash;
        CORE_UNLOCK(ctx);
        return cached;
    }

    const uint8_t* bytes = gba->memory.savedata.data;
    size_t sz = GBASavedataSize(&gba->memory.savedata);
    void* owned_clone = NULL;
    if (!bytes || sz == 0) {
        sz = ctx->core->savedataClone(ctx->core, &owned_clone);
        if (sz == 0 || !owned_clone) {
            ctx->cached_sram_hash = 0;
            if (!gba->memory.savedata.dirty) {
                ctx->sram_hash_dirty = 0;
            }
            CORE_UNLOCK(ctx);
            return 0;
        }
        bytes = (const uint8_t*)owned_clone;
    }
    int non_blank = 0;
    uint64_t hash = 14695981039346656037ULL;
    for (size_t i = 0; i < sz; ++i) {
        uint8_t b = bytes[i];
        if (b != 0x00 && b != 0xFF) {
            non_blank = 1;
        }
        hash ^= (uint64_t)b;
        hash *= 1099511628211ULL;
    }
    if (owned_clone) {
        free(owned_clone);
    }
    uint64_t result = non_blank ? (hash == 0 ? 1 : hash) : 0;
    ctx->cached_sram_hash = result;
    /* Clear dirty flag for in-memory saves (no backing disk VFile) so idle polls hit cache;
       any subsequent game write immediately sets savedata.dirty |= mSAVEDATA_DIRT_NEW. */
    if (!gba->memory.savedata.vf) {
        gba->memory.savedata.dirty = 0;
    }
    ctx->sram_hash_dirty = gba->memory.savedata.dirty ? 1 : 0;
    CORE_UNLOCK(ctx);
    return result;
}

const uint8_t* mgba_bridge_video_buffer(const MgbaBridge* ctx) {
    if (!ctx) {
        return NULL;
    }
    return ctx->rgba_buf;
}

void mgba_bridge_copy_rgba(MgbaBridge* ctx, uint8_t* out_rgba) {
    if (!ctx || !out_rgba) {
        return;
    }
    CORE_LOCK(ctx);
    memcpy(out_rgba, ctx->rgba_buf, MGBA_BRIDGE_RGBA_SIZE);
    CORE_UNLOCK(ctx);
}

int mgba_bridge_read_audio(MgbaBridge* ctx, int16_t* out_stereo_pcm, int max_frames) {
    if (!ctx || !ctx->core || !out_stereo_pcm || max_frames <= 0) {
        return 0;
    }
    CORE_LOCK(ctx);
    struct blip_t* left = ctx->core->getAudioChannel(ctx->core, 0);
    struct blip_t* right = ctx->core->getAudioChannel(ctx->core, 1);
    if (!left || !right) {
        CORE_UNLOCK(ctx);
        return 0;
    }
    int avail_l = blip_samples_avail(left);
    int avail_r = blip_samples_avail(right);
    int avail = avail_l < avail_r ? avail_l : avail_r;
    if (avail <= 0) {
        CORE_UNLOCK(ctx);
        return 0;
    }
    if (avail > max_frames) {
        avail = max_frames;
    }
    blip_read_samples(left, out_stereo_pcm, avail, 1);
    blip_read_samples(right, out_stereo_pcm + 1, avail, 1);
    CORE_UNLOCK(ctx);
    return avail;
}

size_t mgba_bridge_clone_sram(MgbaBridge* ctx, uint8_t** out_buf) {
    if (!ctx || !ctx->core || !out_buf) {
        return 0;
    }
    CORE_LOCK(ctx);
    if (!ctx->rom_loaded) {
        CORE_UNLOCK(ctx);
        return 0;
    }
    void* raw = NULL;
    size_t sz = ctx->core->savedataClone(ctx->core, &raw);
    CORE_UNLOCK(ctx);
    *out_buf = (uint8_t*)raw;
    return sz;
}

int mgba_bridge_restore_sram(MgbaBridge* ctx, const uint8_t* data, size_t size) {
    if (!ctx || !ctx->core || !data || size == 0) {
        return 0;
    }
    CORE_LOCK(ctx);
    if (!ctx->rom_loaded) {
        CORE_UNLOCK(ctx);
        return 0;
    }
    struct VFile* vf = VFileMemChunk(data, size);
    if (!vf) {
        CORE_UNLOCK(ctx);
        return 0;
    }
    if (!ctx->core->loadSave(ctx->core, vf)) {
        vf->close(vf);
        CORE_UNLOCK(ctx);
        return 0;
    }
    ctx->sram_hash_dirty = 1;
    CORE_UNLOCK(ctx);
    return 1;
}

void mgba_bridge_free(void* ptr) {
    free(ptr);
}

void mgba_bridge_get_game_info(const MgbaBridge* ctx, char* title_out16, char* code_out16) {
    if (title_out16) {
        title_out16[0] = '\0';
    }
    if (code_out16) {
        code_out16[0] = '\0';
    }
    if (!ctx || !ctx->core) {
        return;
    }
    CORE_LOCK((MgbaBridge*)ctx);
    if (!ctx->rom_loaded) {
        CORE_UNLOCK((MgbaBridge*)ctx);
        return;
    }
    if (title_out16) {
        char buf[16];
        memset(buf, 0, sizeof(buf));
        ctx->core->getGameTitle(ctx->core, buf);
        memcpy(title_out16, buf, 16);
        title_out16[15] = '\0';
    }
    if (code_out16) {
        char buf[16];
        memset(buf, 0, sizeof(buf));
        ctx->core->getGameCode(ctx->core, buf);
        memcpy(code_out16, buf, 16);
        code_out16[15] = '\0';
    }
    CORE_UNLOCK((MgbaBridge*)ctx);
}

/* --- Zero-Copy Android SurfaceTexture ANativeWindow Presentation --- */
#if defined(__ANDROID__)
static pthread_mutex_t g_android_win_mutex = PTHREAD_MUTEX_INITIALIZER;
static ANativeWindow* g_android_window = NULL;

JNIEXPORT void JNICALL
Java_com_gbalinksync_gba_1linksync_MainActivity_nativeSetVideoSurface(
    JNIEnv* env, jobject thiz, jobject surface) {
    (void)thiz;
    ANativeWindow* next = surface ? ANativeWindow_fromSurface(env, surface) : NULL;
    if (next) {
        ANativeWindow_setBuffersGeometry(
            next, MGBA_BRIDGE_WIDTH, MGBA_BRIDGE_HEIGHT, WINDOW_FORMAT_RGBA_8888);
    }
    pthread_mutex_lock(&g_android_win_mutex);
    if (g_android_window) {
        ANativeWindow_release(g_android_window);
    }
    g_android_window = next;
    pthread_mutex_unlock(&g_android_win_mutex);
}

JNIEXPORT void JNICALL
Java_com_gbalinksync_gba_1linksync_MainActivity_nativeClearVideoSurface(
    JNIEnv* env, jobject thiz) {
    (void)env;
    (void)thiz;
    pthread_mutex_lock(&g_android_win_mutex);
    if (g_android_window) {
        ANativeWindow_release(g_android_window);
        g_android_window = NULL;
    }
    pthread_mutex_unlock(&g_android_win_mutex);
}

int mgba_bridge_present_android_surface(MgbaBridge* ctx) {
    if (!ctx) {
        return 0;
    }
    pthread_mutex_lock(&g_android_win_mutex);
    ANativeWindow* win = g_android_window;
    if (!win) {
        pthread_mutex_unlock(&g_android_win_mutex);
        return 0;
    }
    ANativeWindow_Buffer buf;
    if (ANativeWindow_lock(win, &buf, NULL) != 0) {
        pthread_mutex_unlock(&g_android_win_mutex);
        return 0;
    }
    const uint8_t* src = ctx->rgba_buf;
    uint8_t* dst = (uint8_t*)buf.bits;
    const int row_bytes = MGBA_BRIDGE_WIDTH * 4;
    if (buf.stride == MGBA_BRIDGE_WIDTH) {
        memcpy(dst, src, MGBA_BRIDGE_RGBA_SIZE);
    } else {
        const int dst_stride = buf.stride * 4;
        for (int y = 0; y < MGBA_BRIDGE_HEIGHT; ++y) {
            memcpy(dst + y * dst_stride, src + y * row_bytes, (size_t)row_bytes);
        }
    }
    ANativeWindow_unlockAndPost(win);
    pthread_mutex_unlock(&g_android_win_mutex);
    return 1;
}
#else
int mgba_bridge_present_android_surface(MgbaBridge* ctx) {
    (void)ctx;
    return 0;
}
#endif

/* --- Native Cross-Platform Low-Latency Stereo Audio (miniaudio) --- */
int mgba_bridge_set_audio_enabled(MgbaBridge* ctx, int enabled) {
    if (!ctx || !ctx->core) {
        return 0;
    }
    if (!enabled) {
        if (ctx->audio_dev_inited && ctx->audio_dev_started) {
            CORE_LOCK(ctx);
            ctx->audio_dev_started = 0;
            CORE_UNLOCK(ctx);
            ma_device_stop(&ctx->audio_dev);
            if (ctx->audio_rb_inited) {
                ma_pcm_rb_reset(&ctx->audio_rb);
            }
        }
        return 0;
    }

    if (ctx->audio_dev_inited && ctx->audio_dev_started) {
        return 1;
    }

    CORE_LOCK(ctx);
    if (!ctx->audio_rb_inited) {
        if (ma_pcm_rb_init(ma_format_s16, 2, MGBA_AUDIO_RB_FRAMES, NULL, NULL, &ctx->audio_rb) == MA_SUCCESS) {
            ctx->audio_rb_inited = 1;
        }
    }
    if (ctx->audio_rb_inited) {
        ma_pcm_rb_reset(&ctx->audio_rb);
    }
    struct blip_t* left = ctx->core->getAudioChannel(ctx->core, 0);
    struct blip_t* right = ctx->core->getAudioChannel(ctx->core, 1);
    if (left) {
        blip_clear(left);
        blip_set_rates(left, GBA_CLOCK_60HZ, (double)ctx->sample_rate);
    }
    if (right) {
        blip_clear(right);
        blip_set_rates(right, GBA_CLOCK_60HZ, (double)ctx->sample_rate);
    }
    ctx->drc_state = 0;
    CORE_UNLOCK(ctx);

    if (!ctx->audio_rb_inited) {
        return 0;
    }

    if (!ctx->audio_dev_inited) {
        ma_device_config cfg = ma_device_config_init(ma_device_type_playback);
        cfg.playback.format = ma_format_s16;
        cfg.playback.channels = 2;
        cfg.sampleRate = ctx->sample_rate;
        cfg.periodSizeInFrames = 512;
        cfg.periods = 3;
        cfg.performanceProfile = ma_performance_profile_low_latency;
        cfg.dataCallback = mgba_audio_data_callback;
        cfg.pUserData = ctx;

        if (ma_device_init(NULL, &cfg, &ctx->audio_dev) != MA_SUCCESS) {
            return 0;
        }
        ctx->audio_dev_inited = 1;
    }

    if (ma_device_start(&ctx->audio_dev) != MA_SUCCESS) {
        return 0;
    }

    CORE_LOCK(ctx);
    ctx->audio_dev_started = 1;
    CORE_UNLOCK(ctx);
    return 1;
}

void mgba_bridge_set_audio_volume(MgbaBridge* ctx, float volume) {
    if (!ctx) {
        return;
    }
    if (volume <= 0.0f) {
        ctx->audio_volume_q8 = 0;
    } else if (volume >= 1.0f) {
        ctx->audio_volume_q8 = 256;
    } else {
        ctx->audio_volume_q8 = (int)(volume * 256.0f + 0.5f);
    }
}

int mgba_bridge_is_audio_active(const MgbaBridge* ctx) {
    if (!ctx) {
        return 0;
    }
    return ctx->audio_dev_started ? 1 : 0;
}

/* --- Dedicated Native Desktop Emulation Thread (Linux pthread & Windows Win32) --- */
#if MGBA_BRIDGE_HAS_PTHREAD || MGBA_BRIDGE_HAS_WINTHREAD

static inline int loop_is_active(const MgbaBridge* ctx) {
#if MGBA_BRIDGE_HAS_PTHREAD
    return atomic_load_explicit(&ctx->loop_active, memory_order_acquire);
#else
    return InterlockedCompareExchange((volatile LONG*)&ctx->loop_active, 0, 0) != 0;
#endif
}

static inline int loop_is_paused(const MgbaBridge* ctx) {
#if MGBA_BRIDGE_HAS_PTHREAD
    return atomic_load_explicit(&ctx->loop_paused, memory_order_relaxed);
#else
    return InterlockedCompareExchange((volatile LONG*)&ctx->loop_paused, 0, 0) != 0;
#endif
}

static inline int loop_get_target_fps(const MgbaBridge* ctx) {
#if MGBA_BRIDGE_HAS_PTHREAD
    return atomic_load_explicit(&ctx->target_fps, memory_order_relaxed);
#else
    return (int)InterlockedCompareExchange((volatile LONG*)&ctx->target_fps, 0, 0);
#endif
}

static inline uint16_t loop_get_keys(const MgbaBridge* ctx) {
#if MGBA_BRIDGE_HAS_PTHREAD
    return (uint16_t)atomic_load_explicit(&ctx->atomic_keys, memory_order_relaxed);
#else
    return (uint16_t)InterlockedCompareExchange((volatile LONG*)&ctx->atomic_keys, 0, 0);
#endif
}

static inline void loop_set_measured_fps_x10(MgbaBridge* ctx, uint32_t v) {
#if MGBA_BRIDGE_HAS_PTHREAD
    atomic_store_explicit(&ctx->measured_fps_x10, v, memory_order_relaxed);
#else
    InterlockedExchange(&ctx->measured_fps_x10, (LONG)v);
#endif
}

static void run_emulation_loop_body(MgbaBridge* ctx) {
#if MGBA_BRIDGE_HAS_PTHREAD
    /* Reduce Linux kernel timer slack from default 50us+ to 1ns for rock-solid pacing */
    prctl(PR_SET_TIMERSLACK, 1, 0, 0, 0);
#elif MGBA_BRIDGE_HAS_WINTHREAD
    timeBeginPeriod(1);
#endif

    const int64_t kDisplaySliceNs = 16666667LL; /* Exact 60.0 Hz presentation cadence */
    const int64_t kTurboBudgetNs = 12000000LL;  /* 12ms compute / 4.67ms headroom for GPU/UI */
    const int64_t kMaxCatchupDtNs = 66666668LL; /* Cap wall-clock catch-up at 4 slices (~66.7ms) */

    int64_t start_ns = monotonic_now_ns();
    int64_t last_step_ns = start_ns - kDisplaySliceNs;
    int64_t next_wakeup_ns = start_ns + kDisplaySliceNs;
    int64_t fps_window_start_ns = start_ns;
    uint64_t fps_frames = 0;
    double frame_debt = 0.0;

    while (loop_is_active(ctx)) {
        if (loop_is_paused(ctx)) {
            loop_set_measured_fps_x10(ctx, 0);
            fps_frames = 0;
            frame_debt = 0.0;
            sleep_until_monotonic_ns(monotonic_now_ns() + kDisplaySliceNs);
            int64_t resume_ns = monotonic_now_ns();
            last_step_ns = resume_ns - kDisplaySliceNs;
            next_wakeup_ns = resume_ns + kDisplaySliceNs;
            fps_window_start_ns = resume_ns;
            continue;
        }

        const int target = loop_get_target_fps(ctx);
        const int64_t slice_start_ns = monotonic_now_ns();
        int64_t dt_ns = slice_start_ns - last_step_ns;
        last_step_ns = slice_start_ns;
        if (dt_ns < 0) dt_ns = 0;
        if (dt_ns > kMaxCatchupDtNs) dt_ns = kMaxCatchupDtNs;

        int frames_run = 0;

        CORE_LOCK(ctx);
        if (ctx->rom_loaded) {
            uint16_t keys = loop_get_keys(ctx);
            ctx->core->setKeys(ctx->core, (uint32_t)keys);

            if (target <= 0) {
                while (frames_run < 40 && (monotonic_now_ns() - slice_start_ns) < kTurboBudgetNs) {
                    step_frames_locked(ctx, 2, 0);
                    frames_run += 2;
                }
                step_frames_locked(ctx, 1, 1);
                frames_run += 1;
                frame_debt = 0.0;
            } else {
                /* Wall-clock debt accumulator guarantees exact target FPS (60.0 / 120.0 / 240.0)
                   and glitch-free audio even when power-saving CPUs wake up a few ms late! */
                frame_debt += ((double)dt_ns / 1000000000.0) * (double)target;
                int n = (int)frame_debt;
                if (n > 0) {
                    if (n > 24) n = 24;
                    frame_debt -= (double)n;
                    if (frame_debt < 0.0) frame_debt = 0.0;
                    step_frames_locked(ctx, n, 1);
                    frames_run = n;
                }
            }

            if (frames_run > 0 && ctx->present_cb) {
                ctx->present_cb(ctx->rgba_buf);
            }
        }
        CORE_UNLOCK(ctx);

        fps_frames += (uint64_t)frames_run;
        int64_t now_ns = monotonic_now_ns();
        int64_t elapsed_ns = now_ns - fps_window_start_ns;
        if (elapsed_ns >= 400000000LL) {
            uint32_t fps_x10 = (uint32_t)(
                (fps_frames * 10000000000ULL + (uint64_t)(elapsed_ns / 2)) / (uint64_t)elapsed_ns);
            loop_set_measured_fps_x10(ctx, fps_x10);
            fps_frames = 0;
            fps_window_start_ns = now_ns;
        }

        if (now_ns > next_wakeup_ns + kMaxCatchupDtNs) {
            next_wakeup_ns = now_ns + kDisplaySliceNs;
        } else {
            if (now_ns < next_wakeup_ns) {
                sleep_until_monotonic_ns(next_wakeup_ns);
            }
            next_wakeup_ns += kDisplaySliceNs;
        }
    }

    loop_set_measured_fps_x10(ctx, 0);
#if MGBA_BRIDGE_HAS_WINTHREAD
    timeEndPeriod(1);
#endif
}

#if MGBA_BRIDGE_HAS_PTHREAD
static void* emulation_thread_main(void* arg) {
    run_emulation_loop_body((MgbaBridge*)arg);
    return NULL;
}
#elif MGBA_BRIDGE_HAS_WINTHREAD
static DWORD WINAPI emulation_thread_main(LPVOID arg) {
    run_emulation_loop_body((MgbaBridge*)arg);
    return 0;
}
#endif

int mgba_bridge_start_loop(MgbaBridge* ctx, int target_fps, MgbaPresentCallback present_cb) {
    if (!ctx || !ctx->core || !ctx->rom_loaded || !present_cb) {
        return 0;
    }
    if (ctx->thread_created) {
        mgba_bridge_set_target_fps(ctx, target_fps);
        mgba_bridge_set_paused(ctx, 0);
        return 1;
    }
    ctx->present_cb = present_cb;
    mgba_bridge_set_target_fps(ctx, target_fps);
    mgba_bridge_set_paused(ctx, 0);
    loop_set_measured_fps_x10(ctx, 0);
#if MGBA_BRIDGE_HAS_PTHREAD
    atomic_store_explicit(&ctx->loop_active, 1, memory_order_release);
    if (pthread_create(&ctx->worker_thread, NULL, emulation_thread_main, ctx) != 0) {
        atomic_store_explicit(&ctx->loop_active, 0, memory_order_release);
        ctx->present_cb = NULL;
        return 0;
    }
#elif MGBA_BRIDGE_HAS_WINTHREAD
    InterlockedExchange(&ctx->loop_active, 1);
    ctx->worker_thread = CreateThread(NULL, 0, emulation_thread_main, ctx, 0, NULL);
    if (!ctx->worker_thread) {
        InterlockedExchange(&ctx->loop_active, 0);
        ctx->present_cb = NULL;
        return 0;
    }
#endif
    ctx->thread_created = 1;
    return 1;
}

void mgba_bridge_stop_loop(MgbaBridge* ctx) {
    if (!ctx || !ctx->thread_created) {
        return;
    }
#if MGBA_BRIDGE_HAS_PTHREAD
    atomic_store_explicit(&ctx->loop_active, 0, memory_order_release);
    pthread_join(ctx->worker_thread, NULL);
#elif MGBA_BRIDGE_HAS_WINTHREAD
    InterlockedExchange(&ctx->loop_active, 0);
    WaitForSingleObject(ctx->worker_thread, INFINITE);
    CloseHandle(ctx->worker_thread);
    ctx->worker_thread = NULL;
#endif
    ctx->thread_created = 0;
    ctx->present_cb = NULL;
}

void mgba_bridge_set_target_fps(MgbaBridge* ctx, int target_fps) {
    if (!ctx) {
        return;
    }
#if MGBA_BRIDGE_HAS_PTHREAD
    atomic_store_explicit(&ctx->target_fps, target_fps, memory_order_relaxed);
#elif MGBA_BRIDGE_HAS_WINTHREAD
    InterlockedExchange(&ctx->target_fps, (LONG)target_fps);
#endif
}

void mgba_bridge_set_paused(MgbaBridge* ctx, int paused) {
    if (!ctx) {
        return;
    }
#if MGBA_BRIDGE_HAS_PTHREAD
    atomic_store_explicit(&ctx->loop_paused, paused ? 1 : 0, memory_order_relaxed);
#elif MGBA_BRIDGE_HAS_WINTHREAD
    InterlockedExchange(&ctx->loop_paused, paused ? 1 : 0);
#endif
}

uint32_t mgba_bridge_get_measured_fps_x10(const MgbaBridge* ctx) {
    if (!ctx) {
        return 0;
    }
#if MGBA_BRIDGE_HAS_PTHREAD
    return (uint32_t)atomic_load_explicit(&ctx->measured_fps_x10, memory_order_relaxed);
#elif MGBA_BRIDGE_HAS_WINTHREAD
    return (uint32_t)InterlockedCompareExchange((volatile LONG*)&ctx->measured_fps_x10, 0, 0);
#endif
}
#else
int mgba_bridge_start_loop(MgbaBridge* ctx, int target_fps, MgbaPresentCallback present_cb) {
    (void)ctx;
    (void)target_fps;
    (void)present_cb;
    return 0;
}

void mgba_bridge_stop_loop(MgbaBridge* ctx) {
    (void)ctx;
}

void mgba_bridge_set_target_fps(MgbaBridge* ctx, int target_fps) {
    (void)ctx;
    (void)target_fps;
}

void mgba_bridge_set_paused(MgbaBridge* ctx, int paused) {
    (void)ctx;
    (void)paused;
}

uint32_t mgba_bridge_get_measured_fps_x10(const MgbaBridge* ctx) {
    (void)ctx;
    return 0;
}
#endif
