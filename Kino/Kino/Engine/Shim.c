#include "Shim.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

const int kino_error_eof = AVERROR_EOF;
const int kino_error_again = AVERROR(EAGAIN);
const int64_t kino_no_pts = AV_NOPTS_VALUE;

void kino_quiet(void) { av_log_set_level(AV_LOG_FATAL); }

static enum AVPixelFormat pick_format(AVCodecContext *codec, const enum AVPixelFormat *formats) {
    for (const enum AVPixelFormat *f = formats; *f != AV_PIX_FMT_NONE; f++)
        if (*f == AV_PIX_FMT_VIDEOTOOLBOX) return *f;
    return avcodec_default_get_format(codec, formats);
}

int kino_use_hardware(AVCodecContext *codec) {
    int result = av_hwdevice_ctx_create(&codec->hw_device_ctx, AV_HWDEVICE_TYPE_VIDEOTOOLBOX, NULL, NULL, 0);
    if (result >= 0) codec->get_format = pick_format;
    return result;
}

void kino_guess_color(AVFrame *frame) {
    int hd = frame->height >= 720 || frame->width >= 1280;
    if (frame->colorspace == AVCOL_SPC_UNSPECIFIED)
        frame->colorspace = hd ? AVCOL_SPC_BT709 : AVCOL_SPC_SMPTE170M;
    if (frame->color_primaries == AVCOL_PRI_UNSPECIFIED)
        frame->color_primaries = hd ? AVCOL_PRI_BT709 : AVCOL_PRI_SMPTE170M;
    if (frame->color_trc == AVCOL_TRC_UNSPECIFIED)
        frame->color_trc = AVCOL_TRC_BT709;
}
