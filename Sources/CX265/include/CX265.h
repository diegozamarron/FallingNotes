// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Diego Zamarron
// A small C wrapper around libx265 (GPL-2.0-or-later), so Swift can use it without the version-mangled macros.
#ifndef CX265_H
#define CX265_H
#include <stdint.h>

typedef struct cx265_encoder cx265_encoder;

/// Opens an 8-bit 4:2:0 HEVC (Main profile) encoder fed with NV12 frames. Output is length-prefixed (MP4/hvcC
/// style), with the parameter sets kept out of the stream (get them from cx265_headers). `threads` of 0 lets x265
/// use every core. `crf` > 0 selects constant-quality rate control instead of the average bitrate. Returns NULL on failure.
/// `extra` is an optional "name=value,name=value" list of further x265 parameters (may be NULL).
cx265_encoder *cx265_open(int width, int height, int fps, int bitrate_kbps, float crf, int keyint, int threads, const char *preset,
                          const char *extra);

/// The raw VPS, SPS and PPS (no start code or length); the pointers stay valid until cx265_close.
int cx265_headers(cx265_encoder *e, const uint8_t **vps, int *vps_len, const uint8_t **sps, int *sps_len,
                  const uint8_t **pps, int *pps_len);

/// Encodes one NV12 frame (or flushes a delayed frame when `y` is NULL). Returns 1 and fills `out`/`out_len`
/// (valid until the next call) when a compressed frame is ready, 0 when the encoder is still buffering, -1 on error.
int cx265_encode(cx265_encoder *e, const uint8_t *y, int y_stride, const uint8_t *uv, int uv_stride, int64_t pts,
                 const uint8_t **out, int *out_len, int *is_key, int64_t *out_pts);

/// Number of frames still buffered inside the encoder.
int cx265_delayed(cx265_encoder *e);

void cx265_close(cx265_encoder *e);

#endif
