#import "colorparity.h"
#import <CoreGraphics/CoreGraphics.h>
#import <CoreImage/CoreImage.h>
#import <CoreImage/CIRenderDestination.h>
#include <dispatch/dispatch.h>
#include <math.h>
#include <stdint.h>

// Immutable color spaces and a reusable context, retained for the process lifetime.
static CGColorSpaceRef srgb, rec709;
static CIContext *context;

static void prepareColorSpaces(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        rec709 = CGColorSpaceCreateWithName(kCGColorSpaceITUR_709);
        // The CPU oracle multiplies encoded values, not linear-light values.
        if (srgb)
            context = [CIContext contextWithOptions:@{kCIContextWorkingColorSpace: (__bridge id)srgb}];
    });
}

static void attach709(CVPixelBufferRef buf, BOOL yuv)
{
    CVBufferSetAttachment(buf, kCVImageBufferColorPrimariesKey,
                          kCVImageBufferColorPrimaries_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
    CVBufferSetAttachment(buf, kCVImageBufferTransferFunctionKey,
                          kCVImageBufferTransferFunction_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
    if (yuv)
        CVBufferSetAttachment(buf, kCVImageBufferYCbCrMatrixKey,
                              kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
}

CVPixelBufferRef CPARenderGain(float r, float g, float b,
                               float gainR, float gainG, float gainB,
                               OSType format, BOOL tagBT709)
{
    BOOL yuv = format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
    if (!yuv && format != kCVPixelFormatType_32BGRA) return NULL;
    if (!isfinite(r) || !isfinite(g) || !isfinite(b) ||
        !isfinite(gainR) || !isfinite(gainG) || !isfinite(gainB)) return NULL;
    prepareColorSpaces();
    if (!context || (yuv && !rec709)) return NULL;

    const size_t side = 4;
    CIColor *color = [[CIColor alloc] initWithRed:r green:g blue:b alpha:1 colorSpace:srgb];
    if (!color) return NULL;
    CIImage *src = [[CIImage imageWithColor:color] imageByCroppingToRect:CGRectMake(0, 0, side, side)];
    CIImage *image = [src imageByApplyingFilter:@"CIColorMatrix" withInputParameters:@{
        @"inputRVector": [CIVector vectorWithX:gainR Y:0 Z:0 W:0],
        @"inputGVector": [CIVector vectorWithX:0 Y:gainG Z:0 W:0],
        @"inputBVector": [CIVector vectorWithX:0 Y:0 Z:gainB W:0]
        // Alpha and bias keep their identity defaults.
    }];
    // Clip in RGB before the Y'CbCr matrix can mix a superwhite R into Y'.
    image = [image imageByApplyingFilter:@"CIColorClamp" withInputParameters:@{
        @"inputMinComponents": [CIVector vectorWithX:0 Y:0 Z:0 W:0],
        @"inputMaxComponents": [CIVector vectorWithX:1 Y:1 Z:1 W:1]
    }];
    if (!image) return NULL;

    CVPixelBufferRef buf = NULL;
    NSDictionary *attrs = @{(__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey: @{}};
    if (CVPixelBufferCreate(kCFAllocatorDefault, side, side, format,
                            (__bridge CFDictionaryRef)attrs, &buf) != kCVReturnSuccess) return NULL;

    // 420v needs its matrix before CI encodes the planes, even if the caller
    // ultimately wants no metadata. BGRA must *always* be written as sRGB.
    if (yuv) attach709(buf, YES);
    CIRenderDestination *dest = [[CIRenderDestination alloc] initWithPixelBuffer:buf];
    dest.colorSpace = yuv ? rec709 : srgb;
    dest.dithered = NO;
    NSError *error = nil;
    CIRenderTask *task = dest ? [context startTaskToRender:image toDestination:dest error:&error] : nil;
    if (!task || ![task waitUntilCompletedAndReturnError:&error]) {
        NSLog(@"CPARenderGain (%@): %@", yuv ? @"420v" : @"BGRA", error.localizedDescription ?: @"no render task");
        CVPixelBufferRelease(buf);
        return NULL;
    }

    // Publish exactly the requested tags after the pixels are final. An
    // incidental CGColorSpace/ICC attachment must not mask the test's label.
    CVBufferRemoveAllAttachments(buf);
    if (tagBT709) attach709(buf, yuv);
    return buf;
}

static id attachment(CVPixelBufferRef buf, CFStringRef key)
{
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 120000
    if (@available(macOS 12.0, *))
        return CFBridgingRelease(CVBufferCopyAttachment(buf, key, NULL));
#endif
    return (__bridge id)CVBufferGetAttachment(buf, key, NULL);
}

static CGFloat unit(CGFloat x) { return fmin(1.0, fmax(0.0, x)); }

// The caller holds a read lock. Read the real storage, independently of CI's
// render graph; the returned R'G'B' still has the stored transfer function.
static BOOL readPixel(CVPixelBufferRef buf, BOOL yuv, CGFloat rgb[4])
{
    size_t x = CVPixelBufferGetWidth(buf) / 2, y = CVPixelBufferGetHeight(buf) / 2;
    if (!yuv) {
        const uint8_t *base = CVPixelBufferGetBaseAddress(buf);
        if (!base) return NO;
        const uint8_t *p = base + y * CVPixelBufferGetBytesPerRow(buf) + 4 * x;
        if (p[3] != 255) return NO;  // This fixture renders opaque colors.
        rgb[0] = p[2] / 255.0; rgb[1] = p[1] / 255.0; rgb[2] = p[0] / 255.0;
        return YES;
    }
    if (CVPixelBufferGetPlaneCount(buf) != 2) return NO;
    const uint8_t *luma = CVPixelBufferGetBaseAddressOfPlane(buf, 0);
    const uint8_t *chroma = CVPixelBufferGetBaseAddressOfPlane(buf, 1);
    if (!luma || !chroma) return NO;
    const uint8_t *uv = chroma + (y / 2) * CVPixelBufferGetBytesPerRowOfPlane(buf, 1) + 2 * (x / 2);
    double yp = (luma[y * CVPixelBufferGetBytesPerRowOfPlane(buf, 0) + x] - 16.0) / 219.0;
    double cb = (uv[0] - 128.0) / 224.0, cr = (uv[1] - 128.0) / 224.0;
    const double kr = 0.2126, kb = 0.0722, kg = 1.0 - kr - kb;
    double rp = yp + 2.0 * (1.0 - kr) * cr, bp = yp + 2.0 * (1.0 - kb) * cb;
    rgb[0] = unit(rp); rgb[1] = unit((yp - kr * rp - kb * bp) / kg); rgb[2] = unit(bp);
    return YES;
}

BOOL CPASampleCenter(CVPixelBufferRef buf, float outRGB[3])
{
    if (!buf || !outRGB) return NO;
    OSType fmt = CVPixelBufferGetPixelFormatType(buf);
    BOOL yuv = fmt == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
    if (!yuv && fmt != kCVPixelFormatType_32BGRA) return NO;

    prepareColorSpaces();
    id primaries = attachment(buf, kCVImageBufferColorPrimariesKey);
    id transfer = attachment(buf, kCVImageBufferTransferFunctionKey);
    id matrix = attachment(buf, kCVImageBufferYCbCrMatrixKey);
    // Both supported RGB spaces use the 709 primaries, but not the same TRC.
    if (primaries && ![primaries isEqual:(__bridge id)kCVImageBufferColorPrimaries_ITU_R_709_2]) return NO;
    if (yuv && matrix && ![matrix isEqual:(__bridge id)kCVImageBufferYCbCrMatrix_ITU_R_709_2]) return NO;
    CGColorSpaceRef source = yuv ? rec709 : srgb;
    if ([transfer isEqual:(__bridge id)kCVImageBufferTransferFunction_ITU_R_709_2]) source = rec709;
    else if ([transfer isEqual:(__bridge id)kCVImageBufferTransferFunction_sRGB]) source = srgb;
    else if (transfer) return NO;
    if (!source || !srgb) return NO;

    CGFloat rgba[4] = {0, 0, 0, 1};
    if (CVPixelBufferLockBaseAddress(buf, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) return NO;
    BOOL ok = readPixel(buf, yuv, rgba);
    if (CVPixelBufferUnlockBaseAddress(buf, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess || !ok) return NO;

    CGColorRef stored = CGColorCreate(source, rgba);
    if (!stored) return NO;
    CGColorRef matched = CGColorCreateCopyByMatchingToColorSpace(srgb, kCGRenderingIntentRelativeColorimetric,
                                                                 stored, NULL);
    CGColorRelease(stored);
    if (!matched) return NO;
    const CGFloat *c = CGColorGetComponents(matched);
    ok = c && CGColorGetNumberOfComponents(matched) == 4 && isfinite(c[0]) && isfinite(c[1]) && isfinite(c[2]);
    if (ok) for (int i = 0; i < 3; ++i) outRGB[i] = (float)unit(c[i]);
    CGColorRelease(matched);
    return ok;
}
