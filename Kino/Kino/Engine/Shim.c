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

static int is_full_range(const AVFrame *frame) {
    return frame->color_range == AVCOL_RANGE_JPEG || frame->format == AV_PIX_FMT_YUVJ420P ||
           frame->format == AV_PIX_FMT_YUVJ422P || frame->format == AV_PIX_FMT_YUVJ444P;
}

int kino_copy_to_pixel_buffer(struct SwsContext **scaler, const AVFrame *frame, CVPixelBufferRef buffer) {
    OSType type = CVPixelBufferGetPixelFormatType(buffer);
    int deep = type == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
               type == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange;
    *scaler = sws_getCachedContext(*scaler, frame->width, frame->height, frame->format,
                                   frame->width, frame->height, deep ? AV_PIX_FMT_P010LE : AV_PIX_FMT_NV12,
                                   SWS_BILINEAR, NULL, NULL, NULL);
    if (!*scaler) return -1;
    const int *matrix = sws_getCoefficients(frame->colorspace);
    int range = is_full_range(frame);
    sws_setColorspaceDetails(*scaler, matrix, range, matrix, range, 0, 1 << 16, 1 << 16);
    CVPixelBufferLockBaseAddress(buffer, 0);
    uint8_t *planes[4] = {CVPixelBufferGetBaseAddressOfPlane(buffer, 0), CVPixelBufferGetBaseAddressOfPlane(buffer, 1)};
    int strides[4] = {(int)CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), (int)CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)};
    int rows = sws_scale(*scaler, (const uint8_t *const *)frame->data, frame->linesize, 0, frame->height, planes, strides);
    CVPixelBufferUnlockBaseAddress(buffer, 0);
    return rows > 0 ? 0 : -1;
}

int kino_copy_to_bgra(const AVFrame *frame, uint8_t *pixels, int stride, int width, int height) {
    struct SwsContext *scaler = sws_getContext(frame->width, frame->height, frame->format, width, height,
                                               AV_PIX_FMT_BGRA, SWS_AREA, NULL, NULL, NULL);
    if (!scaler) return -1;
    sws_setColorspaceDetails(scaler, sws_getCoefficients(frame->colorspace), is_full_range(frame),
                             sws_getCoefficients(SWS_CS_DEFAULT), 1, 0, 1 << 16, 1 << 16);
    uint8_t *planes[4] = {pixels};
    int strides[4] = {stride};
    int rows = sws_scale(scaler, (const uint8_t *const *)frame->data, frame->linesize, 0, frame->height, planes, strides);
    sws_freeContext(scaler);
    return rows > 0 ? 0 : -1;
}

struct SwrContext *kino_stereo(const AVFrame *frame) {
    struct SwrContext *resampler = NULL;
    AVChannelLayout stereo = AV_CHANNEL_LAYOUT_STEREO, source;
    if (frame->ch_layout.order == AV_CHANNEL_ORDER_UNSPEC)
        av_channel_layout_default(&source, frame->ch_layout.nb_channels);
    else if (av_channel_layout_copy(&source, &frame->ch_layout) < 0)
        return NULL;
    int result = swr_alloc_set_opts2(&resampler, &stereo, AV_SAMPLE_FMT_FLT, frame->sample_rate,
                                     &source, frame->format, frame->sample_rate, 0, NULL);
    av_channel_layout_uninit(&source);
    if (result < 0 || swr_init(resampler) < 0) swr_free(&resampler);
    return resampler;
}

int kino_rotation(const AVStream *stream) {
    const AVPacketSideData *side = av_packet_side_data_get(stream->codecpar->coded_side_data,
                                                           stream->codecpar->nb_coded_side_data,
                                                           AV_PKT_DATA_DISPLAYMATRIX);
    if (!side) return 0;
    double degrees = -av_display_rotation_get((const int32_t *)side->data);
    if (isnan(degrees)) return 0;
    int turn = ((int)lround(degrees / 90) % 4 + 4) % 4;
    return turn * 90;
}

void kino_draw_subtitles(const ASS_Image *image, uint8_t *pixels, int stride, int left, int top) {
    for (; image; image = image->next) {
        uint32_t r = image->color >> 24, g = image->color >> 16 & 255, b = image->color >> 8 & 255;
        uint32_t opacity = 255 - (image->color & 255);
        for (int y = 0; y < image->h; y++) {
            const uint8_t *mask = image->bitmap + y * image->stride;
            uint8_t *out = pixels + (image->dst_y - top + y) * stride + (image->dst_x - left) * 4;
            for (int x = 0; x < image->w; x++, out += 4) {
                uint32_t a = mask[x] * opacity / 255;
                if (!a) continue;
                uint32_t keep = 255 - a;
                out[0] = (b * a + out[0] * keep) / 255;
                out[1] = (g * a + out[1] * keep) / 255;
                out[2] = (r * a + out[2] * keep) / 255;
                out[3] = a + out[3] * keep / 255;
            }
        }
    }
}

static void blur_line(uint8_t *line, int step, int count, int radius, uint8_t *copy) {
    for (int i = 0; i < count; i++) memcpy(copy + i * 4, line + i * step, 4);
    int size = radius * 2 + 1;
    for (int c = 0; c < 4; c++) {
        int sum = 0;
        for (int i = -radius; i <= radius; i++) sum += copy[(i < 0 ? 0 : i >= count ? count - 1 : i) * 4 + c];
        for (int i = 0; i < count; i++) {
            line[i * step + c] = sum / size;
            int out = i - radius, in = i + radius + 1;
            sum += copy[(in >= count ? count - 1 : in) * 4 + c] - copy[(out < 0 ? 0 : out) * 4 + c];
        }
    }
}

void kino_blur(uint8_t *pixels, int stride, int width, int height, int radius, int passes) {
    uint8_t *copy = malloc((size_t)(width > height ? width : height) * 4);
    if (!copy) return;
    for (int pass = 0; pass < passes; pass++) {
        for (int y = 0; y < height; y++) blur_line(pixels + y * stride, 4, width, radius, copy);
        for (int x = 0; x < width; x++) blur_line(pixels + x * 4, stride, height, radius, copy);
    }
    free(copy);
}
