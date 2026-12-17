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
};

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

    ctx->sample_rate = sample_rate > 0 ? sample_rate : 44100;
    ctx->core = GBACoreCreate();
    if (!ctx->core) {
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
    if (ctx->core) {
        if (ctx->rom_loaded) {
            ctx->core->unloadROM(ctx->core);
        }
        mCoreConfigDeinit(&ctx->core->config);
        ctx->core->deinit(ctx->core);
    }
    free(ctx);
}

int mgba_bridge_load_rom_bytes(MgbaBridge* ctx, const uint8_t* data, size_t size) {
    if (!ctx || !ctx->core || !data || size == 0) {
        return 0;
    }
    if (ctx->rom_loaded) {
        ctx->core->unloadROM(ctx->core);
        ctx->rom_loaded = 0;
    }

    struct VFile* vf = VFileMemChunk(data, size);
    if (!vf) {
        return 0;
    }
    if (!ctx->core->loadROM(ctx->core, vf)) {
        vf->close(vf);
        return 0;
    }
    ctx->core->reset(ctx->core);
    ctx->rom_loaded = 1;
    return 1;
}

void mgba_bridge_reset(MgbaBridge* ctx) {
    if (!ctx || !ctx->core || !ctx->rom_loaded) {
        return;
    }
    ctx->core->reset(ctx->core);
}

void mgba_bridge_set_keys(MgbaBridge* ctx, uint16_t keys_mask) {
    if (!ctx || !ctx->core) {
        return;
    }
    ctx->core->setKeys(ctx->core, (uint32_t)(keys_mask & 0x03FFu));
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

void mgba_bridge_step_frames(MgbaBridge* ctx, int count, int render_last) {
    if (!ctx || !ctx->core || !ctx->rom_loaded || count <= 0) {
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

void mgba_bridge_step_frame_fast(MgbaBridge* ctx) {
    mgba_bridge_step_frames(ctx, 1, 0);
}

void mgba_bridge_step_frame(MgbaBridge* ctx) {
    mgba_bridge_step_frames(ctx, 1, 1);
}

uint64_t mgba_bridge_sram_hash(MgbaBridge* ctx) {
    if (!ctx || !ctx->core || !ctx->rom_loaded) {
        return 0;
    }
    struct GBA* gba = (struct GBA*)ctx->core->board;
    const uint8_t* bytes = gba->memory.savedata.data;
    size_t sz = GBASavedataSize(&gba->memory.savedata);
    void* owned_clone = NULL;
    if (!bytes || sz == 0) {
        sz = ctx->core->savedataClone(ctx->core, &owned_clone);
        if (sz == 0 || !owned_clone) {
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
    return non_blank ? (hash == 0 ? 1 : hash) : 0;
}

const uint8_t* mgba_bridge_video_buffer(const MgbaBridge* ctx) {
    if (!ctx) {
        return NULL;
    }
    return ctx->rgba_buf;
}

int mgba_bridge_read_audio(MgbaBridge* ctx, int16_t* out_stereo_pcm, int max_frames) {
    if (!ctx || !ctx->core || !out_stereo_pcm || max_frames <= 0) {
        return 0;
    }
    struct blip_t* left = ctx->core->getAudioChannel(ctx->core, 0);
    struct blip_t* right = ctx->core->getAudioChannel(ctx->core, 1);
    if (!left || !right) {
        return 0;
    }
    int avail_l = blip_samples_avail(left);
    int avail_r = blip_samples_avail(right);
    int avail = avail_l < avail_r ? avail_l : avail_r;
    if (avail <= 0) {
        return 0;
    }
    if (avail > max_frames) {
        avail = max_frames;
    }
    blip_read_samples(left, out_stereo_pcm, avail, 1);
    blip_read_samples(right, out_stereo_pcm + 1, avail, 1);
    return avail;
}

size_t mgba_bridge_clone_sram(MgbaBridge* ctx, uint8_t** out_buf) {
    if (!ctx || !ctx->core || !ctx->rom_loaded || !out_buf) {
        return 0;
    }
    void* raw = NULL;
    size_t sz = ctx->core->savedataClone(ctx->core, &raw);
    *out_buf = (uint8_t*)raw;
    return sz;
}

int mgba_bridge_restore_sram(MgbaBridge* ctx, const uint8_t* data, size_t size) {
    if (!ctx || !ctx->core || !ctx->rom_loaded || !data || size == 0) {
        return 0;
    }
    /* Use loadSave with a writable in-memory VFile so saves work even before the
       cartridge save type (SRAM / Flash 512K / Flash 1M / EEPROM) is first accessed. */
    struct VFile* vf = VFileMemChunk(data, size);
    if (!vf) {
        return 0;
    }
    if (!ctx->core->loadSave(ctx->core, vf)) {
        vf->close(vf);
        return 0;
    }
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
    if (!ctx || !ctx->core || !ctx->rom_loaded) {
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
}
