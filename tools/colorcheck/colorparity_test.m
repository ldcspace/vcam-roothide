#import "colorparity.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>

typedef enum { TagNone, Tag709, TagSRGB } ColorTag;

typedef struct {
    const char *label;
    OSType format;
    ColorTag tag;
    int tolerance;           // in units of 1/255
    BOOL expectDifference;   // compare the largest channel error
} TestCase;

static long byteValue(float v)
{
    return lround(255.0 * v);   // Only used for display, never for comparison.
}

static BOOL runCase(const TestCase *tc, const float src[3],
                    const float gain[3], const float ref[3])
{
    CVPixelBufferRef buf = CPARenderGain(src[0], src[1], src[2],
                                         gain[0], gain[1], gain[2],
                                         tc->format, tc->tag == Tag709);
    if (!buf) {
        printf("%s: FAIL (render failed; RGB and error unavailable)\n", tc->label);
        return NO;
    }
    if (tc->tag == TagSRGB) {
        // sRGB and BT.709 use the same primaries and white point, not the same TRC.
        CVBufferSetAttachment(buf, kCVImageBufferColorPrimariesKey,
                              kCVImageBufferColorPrimaries_ITU_R_709_2,
                              kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(buf, kCVImageBufferTransferFunctionKey,
                              kCVImageBufferTransferFunction_sRGB,
                              kCVAttachmentMode_ShouldPropagate);
    }

    float rgb[3] = {NAN, NAN, NAN};
    BOOL sampled = CPASampleCenter(buf, rgb);
    CVPixelBufferRelease(buf);
    if (!sampled) {
        printf("%s: FAIL (center sample failed; RGB and error unavailable)\n", tc->label);
        return NO;
    }

    double err[3];
    BOOL inRange = YES;
    for (int i = 0; i < 3; ++i) {
        err[i] = fabs((double)rgb[i] - ref[i]) * 255.0;
        if (!(rgb[i] >= 0.0f && rgb[i] <= 1.0f)) inRange = NO;
    }
    if (!inRange) {
        printf("%s: FAIL (invalid normalized RGB=%g %g %g; "
               "|error|=(%g %g %g)/255)\n",
               tc->label, rgb[0], rgb[1], rgb[2], err[0], err[1], err[2]);
        return NO;
    }
    double maxErr = fmax(err[0], fmax(err[1], err[2]));
    BOOL pass = tc->expectDifference ? maxErr > tc->tolerance : maxErr <= tc->tolerance;
    printf("%s: RGB=%ld %ld %ld; |error|=(%.5f %.5f %.5f)/255; "
           "max=%.5f/255 (expected %s %d/255): %s\n",
           tc->label, byteValue(rgb[0]), byteValue(rgb[1]), byteValue(rgb[2]),
           err[0], err[1], err[2], maxErr, tc->expectDifference ? ">" : "<=",
           tc->tolerance, pass ? "PASS" : "FAIL");
    return pass;
}

int main(void)
{
    @autoreleasepool {
        const float src[] = {0.80f, 0.55f, 0.45f};
        const float gain[] = {1.30f, 0.85f, 0.85f};
        float ref[3];
        for (int i = 0; i < 3; ++i)
            ref[i] = fminf(1.0f, fmaxf(0.0f, src[i] * gain[i]));
        printf("CPU reference: RGB=%ld %ld %ld\n",
               byteValue(ref[0]), byteValue(ref[1]), byteValue(ref[2]));

        const TestCase cases[] = {
            {"BGRA untagged", kCVPixelFormatType_32BGRA, TagNone, 2, NO},
            {"BGRA BT.709", kCVPixelFormatType_32BGRA, Tag709, 2, YES},
            {"BGRA sRGB", kCVPixelFormatType_32BGRA, TagSRGB, 2, NO},
            {"420v BT.709", kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, Tag709, 6, NO},
        };
        size_t failures = 0, count = sizeof(cases) / sizeof(cases[0]);
        for (size_t i = 0; i < count; ++i)
            if (!runCase(&cases[i], src, gain, ref)) ++failures;
        printf("%zu/%zu cases failed\n", failures, count);
        return failures ? EXIT_FAILURE : EXIT_SUCCESS;
    }
}
