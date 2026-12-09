#include "VCamColorPatch.h"

#include <dispatch/dispatch.h>
#include <math.h>
#include <pthread.h>

#if defined(__aarch64__)
#include <arm_neon.h>
#elif defined(__SSE2__)
#include <emmintrin.h>
#endif

static dispatch_once_t cpPatchOnce;
static pthread_mutex_t cpPatchLock = PTHREAD_MUTEX_INITIALIZER;
static CGContextRef cpPatchContext;
static size_t cpPatchSide;

static void CP_RebuildPatchContext(size_t side)
{
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (!srgb) return;
    CGContextRef ctx = CGBitmapContextCreate(NULL, side, side, 8, 0, srgb,
        kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst);
    CGColorSpaceRelease(srgb);
    if (!ctx) return;

    CGContextSetBlendMode(ctx, kCGBlendModeCopy);
    CGContextSetInterpolationQuality(ctx, kCGInterpolationNone);
    CGContextSetShouldAntialias(ctx, false);
    if (cpPatchContext) CGContextRelease(cpPatchContext);
    cpPatchContext = ctx;
    cpPatchSide = side;
}

static size_t CP_PixelCenter(double n, size_t dimension)
{
    const size_t last = dimension - 1;
    if (n <= 0.0) return 0;
    if (n >= 1.0) return last;
    const double pixel = floor(n * (double)last + 0.5);
    return pixel >= (double)last ? last : (size_t)pixel;
}

static size_t CP_PatchEdge(size_t center, size_t dimension, size_t side)
{
    const size_t reach = (side + 1) / 2;
    return dimension - center < reach ? dimension : center + reach;
}

bool CP_AveragePatchRGB(CGImageRef image, double nx, double ny, int patch,
                        float outRGB[3])
{
    if (!image || !outRGB || isnan(nx) || isnan(ny)) return false;
    const size_t width = CGImageGetWidth(image);
    const size_t height = CGImageGetHeight(image);
    if (width < 8 || height < 8) return false;

    const size_t side = patch < 1 ? 1 : patch > 64 ? 64 : (size_t)patch;
    const size_t cx = CP_PixelCenter(nx, width);
    const size_t cy = CP_PixelCenter(ny, height);
    const size_t x0 = cx < side / 2 ? 0 : cx - side / 2;
    const size_t y0 = cy < side / 2 ? 0 : cy - side / 2;
    const size_t cw = CP_PatchEdge(cx, width, side) - x0;
    const size_t ch = CP_PatchEdge(cy, height, side) - y0;
    CGImageRef cropped = CGImageCreateWithImageInRect(image,
        CGRectMake((CGFloat)x0, (CGFloat)y0, (CGFloat)cw, (CGFloat)ch));
    if (!cropped) return false;

    pthread_mutex_lock(&cpPatchLock);
    dispatch_once(&cpPatchOnce, ^{
        CP_RebuildPatchContext(side);
    });
    if (cpPatchSide != side) CP_RebuildPatchContext(side);
    if (cpPatchSide != side) {
        pthread_mutex_unlock(&cpPatchLock);
        CGImageRelease(cropped);
        return false;
    }

    /* Preserve a 1:1 draw at the edge; unused pixels must not contribute. */
    if (cw != side || ch != side) {
        CGContextClearRect(cpPatchContext, CGRectMake(0, 0, side, side));
    }
    CGContextDrawImage(cpPatchContext, CGRectMake(0, 0, cw, ch), cropped);
    CGImageRelease(cropped);

    const uint8_t *data = CGBitmapContextGetData(cpPatchContext);
    const size_t stride = CGBitmapContextGetBytesPerRow(cpPatchContext);
    unsigned sumR = 0, sumG = 0, sumB = 0, count = 0;
    for (size_t y = 0; y < side; ++y) {
        const uint8_t *p = data + y * stride;
        for (size_t x = 0; x < side; ++x, p += 4) {
            if (p[3] == 255) {
                sumB += p[0];
                sumG += p[1];
                sumR += p[2];
                ++count;
            }
        }
    }
    pthread_mutex_unlock(&cpPatchLock);
    if (count == 0) return false;

    const float scale = 1.0f / (255.0f * (float)count);
    outRGB[0] = (float)sumR * scale;
    outRGB[1] = (float)sumG * scale;
    outRGB[2] = (float)sumB * scale;
    return true;
}

#pragma STDC FP_CONTRACT OFF

static inline float CP_Clamp(float x, float lo, float hi)
{
    return fminf(fmaxf(x, lo), hi);
}

/* Normalize the luma coefficients once (at compile time). */
#define CP_LUMA_R (0.299f / 255.0f)
#define CP_LUMA_G (0.587f / 255.0f)
#define CP_LUMA_B (0.114f / 255.0f)

static inline uint8_t CP_TintedByte(float value, float w, float delta)
{
    return (uint8_t)(CP_Clamp(value + w * delta, 0.0f, 255.0f) + 0.5f);
}

#if defined(__aarch64__)
static inline uint32x4_t CP_Tint4Channel(float32x4_t value, float32x4_t w,
                                         float delta)
{
    const float32x4_t v = vaddq_f32(value, vmulq_n_f32(w, delta));
    const float32x4_t clipped = vminq_f32(vmaxq_f32(v, vdupq_n_f32(0.0f)),
                                          vdupq_n_f32(255.0f));
    return vcvtq_u32_f32(vaddq_f32(clipped, vdupq_n_f32(0.5f)));
}

