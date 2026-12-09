#ifndef COLORPATCH_H
#define COLORPATCH_H

#include <stdbool.h>
#include <stdint.h>
#include <CoreGraphics/CoreGraphics.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Coordinates run from the upper-left to the lower-right pixel center.
 * Writes sRGB values in [0, 1] on success; leaves outRGB unchanged on failure. */
bool CP_AveragePatchRGB(CGImageRef image, double nx, double ny, int patch,
                        float outRGB[3]);

/* Applies the tint to BGRA bytes in place, without changing alpha or padding. */
void CP_ApplyTintBGRA(uint8_t *bgra, int width, int height, int bytesPerRow,
                      float dr, float dg, float db, float amount);

#ifdef __cplusplus
}
#endif

#endif
