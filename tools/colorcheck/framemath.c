#include "framemath.h"

static double clamp(double value, double low, double high)
{
    return value < low ? low : value > high ? high : value;
}

CPFrameTransform CPFrameCompute(float srcW, float srcH, float dstW, float dstH,
                                CPFitMode mode, float zoom, float panX, float panY)
{
    if (srcW <= 0 || srcH <= 0 || dstW <= 0 || dstH <= 0)
        return (CPFrameTransform){ .scale = 1, .scaleX = 1, .scaleY = 1 };

    const double z = clamp(zoom, 0.5, 4.0);
    const double px = (1.0 + clamp(panX, -1.0, 1.0)) * 0.5;
    const double py = (1.0 + clamp(panY, -1.0, 1.0)) * 0.5;
    double sx = (double)dstW / srcW, sy = (double)dstH / srcH;
    /* A centered crop preserves aspect ratio. Above unit zoom it increases
     * the scale by z without changing the fitted footprint. Below unit zoom
     * it is the whole footprint that shrinks. */
    const double shrink = z < 1.0 ? z : 1.0;
    double scaledW = dstW * shrink, scaledH = dstH * shrink;

    if (mode != CPFitStretch) {
        const int fitByWidth = mode == CPFitFit ? sx <= sy : sx >= sy;
        if (fitByWidth) {
            sy = sx;
            scaledH = (double)srcH * dstW * shrink / srcW;
        } else {
            sx = sy;
            scaledW = (double)srcW * dstH * shrink / srcH;
        }
    }

    return (CPFrameTransform){
        .scale  = mode == CPFitStretch ? 1.0f : (float)(sx * z),
        .scaleX = (float)(sx * z),
        .scaleY = (float)(sy * z),
        .tx = (float)(((double)dstW - scaledW) * px),
        .ty = (float)(((double)dstH - scaledH) * py)
    };
}
