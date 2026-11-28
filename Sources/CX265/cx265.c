// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Diego Zamarron
// A small C wrapper around libx265 (GPL-2.0-or-later). See CX265.h.
#include "CX265.h"
#include "x265.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct cx265_encoder {
    x265_param *param;
    x265_encoder *h;
    x265_picture *pic_in, *pic_out;
    int width, height;
    uint8_t *planes;          // planar I420 copy of the input frame
    uint8_t *out; int out_cap;
    uint8_t *hdr[3]; int hdr_len[3];
    int64_t submitted, emitted;
};

static int start_code_len(const uint8_t *p, int n) {
    if (n >= 4 && p[0] == 0 && p[1] == 0 && p[2] == 0 && p[3] == 1) return 4;
    if (n >= 3 && p[0] == 0 && p[1] == 0 && p[2] == 1) return 3;
    return 0;
}

cx265_encoder *cx265_open(int width, int height, int fps, int bitrate_kbps, float crf, int keyint, int threads, const char *preset,
                          const char *extra) {
    cx265_encoder *e = calloc(1, sizeof *e);
    if (!e) return NULL;
    e->width = width; e->height = height;
    e->param = x265_param_alloc();
    if (!e->param || x265_param_default_preset(e->param, preset, NULL) < 0) { cx265_close(e); return NULL; }
    x265_param *p = e->param;
    p->sourceWidth = width;
    p->sourceHeight = height;
    p->fpsNum = fps;
    p->fpsDenom = 1;
    p->internalCsp = X265_CSP_I420;
    p->keyframeMax = keyint;
    p->keyframeMin = keyint;
    p->bOpenGOP = 0;                 // closed GOPs: every segment starts on a clean keyframe
    p->scenecutThreshold = 0;
    p->bframes = 0;                  // no B-frames: decode order equals display order, so segments join cleanly
    p->bRepeatHeaders = 0;           // VPS/SPS/PPS live in the MP4 sample description, not in the stream
    p->bAnnexB = 1;
    p->bEnableAccessUnitDelimiters = 0;
    p->bEmitInfoSEI = 0;
    p->logLevel = X265_LOG_NONE;
    if (crf > 0) { p->rc.rateControlMode = X265_RC_CRF; p->rc.rfConstant = crf; }
    else { p->rc.rateControlMode = X265_RC_ABR; p->rc.bitrate = bitrate_kbps; }
    x265_param_parse(p, "colorprim", "bt709");     // video range, BT.709 (HD) colour
    x265_param_parse(p, "transfer", "bt709");
    x265_param_parse(p, "colormatrix", "bt709");
    x265_param_parse(p, "range", "limited");
    if (threads > 0) {
        char buf[16];
        snprintf(buf, sizeof buf, "%d", threads);
        x265_param_parse(p, "pools", buf);
    }
    if (extra && *extra) {                 // "name=value,name=value"
        char *copy = strdup(extra), *save = NULL;
        for (char *tok = strtok_r(copy, ",", &save); tok; tok = strtok_r(NULL, ",", &save)) {
            char *eq = strchr(tok, '=');
            if (eq) { *eq = 0; x265_param_parse(p, tok, eq + 1); } else x265_param_parse(p, tok, NULL);
        }
        free(copy);
    }
    if (x265_param_apply_profile(p, "main") < 0) { cx265_close(e); return NULL; }
    e->h = x265_encoder_open(p);
    if (!e->h) { cx265_close(e); return NULL; }
    e->pic_in = x265_picture_alloc();
    e->pic_out = x265_picture_alloc();
    if (!e->pic_in || !e->pic_out) { cx265_close(e); return NULL; }
    x265_picture_init(p, e->pic_in);
    x265_picture_init(p, e->pic_out);
    size_t luma = (size_t)width * height;
    e->planes = malloc(luma + luma / 2);
    if (!e->planes) { cx265_close(e); return NULL; }
    return e;
}

