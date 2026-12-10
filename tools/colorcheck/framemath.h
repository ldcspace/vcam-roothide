#ifndef FRAMEMATH_H
#define FRAMEMATH_H

typedef enum { CPFitFill = 0, CPFitFit = 1, CPFitStretch = 2 } CPFitMode;

typedef struct {
    float scale;          /* Uniform total scale; 1 (unused) for Stretch. */
    float scaleX, scaleY; /* Total scale on each axis, including zoom. */
    float tx, ty;         /* Visible source window's origin in destination pixels. */
} CPFrameTransform;

/* Coordinates start at the top left. For zoom > 1, first take the centered
 * source window of size (srcW/zoom, srcH/zoom), using the clamped zoom.
 * For a point (x,y) relative to that window (the full source for zoom <= 1),
 * the destination point is (x*scaleX + tx, y*scaleY + ty).
 * Zoom is clamped to [0.5,4], pan to [-1,1]. A nonpositive source or
 * destination dimension gives the identity. The caller composites margins. */
CPFrameTransform CPFrameCompute(float srcW, float srcH, float dstW, float dstH,
                                CPFitMode mode, float zoom, float panX, float panY);

#endif
