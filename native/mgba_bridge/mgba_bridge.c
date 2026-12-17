#if defined(__linux__) && !defined(__ANDROID__)
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#define MGBA_BRIDGE_HAS_THREAD 1
#include <errno.h>
#include <pthread.h>
#include <stdatomic.h>
#include <time.h>
#else
#define MGBA_BRIDGE_HAS_THREAD 0
#endif

#include "mgba_bridge.h"

#include <stdlib.h>
#include <string.h>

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
#if MGBA_BRIDGE_HAS_THREAD
    pthread_mutex_t core_mutex;
    pthread_t worker_thread;
    int thread_created;
    atomic_int loop_active;
    atomic_int loop_paused;
    atomic_int target_fps;
    atomic_uint_fast16_t atomic_keys;
    atomic_uint_fast32_t measured_fps_x10;
    MgbaPresentCallback present_cb;
#endif
};

#if MGBA_BRIDGE_HAS_THREAD
#define CORE_LOCK(ctx) pthread_mutex_lock(&(ctx)->core_mutex)
#define CORE_UNLOCK(ctx) pthread_mutex_unlock(&(ctx)->core_mutex)

static inline int64_t monotonic_now_ns(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000000000LL + (int64_t)ts.tv_nsec;
}

static inline void sleep_until_monotonic_ns(int64_t target_ns) {
    struct timespec ts;
    ts.tv_sec = (time_t)(target_ns / 1000000000LL);
    ts.tv_nsec = (long)(target_ns % 1000000000LL);
    while (clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &ts, NULL) == EINTR) {
        /* Resume sleeping until target_ns if interrupted by a signal */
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

#if MGBA_BRIDGE_HAS_THREAD
    pthread_mutex_init(&ctx->core_mutex, NULL);
    atomic_init(&ctx->loop_active, 0);
    atomic_init(&ctx->loop_paused, 0);
    atomic_init(&ctx->target_fps, 60);
    atomic_init(&ctx->atomic_keys, 0);
    atomic_init(&ctx->measured_fps_x10, 0);
#endif

    ctx->sample_rate = sample_rate > 0 ? sample_rate : 44100;
    ctx->core = GBACoreCreate();
    if (!ctx->core) {
#if MGBA_BRIDGE_HAS_THREAD
        pthread_mutex_destroy(&ctx->core_mutex);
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
    opts.frameskip = 0;
    opts.videoSync = false;
    opts.audioSync = false;
    opts.rewindEnable = false;
    opts.interframeBlending = false;
    mCoreConfigLoadDefaults(&ctx->core->config, &opts);
    ctx->core->loadConfig(ctx->core, &ctx->core->config);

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
    if (ctx->core) {
        if (ctx->rom_loaded) {
            ctx->core->unloadROM(ctx->core);
        }
        mCoreConfigDeinit(&ctx->core->config);
        ctx->core->deinit(ctx->core);
    }
#if MGBA_BRIDGE_HAS_THREAD
    pthread_mutex_destroy(&ctx->core_mutex);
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
    }
    CORE_UNLOCK(ctx);
}