static inline void CP_Tint4(uint8_t *p, float dr, float dg, float db)
{
    const uint32x4_t pixel = vreinterpretq_u32_u8(vld1q_u8(p));
    const uint32x4_t mask = vdupq_n_u32(0xff);
    const float32x4_t b = vcvtq_f32_u32(vandq_u32(pixel, mask));
    const float32x4_t g = vcvtq_f32_u32(vandq_u32(vshrq_n_u32(pixel, 8), mask));
    const float32x4_t r = vcvtq_f32_u32(vandq_u32(vshrq_n_u32(pixel, 16), mask));
    const float32x4_t y = vaddq_f32(vaddq_f32(vmulq_n_f32(r, CP_LUMA_R),
                                              vmulq_n_f32(g, CP_LUMA_G)),
                                    vmulq_n_f32(b, CP_LUMA_B));
    const float32x4_t off = vabsq_f32(vsubq_f32(y, vdupq_n_f32(0.5f)));
    const float32x4_t one = vdupq_n_f32(1.0f);
    const float32x4_t w = vminq_f32(one, vmaxq_f32(vdupq_n_f32(0.0f),
                                    vsubq_f32(one, vmulq_n_f32(off, 0.8f))));
    const uint32x4_t alpha = vandq_u32(pixel, vdupq_n_u32(0xff000000u));
    const uint32x4_t rb = vorrq_u32(vshlq_n_u32(CP_Tint4Channel(r, w, dr), 16),
                                    CP_Tint4Channel(b, w, db));
    const uint32x4_t ga = vorrq_u32(vshlq_n_u32(CP_Tint4Channel(g, w, dg), 8),
                                    alpha);
    vst1q_u8(p, vreinterpretq_u8_u32(vorrq_u32(rb, ga)));
}
#elif defined(__SSE2__)
static inline __m128i CP_Tint4Channel(__m128 value, __m128 w, float delta)
{
    const __m128 v = _mm_add_ps(value, _mm_mul_ps(w, _mm_set1_ps(delta)));
    const __m128 clipped = _mm_min_ps(_mm_max_ps(v, _mm_setzero_ps()),
                                      _mm_set1_ps(255.0f));
    return _mm_cvttps_epi32(_mm_add_ps(clipped, _mm_set1_ps(0.5f)));
}

static inline void CP_Tint4(uint8_t *p, float dr, float dg, float db)
{
    const __m128i pixel = _mm_loadu_si128((const __m128i_u *)p);
    const __m128i mask = _mm_set1_epi32(0xff);
    const __m128 b = _mm_cvtepi32_ps(_mm_and_si128(pixel, mask));
    const __m128 g = _mm_cvtepi32_ps(_mm_and_si128(_mm_srli_epi32(pixel, 8), mask));
    const __m128 r = _mm_cvtepi32_ps(_mm_and_si128(_mm_srli_epi32(pixel, 16), mask));
    const __m128 y = _mm_add_ps(_mm_add_ps(_mm_mul_ps(r, _mm_set1_ps(CP_LUMA_R)),
                                           _mm_mul_ps(g, _mm_set1_ps(CP_LUMA_G))),
                                _mm_mul_ps(b, _mm_set1_ps(CP_LUMA_B)));
    const __m128 signless = _mm_castsi128_ps(_mm_set1_epi32(INT32_MAX));
    const __m128 off = _mm_and_ps(_mm_sub_ps(y, _mm_set1_ps(0.5f)), signless);
    const __m128 one = _mm_set1_ps(1.0f);
    const __m128 w = _mm_min_ps(one, _mm_max_ps(_mm_setzero_ps(),
                                _mm_sub_ps(one, _mm_mul_ps(off, _mm_set1_ps(0.8f)))));
    const __m128i alpha = _mm_and_si128(pixel, _mm_set1_epi32(-16777216));
    const __m128i rb = _mm_or_si128(_mm_slli_epi32(CP_Tint4Channel(r, w, dr), 16),
                                    CP_Tint4Channel(b, w, db));
    const __m128i ga = _mm_or_si128(_mm_slli_epi32(CP_Tint4Channel(g, w, dg), 8),
                                    alpha);
    _mm_storeu_si128((__m128i_u *)p, _mm_or_si128(rb, ga));
}
#endif

void CP_ApplyTintBGRA(uint8_t *bgra, int width, int height, int bytesPerRow,
                      float dr, float dg, float db, float amount)
{
    if (!bgra || width <= 0 || height <= 0 || width > bytesPerRow / 4) return;
    const size_t stride = (size_t)bytesPerRow;
#if SIZE_MAX <= UINT32_MAX
    if ((size_t)(height - 1) > (SIZE_MAX - (size_t)width * 4) / stride) return;
#endif
    /* The normalized tint multiplier is 0.5; scale it to byte units here. */
    const float scale = 127.5f * CP_Clamp(amount, 0.0f, 1.0f);
    if (scale == 0.0f) return;
    dr = CP_Clamp(dr, -1.0f, 1.0f) * scale;
    dg = CP_Clamp(dg, -1.0f, 1.0f) * scale;
    db = CP_Clamp(db, -1.0f, 1.0f) * scale;

    for (int row = 0; row < height; ++row) {
        uint8_t *p = bgra + (size_t)row * stride;
        int x = 0;
#if defined(__aarch64__) || defined(__SSE2__)
        for (; x < (width & ~3); x += 4, p += 16) CP_Tint4(p, dr, dg, db);
#endif
        for (; x < width; ++x, p += 4) {
            const float b = p[0], g = p[1], r = p[2];
            const float y = (CP_LUMA_R * r + CP_LUMA_G * g) + CP_LUMA_B * b;
            const float w = CP_Clamp(1.0f - fabsf(y - 0.5f) * 0.8f, 0.0f, 1.0f);
            p[0] = CP_TintedByte(b, w, db);
            p[1] = CP_TintedByte(g, w, dg);
            p[2] = CP_TintedByte(r, w, dr);
        }
    }
}
