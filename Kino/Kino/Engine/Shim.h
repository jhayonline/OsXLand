#ifndef KINO_SHIM_H
#define KINO_SHIM_H

#include "Reverb.h"
#include <CoreVideo/CoreVideo.h>
#include <ass/ass.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/display.h>
#include <libavutil/hwcontext.h>
#include <libavutil/hwcontext_videotoolbox.h>
#include <libavutil/opt.h>
#include <libavutil/pixdesc.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>

extern const int kino_error_eof;
extern const int kino_error_again;
extern const int64_t kino_no_pts;

void kino_quiet(void);

/// Asks for VideoToolbox when the codec offers it, and software otherwise.
int kino_use_hardware(AVCodecContext *codec);

/// Fills in the colour fields a file left out, from the picture size.
void kino_guess_color(AVFrame *frame);

/// Copies a software frame into a bi-planar 4:2:0 buffer of the same size.
int kino_copy_to_pixel_buffer(struct SwsContext **scaler, const AVFrame *frame, CVPixelBufferRef buffer);

/// Scales a frame to BGRA.
int kino_copy_to_bgra(const AVFrame *frame, uint8_t *pixels, int stride, int width, int height);

/// A resampler to interleaved stereo float at the frame's own rate.
struct SwrContext *kino_stereo(const AVFrame *frame);

/// Clockwise rotation the file asks for: 0, 90, 180 or 270.
int kino_rotation(const AVStream *stream);

/// Draws libass bitmaps into premultiplied BGRA, offset by (-left, -top).
void kino_draw_subtitles(const ASS_Image *image, uint8_t *pixels, int stride, int left, int top);

/// Blurs a small BGRA picture in place.
void kino_blur(uint8_t *pixels, int stride, int width, int height, int radius, int passes);

#endif