void mgba_bridge_set_keys(MgbaBridge* ctx, uint16_t keys_mask) {
    if (!ctx || !ctx->core) {
        return;
    }
    uint16_t masked = (uint16_t)(keys_mask & 0x03FFu);
#if MGBA_BRIDGE_HAS_THREAD
    atomic_store_explicit(&ctx->atomic_keys, masked, memory_order_relaxed);
    if (atomic_load_explicit(&ctx->loop_active, memory_order_acquire)) {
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
        drain_unused_audio(ctx);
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
    const uint8_t* bytes = gba->memory.savedata.data;
    size_t sz = GBASavedataSize(&gba->memory.savedata);
    void* owned_clone = NULL;
    if (!bytes || sz == 0) {
        sz = ctx->core->savedataClone(ctx->core, &owned_clone);
        if (sz == 0 || !owned_clone) {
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
    CORE_UNLOCK(ctx);
    return non_blank ? (hash == 0 ? 1 : hash) : 0;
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
    /* Use loadSave with a writable in-memory VFile so saves work even before the
       cartridge save type (SRAM / Flash 512K / Flash 1M / EEPROM) is first accessed. */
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

#if MGBA_BRIDGE_HAS_THREAD
static void* emulation_thread_main(void* arg) {
    MgbaBridge* ctx = (MgbaBridge*)arg;
    const int64_t kDisplaySliceNs = 16666667LL; /* Exact 60.0 Hz presentation cadence */
    const int64_t kTurboBudgetNs = 12000000LL;  /* 12ms compute / 4.67ms headroom for X11/GPU */

    int64_t next_wakeup_ns = monotonic_now_ns() + kDisplaySliceNs;
    int64_t fps_window_start_ns = monotonic_now_ns();
    uint64_t fps_frames = 0;
    double frac_accum = 0.0;

    while (atomic_load_explicit(&ctx->loop_active, memory_order_acquire)) {
        if (atomic_load_explicit(&ctx->loop_paused, memory_order_relaxed)) {
            atomic_store_explicit(&ctx->measured_fps_x10, 0, memory_order_relaxed);
            fps_frames = 0;
            frac_accum = 0.0;
            sleep_until_monotonic_ns(monotonic_now_ns() + kDisplaySliceNs);
            next_wakeup_ns = monotonic_now_ns() + kDisplaySliceNs;
            fps_window_start_ns = monotonic_now_ns();
            continue;
        }

        const int target = atomic_load_explicit(&ctx->target_fps, memory_order_relaxed);
        const int64_t slice_start_ns = monotonic_now_ns();
        int frames_run = 0;

        CORE_LOCK(ctx);
        if (ctx->rom_loaded) {
            uint16_t keys = (uint16_t)atomic_load_explicit(&ctx->atomic_keys, memory_order_relaxed);
            ctx->core->setKeys(ctx->core, (uint32_t)keys);

            if (target <= 0) {
                /* MAX Turbo: execute PPU-skipped frames within the 12ms slice budget, then render 1 frame */
                while (frames_run < 40 && (monotonic_now_ns() - slice_start_ns) < kTurboBudgetNs) {
                    step_frames_locked(ctx, 2, 0);
                    frames_run += 2;
                }
                step_frames_locked(ctx, 1, 1);
                frames_run += 1;
                frac_accum = 0.0;
            } else {
                double due = ((double)target / 60.0) + frac_accum;
                int n = (int)due;
                if (n < 1) n = 1;
                if (n > 24) n = 24;
                frac_accum = due - (double)n;
                if (frac_accum < 0.0) frac_accum = 0.0;
                step_frames_locked(ctx, n, 1);
                frames_run = n;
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
            uint32_t fps_x10 = (uint32_t)((fps_frames * 10000000000ULL) / (uint64_t)elapsed_ns);
            atomic_store_explicit(&ctx->measured_fps_x10, fps_x10, memory_order_relaxed);
            fps_frames = 0;
            fps_window_start_ns = now_ns;
        }

        if (now_ns > next_wakeup_ns + 100000000LL) {
            /* Resync after OS suspend or long pause without burst catch-up */
            next_wakeup_ns = now_ns + kDisplaySliceNs;
        } else {
            if (now_ns < next_wakeup_ns) {
                sleep_until_monotonic_ns(next_wakeup_ns);
            }
            next_wakeup_ns += kDisplaySliceNs;
        }
    }

    atomic_store_explicit(&ctx->measured_fps_x10, 0, memory_order_relaxed);
    return NULL;
}

int mgba_bridge_start_loop(MgbaBridge* ctx, int target_fps, MgbaPresentCallback present_cb) {
    if (!ctx || !ctx->core || !ctx->rom_loaded || !present_cb) {
        return 0;
    }
    if (ctx->thread_created) {
        atomic_store_explicit(&ctx->target_fps, target_fps, memory_order_relaxed);
        atomic_store_explicit(&ctx->loop_paused, 0, memory_order_relaxed);
        return 1;
    }
    ctx->present_cb = present_cb;
    atomic_store_explicit(&ctx->target_fps, target_fps, memory_order_relaxed);
    atomic_store_explicit(&ctx->loop_paused, 0, memory_order_relaxed);
    atomic_store_explicit(&ctx->measured_fps_x10, 0, memory_order_relaxed);
    atomic_store_explicit(&ctx->loop_active, 1, memory_order_release);

    if (pthread_create(&ctx->worker_thread, NULL, emulation_thread_main, ctx) != 0) {
        atomic_store_explicit(&ctx->loop_active, 0, memory_order_release);
        ctx->present_cb = NULL;
        return 0;
    }
    ctx->thread_created = 1;
    return 1;
}

void mgba_bridge_stop_loop(MgbaBridge* ctx) {
    if (!ctx || !ctx->thread_created) {
        return;
    }
    atomic_store_explicit(&ctx->loop_active, 0, memory_order_release);
    pthread_join(ctx->worker_thread, NULL);
    ctx->thread_created = 0;
    ctx->present_cb = NULL;
}

void mgba_bridge_set_target_fps(MgbaBridge* ctx, int target_fps) {
    if (!ctx) {
        return;
    }
    atomic_store_explicit(&ctx->target_fps, target_fps, memory_order_relaxed);
}

void mgba_bridge_set_paused(MgbaBridge* ctx, int paused) {
    if (!ctx) {
        return;
    }
    atomic_store_explicit(&ctx->loop_paused, paused ? 1 : 0, memory_order_relaxed);
}

uint32_t mgba_bridge_get_measured_fps_x10(const MgbaBridge* ctx) {
    if (!ctx) {
        return 0;
    }
    return (uint32_t)atomic_load_explicit(&ctx->measured_fps_x10, memory_order_relaxed);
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
