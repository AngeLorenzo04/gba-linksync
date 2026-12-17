#ifndef MGBA_MINIAUDIO_CONFIG_H
#define MGBA_MINIAUDIO_CONFIG_H

/* Strip unused high-level engine, codecs, and generators for fast builds & minimal binary size (~120 KB). */
#define MA_NO_DECODING
#define MA_NO_ENCODING
#define MA_NO_WAV
#define MA_NO_FLAC
#define MA_NO_MP3
#define MA_NO_RESOURCE_MANAGER
#define MA_NO_NODE_GRAPH
#define MA_NO_ENGINE
#define MA_NO_GENERATION

#include "miniaudio.h"

#endif /* MGBA_MINIAUDIO_CONFIG_H */