int cx265_headers(cx265_encoder *e, const uint8_t **vps, int *vps_len, const uint8_t **sps, int *sps_len,
                  const uint8_t **pps, int *pps_len) {
    x265_nal *nal; uint32_t n = 0;
    if (!e->hdr[0]) {
        if (x265_encoder_headers(e->h, &nal, &n) < 0) return -1;
        for (uint32_t i = 0; i < n; i++) {
            int slot = nal[i].type == NAL_UNIT_VPS ? 0 : nal[i].type == NAL_UNIT_SPS ? 1 : nal[i].type == NAL_UNIT_PPS ? 2 : -1;
            if (slot < 0) continue;
            int sc = start_code_len(nal[i].payload, (int)nal[i].sizeBytes);
            e->hdr_len[slot] = (int)nal[i].sizeBytes - sc;
            e->hdr[slot] = malloc(e->hdr_len[slot]);
            if (!e->hdr[slot]) return -1;
            memcpy(e->hdr[slot], nal[i].payload + sc, e->hdr_len[slot]);
        }
    }
    if (!e->hdr[0] || !e->hdr[1] || !e->hdr[2]) return -1;
    *vps = e->hdr[0]; *vps_len = e->hdr_len[0];
    *sps = e->hdr[1]; *sps_len = e->hdr_len[1];
    *pps = e->hdr[2]; *pps_len = e->hdr_len[2];
    return 0;
}

int cx265_encode(cx265_encoder *e, const uint8_t *y, int y_stride, const uint8_t *uv, int uv_stride, int64_t pts,
                 const uint8_t **out, int *out_len, int *is_key, int64_t *out_pts) {
    x265_nal *nal; uint32_t n = 0;
    x265_picture *pin = NULL;
    if (y) {
        int w = e->width, h = e->height, cw = w / 2, ch = h / 2;
        uint8_t *py = e->planes, *pu = py + (size_t)w * h, *pv = pu + (size_t)cw * ch;
        for (int r = 0; r < h; r++) memcpy(py + (size_t)r * w, y + (size_t)r * y_stride, w);
        for (int r = 0; r < ch; r++) {            // split the interleaved chroma into separate planes
            const uint8_t *src = uv + (size_t)r * uv_stride;
            uint8_t *du = pu + (size_t)r * cw, *dv = pv + (size_t)r * cw;
            for (int c = 0; c < cw; c++) { du[c] = src[2 * c]; dv[c] = src[2 * c + 1]; }
        }
        x265_picture *pic = e->pic_in;
        pic->planes[0] = py; pic->planes[1] = pu; pic->planes[2] = pv;
        pic->stride[0] = w; pic->stride[1] = cw; pic->stride[2] = cw;
        pic->bitDepth = 8;
        pic->colorSpace = X265_CSP_I420;
        pic->pts = pts;
        pin = pic;
    }
    int ret = x265_encoder_encode(e->h, &nal, &n, pin, e->pic_out);
    if (pin && ret >= 0) e->submitted++;
    if (ret < 0) return -1;
    if (ret == 0 || n == 0) {
        if (!pin) e->emitted = e->submitted;       // flushed: nothing left
        return 0;
    }
    // Annex B (start codes) to length-prefixed, leaving out the parameter sets.
    size_t need = 0;
    for (uint32_t i = 0; i < n; i++) need += nal[i].sizeBytes + 4;
    if ((int)need > e->out_cap) {
        free(e->out);
        e->out_cap = (int)need * 2;
        e->out = malloc(e->out_cap);
        if (!e->out) { e->out_cap = 0; return -1; }
    }
    size_t pos = 0;
    for (uint32_t i = 0; i < n; i++) {
        if (nal[i].type == NAL_UNIT_VPS || nal[i].type == NAL_UNIT_SPS || nal[i].type == NAL_UNIT_PPS ||
            nal[i].type == NAL_UNIT_ACCESS_UNIT_DELIMITER) continue;
        int sc = start_code_len(nal[i].payload, (int)nal[i].sizeBytes);
        uint32_t len = nal[i].sizeBytes - sc;
        e->out[pos++] = (uint8_t)(len >> 24); e->out[pos++] = (uint8_t)(len >> 16);
        e->out[pos++] = (uint8_t)(len >> 8);  e->out[pos++] = (uint8_t)len;
        memcpy(e->out + pos, nal[i].payload + sc, len);
        pos += len;
    }
    e->emitted++;
    *out = e->out;
    *out_len = (int)pos;
    *is_key = e->pic_out->sliceType == X265_TYPE_IDR;
    *out_pts = e->pic_out->pts;
    return 1;
}

int cx265_delayed(cx265_encoder *e) { return (int)(e->submitted - e->emitted); }

void cx265_close(cx265_encoder *e) {
    if (!e) return;
    if (e->h) x265_encoder_close(e->h);
    if (e->pic_in) x265_picture_free(e->pic_in);
    if (e->pic_out) x265_picture_free(e->pic_out);
    if (e->param) x265_param_free(e->param);
    for (int i = 0; i < 3; i++) free(e->hdr[i]);
    free(e->planes);
    free(e->out);
    free(e);
}
