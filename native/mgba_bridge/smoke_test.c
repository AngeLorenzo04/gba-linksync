#include "mgba_bridge.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/*
 * Builds a tiny public-domain synthetic GBA test ROM in memory:
 *  - Valid GBA entry branch + Nintendo logo checksum-free minimal header (HLE BIOS skips logo check)
 *  - Title: "LINKSYNCTST", GameCode: "HMBW", Header complement checksum at 0xBD
 *  - ARM code at 0x080000C0: sets Mode 3 (240x160 16-bit bitmap), fills VRAM with teal,
 *    writes marker bytes to SRAM (0x0E000000), and loops forever.
 */
static size_t build_synthetic_gba_rom(uint8_t* rom, size_t cap) {
    if (cap < 1024) return 0;
    memset(rom, 0, 1024);

    /* 0x00: ARM branch to 0xC0 -> offset = (0xC0 - 0x08)/4 = 0x2E -> 0xEA00002E */
    uint32_t entry_branch = 0xEA00002Eu;
    memcpy(rom + 0x00, &entry_branch, 4);

    /* 0xA0..0xAB: Title (12 bytes) */
    memcpy(rom + 0xA0, "LINKSYNCTST", 11);
    /* 0xAC..0xAF: Game Code (4 bytes) */
    memcpy(rom + 0xAC, "HMBW", 4);
    /* 0xB0..0xB1: Maker Code */
    memcpy(rom + 0xB0, "00", 2);
    /* 0xB2: Fixed value 0x96 */
    rom[0xB2] = 0x96;

    /* 0xBD: Header complement checksum over bytes 0xA0..0xBC */
    uint8_t chk = 0;
    for (int i = 0xA0; i <= 0xBC; ++i) {
        chk = (uint8_t)(chk - rom[i]);
    }
    rom[0xBD] = (uint8_t)(chk - 0x19);

    /* Include "SRAM_V110" tag so mGBA auto-detects 32KB SRAM save type */
    memcpy(rom + 0x180, "SRAM_V110", 9);

    /* ARM instructions starting at 0xC0:
     *   mov r0, #0x04000000         (REG_DISPCNT)
     *   mov r1, #0x0400             (BG2 enable)
     *   orr r1, r1, #0x03           (Mode 3)
     *   strh r1, [r0]
     *   mov r2, #0x06000000         (VRAM)
     *   mov r3, #0x03E0             (green pixel 0x03E0)
     *   strh r3, [r2]               (pixel (0,0) = green)
     *   mov r4, #0x0E000000         (SRAM base)
     *   mov r5, #0x42
     *   strb r5, [r4]               (write 0x42 to SRAM[0])
     * loop:
     *   b loop
     */
    const uint32_t code[] = {
        0xE3A00301u, /* mov r0, #0x04000000 */
        0xE3A01B01u, /* mov r1, #0x0400 */
        0xE3811003u, /* orr r1, r1, #0x03 */
        0xE1C010B0u, /* strh r1, [r0] */
        0xE3A02406u, /* mov r2, #0x06000000 */
        0xE3A03E3Eu, /* mov r3, #0x03E0 */
        0xE1C230B0u, /* strh r3, [r2] */
        0xE3A0440Eu, /* mov r4, #0x0E000000 */
        0xE3A05042u, /* mov r5, #0x42 */
        0xE5C45000u, /* strb r5, [r4] */
        0xEAFFFFFEu, /* b . (infinite loop) */
    };
    memcpy(rom + 0xC0, code, sizeof(code));
    return 1024;
}

int main(void) {
    printf("mGBA bridge core version: %s\n", mgba_bridge_core_version());

    MgbaBridge* emu = mgba_bridge_create(44100);
    if (!emu) {
        fprintf(stderr, "FAIL: mgba_bridge_create returned NULL\n");
        return 1;
    }

    uint8_t rom[1024];
    size_t rom_sz = build_synthetic_gba_rom(rom, sizeof(rom));
    if (!mgba_bridge_load_rom_bytes(emu, rom, rom_sz)) {
        fprintf(stderr, "FAIL: mgba_bridge_load_rom_bytes failed\n");
        mgba_bridge_destroy(emu);
        return 1;
    }

    char title[16], code[16];
    mgba_bridge_get_game_info(emu, title, code);
    printf("Loaded synthetic ROM: title='%s' code='%s'\n", title, code);
    if (strcmp(title, "LINKSYNCTST") != 0 || strcmp(code, "AGB-HMBW") != 0) {
        fprintf(stderr, "FAIL: unexpected header info\n");
        mgba_bridge_destroy(emu);
        return 1;
    }

    mgba_bridge_set_keys(emu, 0x0001); /* Press A */
    for (int f = 0; f < 10; ++f) {
        mgba_bridge_step_frame(emu);
    }

    const uint8_t* rgba = mgba_bridge_video_buffer(emu);
    printf("Pixel(0,0) RGBA = (%u, %u, %u, %u)\n", rgba[0], rgba[1], rgba[2], rgba[3]);
    if (rgba[1] < 200 || rgba[3] != 255) {
        fprintf(stderr, "FAIL: expected green pixel at (0,0) in Mode 3\n");
        mgba_bridge_destroy(emu);
        return 1;
    }

    uint8_t* sram = NULL;
    size_t sram_sz = mgba_bridge_clone_sram(emu, &sram);
    printf("Cloned SRAM size = %zu bytes, SRAM[0] = 0x%02X\n", sram_sz, sram_sz > 0 ? sram[0] : 0);
    if (sram_sz == 0 || !sram || sram[0] != 0x42) {
        fprintf(stderr, "FAIL: expected SRAM[0] == 0x42\n");
        mgba_bridge_free(sram);
        mgba_bridge_destroy(emu);
        return 1;
    }

    /* Modify SRAM byte and verify restore */
    sram[1] = 0x99;
    if (!mgba_bridge_restore_sram(emu, sram, sram_sz)) {
        fprintf(stderr, "FAIL: mgba_bridge_restore_sram failed\n");
        mgba_bridge_free(sram);
        mgba_bridge_destroy(emu);
        return 1;
    }
    mgba_bridge_free(sram);

    uint8_t* sram2 = NULL;
    size_t sram2_sz = mgba_bridge_clone_sram(emu, &sram2);
    if (sram2_sz == 0 || !sram2 || sram2[1] != 0x99) {
        fprintf(stderr, "FAIL: restored SRAM[1] mismatch\n");
        mgba_bridge_free(sram2);
        mgba_bridge_destroy(emu);
        return 1;
    }
    mgba_bridge_free(sram2);

    int16_t pcm[4096];
    int frames = mgba_bridge_read_audio(emu, pcm, 2048);
    printf("Read %d stereo audio frames\n", frames);

    mgba_bridge_destroy(emu);
    printf("PASS: mGBA bridge smoke test succeeded!\n");
    return 0;
}
